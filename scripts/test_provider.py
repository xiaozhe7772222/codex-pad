"""Offline, using the actual CLI, adapter, mock upstream and RPC assertions."""
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest
import loopback_test as rpc
import provider

BINARY = str(Path('buildcache/base/opt/openai/bin/codex').resolve())
TEST_KEY = "local-adapter-test"
class Chat(rpc.Stub):
    def do_POST(self):
        if self.path!='/v1/chat/completions' or self.headers.get('Authorization')!='Bearer '+TEST_KEY:
            self.send_error(400)
            return
        body=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        self.server.requests.append(body)
        self.send_response(200)
        self.send_header('Content-Type','text/event-stream')
        self.end_headers()
        def chunk(payload,finish=None):
            packet={'choices':[{'index':0,'delta':payload,'finish_reason':finish}]}
            self.wfile.write(b'data: '+provider.encode(packet)+b'\n\n')
        if len(self.server.requests)==1:
            params=json.dumps({'command':rpc.COMMAND})
            chunk({'tool_calls':[{'id':'call_tablet','index':0,'type':'function','function':{'name':rpc.TOOL,'arguments':params[:7]}}]})
            chunk({'tool_calls':[{'index':0,'function':{'arguments':params[7:]}}]})
            chunk({},'tool_calls')
        else:
            for segment in rpc.PARTS:chunk({'content':segment})
            chunk({},'stop')
        self.wfile.write(b'data: [DONE]\n\n')

class TestProvider(unittest.TestCase):
    def test_chat(self):self.run_mode('chat')
    def test_responses(self):self.run_mode('responses')
    def run_mode(self,mode):
        with tempfile.TemporaryDirectory() as tmp, rpc.HTTPServer(('127.0.0.1',0),Chat if mode=='chat' else rpc.Stub) as net:
            net.requests=[]
            threading.Thread(target=net.serve_forever,daemon=True).start()
            root=Path(tmp)
            cwd=root/'workspace'
            cwd.mkdir()
            env={'HOME':tmp,'PATH':'/usr/bin:/bin','LANG':'C.UTF-8','TMPDIR':tmp}
            profile={'mode':mode,'base':f'http://127.0.0.1:{net.server_port}/v1','model':'gpt-5.4','key':TEST_KEY}
            code=Path('scripts/provider.py').read_text().replace("'/opt/openai/bin/codex'",repr(BINARY))
            with subprocess.Popen([sys.executable,'-I','-u','-c',code,'provider'],cwd=cwd,
                stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True,env=env) as child:
                print(json.dumps(profile),file=child.stdin,flush=True)
                try:
                    rpc.exercise(child,cwd,net,bridge=mode)
                    self.assertEqual(len(net.requests),2)
                    if mode=='chat':
                        one,two=net.requests
                        self.assertEqual(list(t['function']['name'] for t in one['tools']),[rpc.TOOL])
                        self.assertEqual(two['messages'][-1]['content'],rpc.RECEIPT)
                        self.assertEqual(two['messages'][-1]['role'],'tool')
                        self.assertEqual(two['messages'][-1]['tool_call_id'],'call_tablet')
                    self.assertNotIn(TEST_KEY,json.dumps(net.requests))
                finally:
                    child.stdin.close()
                    try:child.wait(5)
                    except subprocess.TimeoutExpired:child.kill()
                    net.shutdown()

    def test_reject_dangerous_destinations(self):
        for addr in ['http://host.example','file:///tmp','https://u:p@host',
                     'https://x/?key=bad','http://127.0.0.1.example','https://x/#bad',
                     'https://x/\n','http://localhost:8765@evil.example']:
            with self.assertRaises(ValueError):provider.endpoint(addr)
    def test_interrupted_partial_function_never_delivered(self):
        pkt={'choices':[{'index':0,'delta':{'tool_calls':[{'id':'k','function':{'name':'codexpad_shell','arguments':'{"command":'}}]}}]}
        for finish in (None,'length','tool_calls','content_filter'):
            pkt['choices'][0]['finish_reason']=finish
            rows=[]
            with self.assertRaises(ValueError):
                for ev in provider.events([pkt],'model'):rows.append(ev['type'])
            self.assertEqual(rows,['response.created'])
    def test_parallel_tool_calls(self):
        calls=[{'id':str(i),'index':i,'function':{'name':'codexpad_shell','arguments':'{"command":"pwd"}'}} for i in range(3)]
        pkt={'choices':[{'delta':{'tool_calls':calls},'finish_reason':'tool_calls'}]}
        end=list(provider.events([pkt],'model'))[-1]
        self.assertEqual([x['call_id'] for x in end['response']['output']],['0','1','2'])
    def test_nonstream(self):
        packet={'choices':[{'message':{'content':'一加平板'},'finish_reason':'stop'}]}
        end=list(provider.events([packet],'model'))[-1]
        self.assertEqual(end['response']['output'][0]['content'][0]['text'],'一加平板')
if __name__=='__main__':
    if Path('/proc/net/route').read_text().splitlines()[1:]:
        sys.exit('Please start inside an isolated loopback-only network namespace.')
    unittest.main()

