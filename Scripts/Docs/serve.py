#!/usr/bin/env python3
"""Serves a built documentation site below its path prefix, as GitHub Pages does.

    python3 Scripts/Docs/serve.py SITE [--port 8000]

Open http://localhost:8000/<prefix>/. A directory serves its index.html, and a
missing file serves the site's 404.html with status 404.
"""
import argparse
import functools
import http.server
import json
import os
import sys


class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, prefix, **kwargs):
        self.prefix = prefix
        super().__init__(*args, **kwargs)

    def translate_path(self, path):
        clean = path.split('?', 1)[0].split('#', 1)[0]
        if not clean.startswith(self.prefix):
            return os.path.join(self.directory, '\0missing')
        return super().translate_path('/' + clean[len(self.prefix):])

    def send_head(self):
        path = self.translate_path(self.path)
        if os.path.isdir(path) and not self.path.split('?', 1)[0].endswith('/'):
            return super().send_head()
        if os.path.isdir(path):
            path = os.path.join(path, 'index.html')
        if not os.path.exists(path):
            page = os.path.join(self.directory, '404.html')
            body = open(page, 'rb').read() if os.path.exists(page) else b'not found'
            self.send_response(404)
            self.send_header('Content-Type', 'text/html; charset=utf-8')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return None
        return super().send_head()

    def log_message(self, *args):
        pass


def main(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument('site')
    parser.add_argument('--port', type=int, default=8000)
    args = parser.parse_args(argv)
    site = os.path.abspath(args.site)
    prefix = json.load(open(os.path.join(site, 'build-info.json')))['pathPrefix']
    handler = functools.partial(Handler, directory=site, prefix=prefix)
    server = http.server.ThreadingHTTPServer(('127.0.0.1', args.port), handler)
    print(f'http://localhost:{args.port}{prefix}')
    server.serve_forever()


if __name__ == '__main__':
    main(sys.argv[1:])
