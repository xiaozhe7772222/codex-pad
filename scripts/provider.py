"""Per-profile Codex adapter. Runs *after* setpriv as the tablet app UID.

The remote API credential enters via stdin, not argv. Only a random,
process-local loopback token is given to the child. No request logging.
"""
import hashlib
import http.client
import io
import json
import os
import re
import secrets
import ssl
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

MAX = 16 * 1024 * 1024
ALLOWED = {'codexpad_shell','codexpad_browser','codexpad_android','codexpad_project','codexpad_preview'}
def encode(obj):
    return json.dumps(obj, ensure_ascii=False, separators=(',',':')).encode('utf8')

def endpoint(base):
    u=urlsplit(base)
    if (not u.hostname or u.username is not None or u.password is not None or
        u.query or u.fragment or re.search(r'[\x00- \x7f\\]',base) or
        (u.scheme!='https' and not (u.scheme=='http' and u.hostname in ('127.0.0.1','::1','localhost')))):
        raise ValueError('请使用 HTTPS 或本机回环地址')
    return u

def send_remote(profile, path, body=None, timeout=180):
    u=endpoint(profile['base'])
    net=(http.client.HTTPSConnection if u.scheme=='https' else http.client.HTTPConnection)(
        u.hostname,u.port,timeout=min(12,timeout))
    headers={'Accept':'application/json' if body is None else 'text/event-stream',
             'Content-Type':'application/json','User-Agent':'CodexPad/0.2.0'}
    if profile.get('key'):
        headers['Authorization']='Bearer '+profile['key']
    try:
        net.connect()
        net.sock.settimeout(timeout)
        net.request('GET' if body is None else 'POST',u.path.rstrip('/')+path,
                    body=None if body is None else encode(body),headers=headers)
        return net,net.getresponse()
    except BaseException:
        net.close()
        raise

def explain(status):
    return {
        400:'模型不支持当前参数或工具。请核对模型名称、接口类型和上下文长度。',
        401:'密钥无效或未授权。',402:'额度不足，请检查服务账户。',403:'服务拒绝了此次访问。',
        404:'未找到接口或模型。请检查基础地址和协议。',405:'此地址不接受当前请求。',
        413:'输入过长，请新建对话或缩小引用范围。',422:'服务无法解析工具参数或会话格式。',
        429:'触发限流或额度不足，请稍后再试。',500:'服务内部出错。',502:'上游网关失败。',
        503:'模型暂时不可用。',504:'上游等待超时。'
    }.get(status,'请检查接口和服务状态。')

def probe(p):
    start=time.monotonic()
    conn,res=send_remote(p,'/models',timeout=10)
    try:
        names=[]
        if res.status==200:
            raw=res.read(2000001)
            if len(raw)<=2000000:
                try:
                    rows=json.loads(raw).get('data',[])
                    names=sorted({v['id'] for v in rows if isinstance(v,dict) and
                                  isinstance(v.get('id'),str) and valid_model(v['id'])})[:800]
                except (TypeError,ValueError,AttributeError): pass
        return dict(status=res.status, models=names, ms=round((time.monotonic()-start)*1000))
    finally: conn.close()

def valid_model(model):
    return bool(re.fullmatch(r'[\w.:/@+\-]{1,190}',model))

def plain(parts):
    if isinstance(parts,str): return parts
    return '\n'.join(c.get('text','') for c in parts if isinstance(c,dict) and 'text' in c)

def chat_payload(req, model):
    """Translate Responses items in order. Do not forge tool answers."""
    messages=[]
    if req.get('instructions'):
        messages.append({'role':'system','content':req['instructions']})
    rows=req.get('input',[])
    if isinstance(rows,str): rows=[{'role':'user','content':rows}]
    for item in rows:
        kind=item.get('type','message')
        if kind=='message':
            role=item.get('role','user')
            if role=='developer': role='system'
            if role not in ('system','user','assistant'): continue
            content=item.get('content',[])
            value=plain(content)
            if role=='user' and isinstance(content,list) and any(c.get('type')=='input_image' for c in content):
                value=[{'type':'text','text':c['text']} if 'text' in c else
                       {'type':'image_url','image_url':{'url':c['image_url']}}
                       for c in content if 'text' in c or 'image_url' in c]
            if not value: continue
            if role=='system' and messages and messages[-1]['role']=='system':
                messages[-1]['content']+='\n\n'+value
            else: messages.append({'role':role,'content':value})
        elif kind=='function_call':
            call={'id':item['call_id'],'type':'function',
                  'function':{'name':item['name'],'arguments':item['arguments']}}
            if not messages or messages[-1]['role']!='assistant':
                messages.append({'role':'assistant','content':None})
            messages[-1].setdefault('tool_calls',[]).append(call)
        elif kind=='function_call_output':
            messages.append({'role':'tool','tool_call_id':item['call_id'],
                             'content':plain(item.get('output','')) or '(empty)'})
    tools=[{'type':'function','function':{
        'name':tool['name'],'description':tool.get('description',''),
        'parameters':tool.get('parameters',{'type':'object','properties':{}})}}
        for tool in req.get('tools',[]) if tool.get('type')=='function' and tool.get('name') in ALLOWED]
    result={'model':model,'stream':True,'messages':messages}
    if tools:
        result.update(tools=tools, tool_choice='auto')
    return result

def packets(res):
    if 'application/json' in res.getheader('Content-Type','').lower():
        raw=res.read(MAX+1)
        if len(raw)>MAX: raise ValueError('response too large')
        yield json.loads(raw)
        return
    for raw in res:
        if len(raw)>MAX: raise ValueError('SSE item too large')
        line=raw.strip()
        if not line or line.startswith(b':'):continue
        if not line.startswith(b'data:'):
            if line.startswith(b'{'):yield json.loads(line)
            continue
        data=line[5:].strip()
        if data==b'[DONE]':break
        if data: yield json.loads(data)

def events(stream,model):
    rid=secrets.token_hex(12)
    response={'object':'response','id':'resp_'+rid,'model':model,
              'created_at':int(time.time()),'status':'in_progress','output':[]}
    yield {'type':'response.created','response':response.copy()}
    calls={}
    chunks=[]
    finished=None
    usage={}
    msg_id='msg_'+rid
    emitted=[]
    length=0
    for packet in stream:
        if packet.get('error'): raise ValueError('stream error')
        if packet.get('usage'):usage=packet['usage']
        for choice in packet.get('choices') or []:
            if choice.get('index',0)!=0: continue
            delta=choice.get('delta') or choice.get('message') or {}
            text=delta.get('content') or delta.get('refusal') or ''
            if isinstance(text,list):text=plain(text)
            if text:
                if not chunks:
                    yield {'type':'response.output_item.added','output_index':0,
                           'item':{'type':'message','id':msg_id,'status':'in_progress','role':'assistant','content':[]}}
                    yield {'type':'response.content_part.added','output_index':0,'item_id':msg_id,
                           'content_index':0,'part':{'type':'output_text','text':'','annotations':[]}}
                chunks.append(text)
                length+=len(text)
                yield {'type':'response.output_text.delta','item_id':msg_id,'output_index':0,
                       'content_index':0,'delta':text}
            for ordinal,row in enumerate(delta.get('tool_calls') or []):
                idx=row.get('index',ordinal)
                call=calls.setdefault(idx,{'id':'','name':'','args':[]})
                if row.get('id'):call['id']=row['id']
                fn=row.get('function') or {}
                if fn.get('name') and fn['name']!=call['name']:call['name']+=fn['name']
                a=fn.get('arguments') or ''
                if not isinstance(a,str): a=json.dumps(a)
                length+=len(a)
                call['args'].append(a)
            finished=choice.get('finish_reason') or finished
            if length>MAX or len(calls)>64:raise ValueError('response too large')
    if finished not in ('stop','tool_calls') or not (calls or chunks):
        raise ValueError('incomplete stream')
    # Validate every tool record before forwarding any one of them for execution.
    seen=set()
    for i,call in sorted(calls.items()):
        args=''.join(call['args']) or '{}'
        if (not call['id'] or call['id'] in seen or call['name'] not in ALLOWED or
            not isinstance(json.loads(args),dict)):
            raise ValueError('invalid tool record')
        seen.add(call['id'])
        call['data']=args
    if chunks:
        text=''.join(chunks)
        part={'type':'output_text','text':text,'annotations':[]}
        item={'id':msg_id,'type':'message','role':'assistant','content':[part],'status':'completed'}
        yield {'type':'response.output_text.done','item_id':msg_id,'content_index':0,'output_index':0,'text':text}
        yield {'type':'response.content_part.done','item_id':msg_id,'content_index':0,'output_index':0,'part':part}
        yield {'type':'response.output_item.done','output_index':0,'item':item}
        emitted.append(item)
    for _,call in sorted(calls.items()):
        idx=len(emitted)
        item={'type':'function_call','id':'fc_'+rid+'_'+str(idx),
              'call_id':call['id'],'name':call['name'],'arguments':call['data'],'status':'completed'}
        yield {'type':'response.output_item.added','output_index':idx,
               'item':{**item,'arguments':'','status':'in_progress'}}
        yield {'type':'response.function_call_arguments.delta','item_id':item['id'],
               'output_index':idx,'delta':item['arguments']}
        yield {'type':'response.function_call_arguments.done','item_id':item['id'],
               'output_index':idx,'arguments':item['arguments']}
        yield {'type':'response.output_item.done','output_index':idx,'item':item}
        emitted.append(item)
    inp=int(usage.get('prompt_tokens') or 0)
    out=int(usage.get('completion_tokens') or 0)
    response.update(output=emitted,status='completed',
                    usage={'input_tokens':inp,'output_tokens':out,'total_tokens':inp+out})
    yield {'type':'response.completed','response':response}

class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args):pass
    def fail(self,status,detail):
        data=encode({'error':{'type':'provider_error','message':detail}})
        self.send_response(status)
        self.send_header('Content-Type','application/json')
        self.send_header('Content-Length',str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        cfg=self.server.profile
        if (self.path!='/v1/responses' or not secrets.compare_digest(
                self.headers.get('Authorization','').encode(),('Bearer '+self.server.token).encode())):
            return self.fail(403,'Access denied')
        conn=None
        streaming=False
        try:
            size=int(self.headers.get('Content-Length','0'))
            if not 0<size<=MAX:return self.fail(413,explain(413))
            raw=self.rfile.read(size)
            if self.headers.get('Content-Encoding')=='zstd':
                from compression import zstd
                with zstd.open(io.BytesIO(raw),'rb') as src:
                    raw=src.read(MAX+1)
                if len(raw)>MAX:return self.fail(413,explain(413))
            req=json.loads(raw)
            model=cfg['model']
            chat=cfg['mode']=='chat'
            if chat:
                payload=chat_payload(req,model)
            else:
                payload={k:req[k] for k in ('instructions','input','stream','tool_choice','parallel_tool_calls','reasoning','store','include') if k in req}
                payload['model']=model
                payload['tools']=[t for t in req.get('tools',[]) if t.get('type')=='function' and t.get('name') in ALLOWED]
            conn,res=send_remote(cfg,'/chat/completions' if chat else '/responses',payload)
            if res.status!=200:
                n=res.status
                return self.fail(n if 400<=n<600 else 502,'HTTP '+str(n)+' · '+explain(n))
            self.send_response(200)
            self.send_header('Content-Type','text/event-stream; charset=utf-8')
            self.send_header('Cache-Control','no-store')
            self.end_headers()
            streaming=True
            stream=events(packets(res),model) if chat else packets(res)
            for seq,event in enumerate(stream):
                if chat: event['sequence_number']=seq
                if 'error' in event and event['error']:
                    raise ValueError('remote stream error')
                self.wfile.write(b'data: '+encode(event)+b'\n\n')
                self.wfile.flush()
        except (ConnectionResetError,BrokenPipeError):return
        except Exception as e:
            if isinstance(e,ssl.SSLError): msg='TLS 证书校验失败，请核对地址和系统时间。'
            elif isinstance(e,TimeoutError): msg='模型服务等待超时，请检查网络。'
            elif isinstance(e,(OSError,http.client.HTTPException)):msg='连接模型服务失败，请检查 DNS、网络或服务地址。'
            else: msg='模型回复中断或工具格式不兼容。未自动重试，请核对任务状态。'
            if streaming:
                self.wfile.write(b'data: '+encode({'type':'response.failed','response':{'id':'resp_incomplete',
                    'status':'failed','error':{'code':'server_error','message':msg}}})+b'\n\n')
            else: self.fail(502,msg)
        finally:
            if conn:conn.close()

class Adapter(ThreadingHTTPServer):
    daemon_threads=True
    def handle_error(self,request,client_address):pass
    def get_request(self):
        sock,addr=super().get_request()
        sock.settimeout(20)
        return sock,addr
    def __init__(self,profile):
        super().__init__(('127.0.0.1',0),Handler)
        self.profile=profile
        self.token=secrets.token_urlsafe(32)

def read_profile():
    raw=bytearray()
    while len(raw)<16384:
        c=os.read(0,1)
        if c==b'\n':break
        if not c:raise ValueError('incomplete configuration')
        raw.extend(c)
    value=json.loads(raw)
    endpoint(value['base'])
    if value.get('mode') not in ('chat','responses'):raise ValueError('invalid protocol')
    if value.get('key') and not re.fullmatch('[!-~]{1,4096}',value['key']):raise ValueError('invalid key')
    return value

def serve(p,binary):
    if not valid_model(p['model']):raise ValueError('invalid model')
    ident=hashlib.sha256((p['mode']+'\n'+p['base']).encode()).hexdigest()[:24]
    private=Path.home()/'.codex-pad'/ident
    private.mkdir(exist_ok=True,parents=True,mode=0o700)
    with Adapter(p) as server:
        threading.Thread(target=server.serve_forever,daemon=True).start()
        opts={
            # CLI 0.179 selects the namespaced code-mode protocol for some model
            # names. Chat needs flat functions. The upstream model stays in p.
            'model':'codexpad-chat' if p['mode']=='chat' else p['model'],
            'model_provider':'codexpad',
            'model_providers.codexpad.name':'Codex Pad',
            'model_providers.codexpad.base_url':'http://127.0.0.1:'+str(server.server_port)+'/v1',
            'model_providers.codexpad.env_key':'PAD_LOOPBACK_TOKEN',
            'model_providers.codexpad.wire_api':'responses',
            'model_providers.codexpad.requires_openai_auth':False,
            'model_providers.codexpad.supports_websockets':False,
            'model_providers.codexpad.request_max_retries':0,
            'model_providers.codexpad.stream_max_retries':0,
            'check_for_update_on_startup':False, 'analytics.enabled':False,
        }
        args=[binary,'app-server','--listen','stdio://']
        for k,v in opts.items():args.extend(['-c',k+'='+json.dumps(v,ensure_ascii=False)])
        env=dict(os.environ,CODEX_HOME=str(private),PAD_LOOPBACK_TOKEN=server.token,
                 NO_PROXY='127.0.0.1',RUST_LOG='error')
        try:
            return subprocess.call(args,env=env)
        finally: server.shutdown()

if __name__=='__main__':
    if sys.argv[1]=='probe':
        try: print(encode(probe(read_profile())).decode())
        except ssl.SSLError:print('{"error":"TLS 证书校验失败"}')
        except TimeoutError:print('{"error":"等待服务超时"}')
        except Exception:print('{"error":"连接失败，请检查网络和接口地址"}')
    else:
        sys.exit(serve(read_profile(),'/opt/openai/bin/codex'))

