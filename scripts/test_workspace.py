"""Exercise the workspace service in a disposable project."""
import base64
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).with_name('workspace.py').read_text()
class Workspace(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory(prefix='pad-lab-')
        self.addCleanup(self.temp.cleanup)
        self.path=Path(self.temp.name)
    def req(self,kind,bad=False,**opts):
        res=subprocess.run([sys.executable,'-I','-c',SCRIPT],cwd=self.path,check=True,
            input=json.dumps(dict({'op':kind,'dir':[]},**opts)).encode(),stdout=subprocess.PIPE)
        result=json.loads(res.stdout)
        self.assertEqual('error' in result,bad,result.get('error',''))
        return result
    def git(self,*args):
        subprocess.run(['git',*args],cwd=self.path,check=True,capture_output=True)
    def test_roundtrip(self):
        key='李 四$"a".py'
        self.req('mkdir',file='源码')
        f=dict(file=key,dir=['源码'])
        one=self.req('create',**f)
        self.assertEqual(one['sig'],self.req('check',**f)['sig'])
        self.req('create',bad=True,**f)
        self.assertEqual(self.req('list',dot=False,pos=0,dir=['源码'])['entries'],[[key,'f',0]])
        s=('# 你好 python\r\n'*150000).encode()[:2097000]
        s=s.decode(errors='ignore').encode()
        text=base64.b64encode(s).decode()
        self.assertGreater(len(s),1900000)
        two=self.req('write',**f,sig=one['sig'],body=text)
        self.assertEqual(two['body'],text)
        self.assertEqual((self.path/'源码'/key).read_bytes(),s)
        self.assertEqual(self.req('read',**f)['sig'],two['sig'])
        self.req('write',**f,sig=one['sig'],body='',bad=True)
        (self.path/'源码'/key).write_text('external')
        self.req('write',**f,sig=two['sig'],body='',bad=True)
        self.assertEqual((self.path/'源码'/key).read_text(),'external')
    def test_guards(self):
        self.req('read',file='passwd',dir=['..','etc'],bad=True)
        self.req('create',file='../x',bad=True)
        (self.path/'a').write_text('ok')
        (self.path/'b').symlink_to('a')
        self.req('read',file='b',bad=True)
        (self.path/'c').write_bytes(b'x\0z')
        self.req('read',file='c',bad=True)
        (self.path/'large').write_bytes(b'x'*(2097152+1))
        self.req('read',file='large',bad=True)
        (self.path/'hard').hardlink_to(self.path/'a')
        self.req('write',file='a',body='',sig=self.req('read',file='a')['sig'],bad=True)
        self.assertEqual((self.path/'a').read_text(),'ok')
    def test_search(self):
        (self.path/'a.py').write_text('start\n注释😃 Print(42)\n')
        (self.path/'b.txt').write_text('print(77)')
        (self.path/'.hidden').write_text('PRINT(1)')
        self.assertEqual(len(self.req('search',term='print')['matches']),2)
        self.assertEqual(len(self.req('search',term='print',hidden=True)['matches']),3)
        self.assertEqual(len(self.req('search',term='print',case=True)['matches']),1)
        item=self.req('search',term=r'Pr.nt\(',glob='*.py',regex=True)['matches'][0]
        self.assertEqual((item[0],item[1],item[3]),('a.py',2,5))
        self.req('search',term='[',regex=True,bad=True)
        self.assertEqual(len(self.req('search',term='--config')['matches']),0)
    def test_git(self):
        self.assertTrue(self.req('status')['missing'])
        self.req('init')
        self.req('init',bad=True)
        key='-含 空格?.py'
        file=self.path/key
        file.write_text('print(42)\n')
        self.assertEqual(self.req('status')['entries'],[['??',key]])
        self.assertIn('+print(42)',self.req('diff',path=key,untracked=True)['diff'])
        self.req('stage',path=key)
        self.assertEqual(self.req('status')['entries'],[['A ',key]])
        self.req('unstage',path=key)
        self.assertEqual(self.req('status')['entries'],[['??',key]])
        self.req('stage',path=key)
        self.assertIn('+print(42)',self.req('diff',path=key,staged=True)['diff'])
        revision=self.req('status')['revision']
        self.req('commit',message='测试',user='Local',email='local@invalid.local',bad=True,revision='stale')
        self.req('commit',revision=revision,message='首次提交',user='Local Test',email='lab@invalid.local')
        status=self.req('status')
        self.assertEqual(status['branch'],'main')
        self.assertEqual(status['entries'],[])
        self.assertEqual(status['history'][0][3],'首次提交')
        self.assertIn('+print(42)',self.req('diff',revision=status['head'])['diff'])
        file.write_text('print(43)\n')
        self.assertIn('+print(43)',self.req('diff',path=key)['diff'])
        self.req('stage',path=key)
        self.req('unstage',path=key)
        self.assertEqual(self.req('status')['entries'],[[' M',key]])
        self.req('stage',path='../bad',bad=True)
        self.req('diff',revision='--bad',bad=True)
if __name__=='__main__':unittest.main()

