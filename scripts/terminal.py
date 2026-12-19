"""Private, non-root PTY supervisor for one terminal tab.

The Android host passes control records via stdin. Terminal output travels only
to stdout. The child never sees a control channel. Closing the pipe tears down
this PID namespace, including any background jobs.
"""
import base64
import errno
import fcntl
import os
import pty
import selectors
import signal
import struct
import sys
import termios
from pathlib import Path

def start(cwd, cols, rows):
    path = Path(cwd).resolve(strict=True)
    if not path.is_relative_to('/workspace') or not path.is_dir():
        raise RuntimeError('项目不在工作区内')
    os.chdir(path)
    pid, master = pty.fork()
    if not pid:
        fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack('HHHH', rows, cols, 0, 0))
        os.environ.update(PS1=r'\[\033[1;32m\]pad\[\033[0m\] \[\033[1;34m\]\w\[\033[0m\] \$ ',
                          COLORTERM='truecolor', HISTCONTROL='ignoreboth',
                          HISTFILE='/dev/null', HISTSIZE='2000', PAGER='less')
        os.execl('/bin/bash', 'bash', '--noprofile', '--norc', '-i')
    os.set_blocking(master, False)
    sel = selectors.DefaultSelector()
    sel.register(0, selectors.EVENT_READ)
    sel.register(master, selectors.EVENT_READ)
    ctrl, pending = bytearray(), bytearray()
    os.write(1, b'\x1b[0m')
    try:
        while True:
            for ready, mask in sel.select():
                if ready.fd == 0:
                    chunk = os.read(0, 65536)
                    if not chunk: return
                    ctrl.extend(chunk)
                    while b'\n' in ctrl:
                        n=ctrl.index(10)
                        line=bytes(ctrl[:n])
                        del ctrl[:n+1]
                        if line==b'Q': return
                        if line.startswith(b'D '):
                            pending.extend(base64.b64decode(line[2:],validate=True))
                            if len(pending)>1048576: raise ValueError('输入超过缓冲区')
                            sel.modify(master,selectors.EVENT_READ|selectors.EVENT_WRITE)
                        elif line.startswith(b'R '):
                            _, c, r = line.split()
                            size=struct.pack('HHHH', int(r), int(c), 0, 0)
                            fcntl.ioctl(master,termios.TIOCSWINSZ,size)
                        else:
                            raise ValueError('未知控制记录')
                    if len(ctrl)>200000: raise ValueError('控制记录过长')
                else:
                    if mask & selectors.EVENT_WRITE and pending:
                        try: del pending[:os.write(master,pending)]
                        except BlockingIOError: pass
                        if not pending: sel.modify(master,selectors.EVENT_READ)
                    if mask & selectors.EVENT_READ:
                        try: data=os.read(master,32768)
                        except BlockingIOError: continue
                        except OSError as err:
                            if err.errno==errno.EIO: return
                            raise
                        if not data: return
                        view=memoryview(data)
                        while view: view=view[os.write(1,view):]
    finally:
        sel.close()
        os.close(master)
        try: os.killpg(pid,signal.SIGHUP)
        except ProcessLookupError: pass

if __name__=='__main__':
    start(base64.b64decode(sys.argv[1],validate=True).decode(),int(sys.argv[2]),int(sys.argv[3]))

