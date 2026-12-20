"""Exercise the actual -I -u -c preview process using only loopback and temp files."""
from http.client import HTTPConnection
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import unittest
from urllib.parse import quote, urlsplit

SCRIPT = Path(__file__).with_name('preview.py').read_text()


class PreviewTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix='pad-preview-')
        self.addCleanup(temp.cleanup)
        self.project = Path(temp.name)
        self.public = self.project / 'public'
        self.public.mkdir()
        self.index = self.public / 'index.html'
        self.index.write_text('<h1>预览</h1>')

    def start(self, error=False):
        proc = subprocess.Popen([sys.executable, '-I', '-u', '-c', SCRIPT],
                                cwd=self.project, stdin=subprocess.PIPE,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.addCleanup(self.finish, proc)
        self.assertTrue(select.select([proc.stdout], [], [], 5)[0])
        result = json.loads(proc.stdout.readline())
        if error:
            self.assertEqual(set(result), {'error'})
            self.assertIn('public/index.html', result['error'])
            self.assertEqual(proc.wait(3), 0)
            return
        self.assertEqual(set(result), {'url'})
        self.assertRegex(result['url'], r'^http://127\.0\.0\.1:\d+/[0-9a-f]{32}/index\.html$')
        self.url = urlsplit(result['url'])
        self.prefix = self.url.path.removesuffix('index.html')
        return proc

    def finish(self, proc):
        try:
            out, err = proc.communicate(timeout=3)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.communicate()
            self.fail('preview did not exit on EOF')
        self.assertEqual((proc.returncode, out, err), (0, b'', b''))

    def request(self, path, status=200, method='GET', headers=None):
        conn = HTTPConnection(self.url.hostname, self.url.port, timeout=3)
        try:
            conn.request(method, path, headers=headers or {})
            response = conn.getresponse()
            self.assertEqual(response.status, status, path)
            body = response.read()
            if status != 200 or method == 'HEAD':
                self.assertEqual(body, b'')
            return response.headers, body
        finally:
            conn.close()

    def test_assets_headers_reload_and_stop(self):
        assets = self.public / 'assets'
        assets.mkdir()
        (assets / '蓝 色.css').write_text('body{}')
        (assets / 'main.js').write_text('alert(1)')
        proc = self.start()
        headers, body = self.request(self.url.path)
        self.assertEqual(body, self.index.read_bytes())
        self.assertEqual(headers.get_content_type(), 'text/html')
        self.assertEqual(headers['Cache-Control'], 'no-store')
        self.assertEqual(headers['Referrer-Policy'], 'no-referrer')
        self.assertEqual(headers['X-Content-Type-Options'], 'nosniff')
        self.assertEqual(headers['Cross-Origin-Resource-Policy'], 'same-origin')
        for guard in ('default-src', 'connect-src', 'frame-src', 'form-action',
                      'base-uri', 'frame-ancestors', 'worker-src'):
            self.assertIn(guard + " 'none'", headers['Content-Security-Policy'])
        css = self.prefix + 'assets/' + quote('蓝 色.css') + '?v=1'
        self.assertEqual(self.request(css)[1], b'body{}')
        self.assertEqual(self.request(css, method='HEAD')[0]['Content-Length'], '6')
        js = self.request(self.prefix + 'assets/main.js')
        self.assertEqual(js[0].get_content_type(), 'text/javascript')
        self.index.write_text('new')
        self.assertEqual(self.request(self.url.path)[1], b'new')
        proc.stdin.write(b'STOP\n')
        proc.stdin.flush()
        self.assertEqual(proc.wait(3), 0)

    def test_private_path_and_methods(self):
        self.start()
        old = self.prefix
        self.start()
        self.assertNotEqual(old, self.prefix)
        for path in ('/', '/index.html', old + 'index.html', '/' + self.url.path):
            self.request(path, 404)
        self.request(self.url.path, 404, headers={'Host': 'example.invalid'})
        self.request(self.url.path, 404, headers={'Content-Length': '10'})
        self.request(self.url.path, 501, method='POST')

    def test_no_hidden_files_links_special_files_or_traversal(self):
        (self.project / 'outside.js').write_text('private')
        (self.public / '.secret.js').write_text('hidden')
        (self.public / '.dir').mkdir()
        (self.public / '.dir/a.js').write_text('hidden')
        (self.public / 'settings.py').write_text('private')
        (self.public / 'other.html').write_text('other')
        (self.public / 'link.js').symlink_to('../outside.js')
        (self.public / 'hard.js').hardlink_to(self.project / 'outside.js')
        (self.public / 'dir').symlink_to('..')
        (self.public / 'sub').mkdir()
        os.mkfifo(self.public / 'fifo.js')
        with (self.public / 'big.png').open('wb') as f:
            f.truncate(8 * 1024 * 1024 + 1)
        self.start()
        for path in ('', 'sub/', 'sub', 'settings.py', 'other.html', 'link.js',
                     'hard.js', 'dir/outside.js', 'fifo.js', 'big.png', '.secret.js',
                     '%2Esecret.js', '.dir/a.js', '../outside.js', '%2e%2e/outside.js',
                     '%2foutside.js', 'a%5cb.js', '%00.js', '%ff.js', 'sub//a.js'):
            with self.subTest(path=path):
                self.request(self.prefix + path, 404)
        self.public.rename(self.project / 'moved')
        self.public.symlink_to('moved')
        self.request(self.url.path, 404)

    def test_invalid_entry_fails_before_listen(self):
        self.index.unlink()
        self.start(error=True)
        (self.project / 'outside.html').write_text('private')
        self.index.symlink_to('../outside.html')
        self.start(error=True)
        self.index.unlink()
        self.index.hardlink_to(self.project / 'outside.html')
        self.start(error=True)


if __name__ == '__main__':
    unittest.main()
