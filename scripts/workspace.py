
import re,base64, hashlib, json, os, stat, sys, fcntl, secrets
def reply(**fields):
    print(json.dumps(fields,ensure_ascii=False,separators=(",",":")))
def check(test,msg):
    if not test: raise ValueError(msg)
def valid(name):
    return name not in ("", ".", "..") and "/" not in name and "\0" not in name
def read_document(fd):
    a=os.fstat(fd)
    check(stat.S_ISREG(a.st_mode),"仅能打开普通文件")
    check(a.st_size<=LIMIT,"此文件超过 2 MiB，请在终端查看")
    os.lseek(fd,0,0)
    data=os.read(fd,a.st_size+1)
    b=os.fstat(fd)
    check(len(data)==a.st_size and a.st_mtime_ns==b.st_mtime_ns and a.st_ctime_ns==b.st_ctime_ns,"文件已变化，请重新打开")
    check(b"\0" not in data,"不支持二进制文件")
    data.decode("utf-8","strict")
    sig=hashlib.sha256(data+repr((a.st_dev,a.st_ino,a.st_mtime_ns,a.st_ctime_ns)).encode()).hexdigest()
    return data,sig

import subprocess, time
LIMIT=2*1024*1024
def search(q):
    term=q.get('term','')
    check(0<len(term)<=500 and '\n' not in term,'关键词不能为空或过长')
    opts=['rg','--no-config','--json','--line-number','--max-filesize','2M','--color','never']
    if q.get('hidden'):opts.append('--hidden')
    if not q.get('regex'):opts.append('--fixed-strings')
    if not q.get('case'):opts.append('--ignore-case')
    if q.get('glob'):opts.extend(['--glob',q['glob']])
    opts.extend(['--glob','!**/.git/**'])
    matches=[]
    more=False
    with subprocess.Popen(['timeout','10',*opts,'--',term,'.'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT) as proc:
        err=''
        for line in proc.stdout:
            try: row=json.loads(line)
            except ValueError:
                if len(err)<900:err+=line.decode('utf8','replace')
                continue
            if row.get('type')!='match':continue
            data=row['data']
            path=data.get('path',{}).get('text')
            if path is None:continue
            txt=data['lines'].get('text')
            if not txt:continue
            col=data['submatches'][0]['start'] if data.get('submatches') else 0
            prefix=txt.encode()[:col].decode('utf8','ignore')
            start=max(0,len(prefix)-50)
            excerpt=('…' if start else '')+txt[start:start+260].strip()
            matches.append([path.removeprefix('./'),data['line_number'],excerpt,len(prefix.encode('utf-16-le'))//2])
            if len(matches)>=180:
                more=True
                proc.terminate()
                break
        code=proc.wait(4)
        if not more and code not in (0,1):
            check(bool(matches),err[:450] or ('搜索超时，请缩小范围' if code==124 else '搜索失败'))
            more=True
        reply(matches=matches,more=more)

def git(*args, allow=(0,), extra=(), cap=1200000):
    base=['git','--literal-pathspecs','--no-optional-locks','--no-pager','-c','color.ui=false',
          '-c','core.quotepath=false','-c','core.fsmonitor=false','-c','core.hooksPath=/dev/null','-c','log.showSignature=false']
    env=dict(os.environ,GIT_TERMINAL_PROMPT='0',LC_ALL='C.UTF-8')
    out=subprocess.run(base+list(extra)+list(args),stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,timeout=20,env=env)
    if out.returncode not in allow:
        raise ValueError((out.stderr or out.stdout or b'Git command failed')[:1000].decode('utf8','replace').strip())
    if cap is None:return out.stdout
    data=out.stdout[:cap].decode('utf8','replace')
    if cap==450000 and len(out.stdout)>cap:data+='\n… [预览已截断，请在终端检查完整差异]'
    return data

def git_path(path):
    check(isinstance(path,str) and path and not path.startswith('/') and all(valid(x) for x in path.split('/')),'文件路径无效')
    check(not path.startswith('.git/') and path!='.git','不能操作 Git 内部文件')
    return path

def staged_revision():
    head=git('rev-parse','--verify','HEAD',allow=(0,128),cap=None)
    index=git('ls-files','--stage','-z',cap=None)
    return hashlib.sha256(head+b'\0'+index).hexdigest()

def git_action(q):
    op=q['op']
    if op=='init':
        check(not os.path.lexists('.git') and not git('rev-parse','--git-dir',allow=(0,128)).strip(),'目录已有 Git 仓库，请刷新')
        return reply(summary=git('init','-b','main','-q'))
    top=git('rev-parse','--show-toplevel',allow=(0,128)).removesuffix('\n')
    if not top and op=='status' and not os.path.lexists('.git'):
        return reply(missing=True)
    check(top==os.getcwd(),'请从仓库根目录打开 Git 面板')
    if op=='status':
        revision=staged_revision()
        raw=git('status','--porcelain=v1','-z','--untracked-files=all','--no-renames')
        records=[(row[:2],row[3:]) for row in raw.split('\0')[:-1] if len(row)>3]
        branch=git('symbolic-ref','--short','-q','HEAD',allow=(0,1)).strip()
        head=git('rev-parse','--verify','--short','HEAD',allow=(0,128)).strip()
        user=git('config','--get','user.name',allow=(0,1)).strip()
        email=git('config','--get','user.email',allow=(0,1)).strip()
        history=[]
        if head:
            log=git('log','-20','--format=%h%x00%an%x00%as%x00%s','--no-show-signature')
            history=[row.split('\0',3) for row in log.splitlines() if row.count('\0')==3]
        check(revision==staged_revision(),'暂存区正在变化，请刷新')
        return reply(revision=revision,entries=records[:600],more=len(records)>600 or not raw.endswith('\0') and bool(raw),
                     branch=branch or head,head=head,user=user,email=email,history=history)
    if op=='diff':
        rev=q.get('revision','')
        if rev:
            check(re.fullmatch('[a-f0-9]{4,64}',rev),'提交编号无效')
            return reply(diff=git('show','--no-ext-diff','--no-textconv','--stat','--patch','--format=short',rev,'--',cap=450000))
        path=q.get('path')
        args=['diff','--no-ext-diff','--no-textconv','--stat','--patch','--no-renames']
        if q.get('staged'):args.append('--cached')
        if path and q.get('untracked'):
            path=git_path(path)
            check(stat.S_ISREG(os.stat(path,follow_symlinks=False).st_mode),'无法查看链接或特殊文件')
            check(os.stat(path).st_size<=LIMIT,'文件太大，无法预览')
            return reply(diff=git(*args,'--no-index','--','/dev/null',path,allow=(0,1),cap=450000))
        args.append('--')
        if path:args.append(git_path(path))
        return reply(diff=git(*args,cap=450000))
    if op in ('stage','unstage'):
        path=git_path(q.get('path'))
        check(not os.path.isdir(path) or os.path.islink(path),'请在终端处理整个目录')
        if op=='stage':git('add','--',path)
        else:git('reset','-q','--',path)
        return reply(ok=True)
    if op=='commit':
        message=q.get('message','').strip()
        check(0<len(message)<4096,'请填写提交说明')
        name=q.get('user','').strip()
        email=q.get('email','').strip()
        check(name and '@' in email and all(c not in name+email for c in '<>\n\r\0'),'请输入当前提交的姓名和邮箱')
        check(q.get('revision')==staged_revision(),'暂存区或 HEAD 已变化，请重新核对后提交')
        check(not any(os.path.exists(git('rev-parse','--git-path',x).strip()) for x in ('MERGE_HEAD','CHERRY_PICK_HEAD','REVERT_HEAD','rebase-apply','rebase-merge')),'仓库存在待完成的 Git 操作，请在终端中处理')
        result=git('commit','--no-gpg-sign','-m',message,extra=('-c','user.name='+name,'-c','user.email='+email))
        return reply(summary=result[:600])
    raise ValueError('不支持的 Git 操作')


def run(q):
    if q['op']=='search':return search(q)
    if q['op'] in ('init','status','stage','unstage','commit','diff'):return git_action(q)
    dflags=os.O_DIRECTORY|os.O_RDONLY|os.O_NOFOLLOW
    df=os.open(".",dflags)
    for part in q["dir"]:
        check(valid(part),"目录名无效")
        nxt=os.open(part,dflags,dir_fd=df)
        os.close(df)
        df=nxt
    op=q["op"]
    if op=="list":
        items=[]
        with os.scandir(df) as scan:
            for x in scan:
                if not q["dot"] and x.name.startswith("."): continue
                try:
                    x.name.encode("utf-8")
                    info=x.stat(follow_symlinks=False)
                except (OSError, UnicodeError): continue
                kind="d" if stat.S_ISDIR(info.st_mode) else "f" if stat.S_ISREG(info.st_mode) else "x"
                items.append([x.name,kind,info.st_size])
        items.sort(key=lambda r:(r[1]!="d",r[0].casefold()))
        pos=min(q["pos"],max(0,(len(items)-1)//100*100))
        return reply(entries=items[pos:pos+100],pos=pos,total=len(items))
    name=q["file"]
    check(valid(name),"文件名无效")
    if op=="mkdir":
        os.mkdir(name,mode=0o755,dir_fd=df)
        return reply(ok=True)
    check(op in ("create","read","write","check"),"不支持的操作")
    flags=os.O_NOFOLLOW|os.O_RDONLY|os.O_NONBLOCK
    if op=="create":
        fd=os.open(name,os.O_EXCL|os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o644,dir_fd=df)
    else:
        check(stat.S_ISREG(os.stat(name,dir_fd=df,follow_symlinks=False).st_mode),"不能打开目录、设备或符号链接")
        fd=os.open(name,flags,dir_fd=df)
    if op=="write":
        fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
        old=os.fstat(fd)
        check(old.st_nlink==1 and old.st_uid==os.geteuid(),"请仅保存当前用户拥有的非硬链接文件")
        check(not set(os.listxattr(fd))-{"security.selinux"},"含扩展属性的文件请用专用工具编辑")
        def recheck():
            current=os.stat(name,dir_fd=df,follow_symlinks=False)
            check(os.path.samestat(current,old) and read_document(fd)[1]==q["sig"],"磁盘版本已变更。已保留草稿，请复制后重新打开文件")
        recheck()
        body=base64.b64decode(q["body"],validate=True)
        check(len(body)<=LIMIT and b"\0" not in body,"内容超出编辑限制")
        body.decode("utf-8","strict")
        tmp=".codexpad-"+secrets.token_hex(16)
        t=os.open(tmp,os.O_CREAT|os.O_EXCL|os.O_WRONLY|os.O_NOFOLLOW,0o600,dir_fd=df)
        swapped=False
        try:
            with os.fdopen(t,"wb") as stream:
                stream.write(body)
                stream.flush()
                os.fchmod(stream.fileno(),old.st_mode&0o777)
                os.fsync(stream.fileno())
            recheck()
            os.replace(tmp,name,src_dir_fd=df,dst_dir_fd=df)
            swapped=True
            os.fsync(df)
        finally:
            if not swapped:
                try: os.unlink(tmp,dir_fd=df)
                except FileNotFoundError: pass
        os.close(fd)
        fd=os.open(name,flags,dir_fd=df)
    data,sig=read_document(fd)
    if op=="write": check(data==body,"保存后文件再次变化，请重新核对")
    if op=="check":return reply(sig=sig)
    reply(body=base64.b64encode(data).decode(),sig=sig)
try:
    run(json.load(sys.stdin))
except UnicodeError:
    reply(error="仅能打开 UTF-8 文本文件")
except FileExistsError:
    reply(error="已存在同名文件")
except FileNotFoundError:
    reply(error="文件或目录已移动，请刷新")
except BlockingIOError:
    reply(error="文件正在被另一个进程编辑")
except PermissionError:
    reply(error="当前用户没有访问权限")
except (OSError,ValueError,subprocess.TimeoutExpired,KeyError,TypeError) as err:
    reply(error=str(err))
