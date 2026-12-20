"""Loopback static preview. The launcher has already validated the project cwd."""
import json
import os
import secrets
import socketserver
import stat
import sys
import threading
from http.server import BaseHTTPRequestHandler
from urllib.parse import unquote

MAX_FILE = 8 * 1024 * 1024
DIRECTORY = os.O_DIRECTORY | os.O_RDONLY | os.O_NOFOLLOW
ASSETS = {
    '.css': 'text/css; charset=utf-8', '.js': 'text/javascript; charset=utf-8',
    '.mjs': 'text/javascript; charset=utf-8', '.svg': 'image/svg+xml',
    '.png': 'image/png', '.gif': 'image/gif', '.webp': 'image/webp',
    '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.avif': 'image/avif',
    '.ico': 'image/x-icon', '.woff': 'font/woff', '.woff2': 'font/woff2',
    '.ttf': 'font/ttf', '.otf': 'font/otf', '.mp3': 'audio/mpeg',
    '.wav': 'audio/wav', '.ogg': 'audio/ogg', '.mp4': 'video/mp4',
    '.webm': 'video/webm',
}
CSP = (
    "default-src 'none'; base-uri 'none'; form-action 'none'; "
    "frame-ancestors 'none'; frame-src 'none'; object-src 'none'; "
    "worker-src 'none'; connect-src 'none'; sandbox allow-scripts allow-same-origin; "
    "script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; "
    "img-src 'self' data:; font-src 'self' data:; media-src 'self'"
)


def read_public(path):
    parts = [unquote(p, errors='strict') for p in path.split('/')]
    for part in parts:
        if (not part or part.startswith('.') or '/' in part or '\\' in part
                or '%' in part or not part.isprintable()):
            raise ValueError
    mime = ('text/html; charset=utf-8' if path == 'index.html'
            else ASSETS.get(os.path.splitext(parts[-1])[1].lower()))
    if not mime:
        raise ValueError

    # Resolve each component against an open directory, never following links.
    directory = os.open('public', DIRECTORY)
    try:
        for part in parts[:-1]:
            child = os.open(part, DIRECTORY, dir_fd=directory)
            os.close(directory)
            directory = child
        name = parts[-1]
        before = os.stat(name, dir_fd=directory, follow_symlinks=False)
        if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1:
            raise ValueError
        fd = os.open(name, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW, dir_fd=directory)
    finally:
        os.close(directory)
    with os.fdopen(fd, 'rb') as stream:
        info = os.fstat(fd)
        if (not os.path.samestat(before, info) or info.st_nlink != 1
                or not stat.S_ISREG(info.st_mode) or info.st_size > MAX_FILE):
            raise ValueError
        data = stream.read(info.st_size + 1)
        if len(data) != info.st_size or info.st_ctime_ns != os.fstat(fd).st_ctime_ns:
            raise ValueError
        return mime, data


class Handler(BaseHTTPRequestHandler):
    timeout = 5

    def log_message(self, *args):
        pass  # Never log the private path.

    def send_error(self, code, *args, **kwargs):
        # Never reflect a request target, method or exception in error pages.
        self.close_connection = True
        self.send_response_only(code)
        self.send_header('Content-Length', '0')
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()

    def do_GET(self):
        prefix = self.server.prefix
        if (self.request_version not in ('HTTP/1.0', 'HTTP/1.1')
                or self.headers.get_all('Host') != [self.server.host]
                or 'Transfer-Encoding' in self.headers
                or self.headers.get_all('Content-Length', ['0']) != ['0']
                or len(self.path) > 4096 or not self.path.startswith(prefix)
                or self.requestline.split()[1].startswith('//')):
            return self.send_error(404)
        try:
            mime, body = read_public(self.path[len(prefix):].split('?', 1)[0])
        except (OSError, ValueError):
            return self.send_error(404)
        self.send_response_only(200)
        self.send_header('Content-Type', mime)
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Content-Security-Policy', CSP)
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Referrer-Policy', 'no-referrer')
        self.send_header('X-DNS-Prefetch-Control', 'off')
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.send_header('X-Frame-Options', 'DENY')
        self.send_header('Cross-Origin-Resource-Policy', 'same-origin')
        self.send_header('Cross-Origin-Opener-Policy', 'same-origin')
        self.end_headers()
        if self.command == 'GET':
            self.wfile.write(body)

    do_HEAD = do_GET


# TCPServer avoids HTTPServer's reverse DNS lookup when binding the socket.
class Preview(socketserver.ThreadingMixIn, socketserver.TCPServer):
    daemon_threads = True

    def __init__(self):
        self.slots = threading.BoundedSemaphore(8)
        self.prefix = '/' + secrets.token_hex(16) + '/'
        super().__init__(('127.0.0.1', 0), Handler)
        self.host = '127.0.0.1:' + str(self.server_address[1])

    def process_request(self, request, address):
        if not self.slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, address)
        except Exception:
            self.slots.release()
            raise

    def process_request_thread(self, request, address):
        try:
            super().process_request_thread(request, address)
        finally:
            self.slots.release()

    def handle_error(self, request, address):
        pass  # A dropped browser connection must not write to stderr.


def main():
    try:
        read_public('index.html')
    except (OSError, ValueError):
        print(json.dumps({'error': '请在项目中创建可读取的 public/index.html，限 8 MiB 以内的普通文件，不支持链接。'}, ensure_ascii=False), flush=True)
        return
    try:
        server = Preview()
        thread = threading.Thread(target=server.serve_forever, args=(0.1,), daemon=True)
        thread.start()
    except (OSError, RuntimeError):
        print(json.dumps({'error': '无法启动本地预览，请稍后重试。'}, ensure_ascii=False), flush=True)
        return
    with server:
        try:
            print(json.dumps({'url': 'http://' + server.host + server.prefix + 'index.html'}), flush=True)
            while True:
                line = sys.stdin.buffer.readline(256)
                if not line or line.strip() == b'STOP':
                    break
        finally:
            server.shutdown()
            thread.join()


if __name__ == '__main__':
    main()
