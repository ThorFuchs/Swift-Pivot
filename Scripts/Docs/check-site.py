#!/usr/bin/env python3
"""Checks a built documentation site before it is published.

    python3 Scripts/Docs/check-site.py SITE [--source DIR] [--expect-modules A,B]
                                            [--expect-version V] [--expect-sha SHA]
                                            [--external] [--report FILE]

SITE is the output of Scripts/Docs/site.py. The checks:

  structure   the landing page, 404 page and build-info.json exist; every
              module's route, data file and navigator index exist and its
              archive is built for <prefix>/<Module>/.
  links       every href, src and srcset of every HTML page resolves to a file
              of the site, stays below the path prefix, and every #fragment of
              the landing page exists.
  docc        every local reference in the DocC render JSON (topics, images,
              downloads, videos) resolves inside its archive.
  version     the landing page, the DocC header bar and build-info.json state
              the same version and commit, and the expected ones if given.
  leaks       no page names the build machine's checkout paths.
  external    with --external: every https link of the landing page answers.

Exit status 1 lists every problem; 0 prints a summary.
"""
import argparse
import glob
import html.parser
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request


class Links(html.parser.HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.urls = []
        self.ids = set()
        self.templates = 0

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if 'id' in attrs:
            self.ids.add(attrs['id'])
        if tag == 'template':
            self.templates += 1
        for name in ('href', 'src'):
            if attrs.get(name):
                self.urls.append((tag, attrs[name]))
        if attrs.get('srcset'):
            for part in attrs['srcset'].split(','):
                if part.strip():
                    self.urls.append((tag, part.strip().split()[0]))


def parse(path):
    parser = Links()
    with open(path, encoding='utf-8') as f:
        parser.feed(f.read())
    return parser


class Checker:
    def __init__(self, args):
        self.args = args
        self.site = os.path.abspath(args.site)
        self.problems = []
        self.counts = {}
        info_path = os.path.join(self.site, 'build-info.json')
        if not os.path.exists(info_path):
            self.fail('structure', 'build-info.json is missing')
            self.info = {}
        else:
            self.info = json.load(open(info_path))
        self.prefix = self.info.get('pathPrefix', '/')

    def fail(self, area, message):
        self.problems.append(f'[{area}] {message}')

    def count(self, area, n=1):
        self.counts[area] = self.counts.get(area, 0) + n

    def local_file(self, path):
        """The file that a site path (below the prefix) serves, or None."""
        path = urllib.parse.unquote(path)
        full = os.path.normpath(os.path.join(self.site, path.lstrip('/')))
        if not (full == self.site or full.startswith(self.site + os.sep)):
            return None
        if os.path.isdir(full):
            full = os.path.join(full, 'index.html')
        return full if os.path.isfile(full) else None

    # -------------------------------------------------------------------
    def structure(self):
        for name in ('index.html', '404.html', 'build-info.json'):
            if not os.path.isfile(os.path.join(self.site, name)):
                self.fail('structure', f'{name} is missing')
        modules = self.info.get('modules', {})
        if not modules:
            self.fail('structure', 'build-info.json lists no modules')
        if self.args.expect_modules:
            expected = set(self.args.expect_modules.split(','))
            if set(modules) != expected:
                self.fail('structure', f'modules {sorted(modules)} differ from the expected {sorted(expected)}')
        for name, route in modules.items():
            lower = name.lower()
            if route != f'{name}/documentation/{lower}/':
                self.fail('structure', f'{name}: unexpected route {route}')
            for needed in (f'{route}index.html', f'{name}/data/documentation/{lower}.json',
                           f'{name}/index/index.json', f'{name}/index.html', f'{name}/theme-settings.json'):
                if not os.path.isfile(os.path.join(self.site, needed)):
                    self.fail('structure', f'{name}: {needed} is missing')
            shell = os.path.join(self.site, name, 'index.html')
            if os.path.isfile(shell):
                text = open(shell, encoding='utf-8').read()
                if f'var baseUrl = "{self.prefix}{name}/"' not in text:
                    self.fail('structure', f'{name}: index.html is not built for {self.prefix}{name}/')
            self.count('modules')
        for key, route in self.info.get('articles', {}).items():
            if not os.path.isfile(os.path.join(self.site, route, 'index.html')):
                self.fail('structure', f'article {key}: {route}index.html is missing')
            self.count('articles')

    # -------------------------------------------------------------------
    def links(self):
        pages = glob.glob(os.path.join(self.site, '**', '*.html'), recursive=True)
        self.landing_ids = set()
        landing = os.path.join(self.site, 'index.html')
        if os.path.isfile(landing):
            self.landing_ids = parse(landing).ids
        checked_docc = set()
        for page in sorted(pages):
            relative = os.path.relpath(page, self.site)
            top = relative.split(os.sep, 1)[0]
            # The DocC route pages are copies of one shell: check one per archive.
            is_docc = top in self.info.get('modules', {})
            if is_docc and relative != os.path.join(top, 'index.html'):
                if top in checked_docc:
                    continue
            if is_docc:
                checked_docc.add(top)
            parsed = parse(page)
            page_dir = '/' + os.path.dirname(relative).replace(os.sep, '/')
            for tag, url in parsed.urls:
                self.check_url(relative, page_dir, url, parsed.ids)
            self.count('pages')

    def check_url(self, page, page_dir, url, ids):
        parts = urllib.parse.urlsplit(url)
        if parts.scheme in ('http', 'https'):
            if parts.scheme == 'http':
                self.fail('links', f'{page}: insecure link {url}')
            self.external.add(url) if page == 'index.html' else None
            return
        if parts.scheme in ('mailto', 'data') or url.startswith('javascript:'):
            return
        if parts.scheme or parts.netloc:
            self.fail('links', f'{page}: unexpected link {url}')
            return
        if not parts.path:
            if parts.fragment and parts.fragment not in ids:
                self.fail('links', f'{page}: no element with id "{parts.fragment}"')
            self.count('links')
            return
        if parts.path.startswith('/'):
            if not parts.path.startswith(self.prefix):
                self.fail('links', f'{page}: {url} escapes the prefix {self.prefix}')
                return
            path = parts.path[len(self.prefix):]
        else:
            path = os.path.normpath(os.path.join(page_dir, parts.path)).lstrip('/')
            if path.startswith('..'):
                self.fail('links', f'{page}: {url} leaves the site')
                return
        target = self.local_file(path)
        if not target:
            self.fail('links', f'{page}: {url} does not resolve')
        elif parts.fragment and target == os.path.join(self.site, 'index.html'):
            if parts.fragment not in self.landing_ids:
                self.fail('links', f'{page}: {url}: no element with id "{parts.fragment}"')
        self.count('links')

    # -------------------------------------------------------------------
    def docc(self):
        for name in self.info.get('modules', {}):
            root = os.path.join(self.site, name)
            for path in glob.glob(os.path.join(root, 'data', '**', '*.json'), recursive=True):
                data = json.load(open(path, encoding='utf-8'))
                for key, ref in (data.get('references') or {}).items():
                    for url in reference_urls(ref):
                        self.check_docc_url(name, os.path.relpath(path, self.site), url)
                self.count('docc pages')

    def check_docc_url(self, module, page, url):
        parts = urllib.parse.urlsplit(url)
        if parts.scheme or parts.netloc or not parts.path.startswith('/'):
            return
        path = urllib.parse.unquote(parts.path)
        root = os.path.join(self.site, module)
        candidates = [root + path, root + '/data' + path.rstrip('/') + '.json', os.path.join(root + path, 'index.html')]
        if not any(os.path.isfile(c) for c in candidates):
            self.fail('docc', f'{page}: {url} does not resolve in {module}')
        self.count('docc references')

    # -------------------------------------------------------------------
    def version(self):
        version, commit = self.info.get('version'), self.info.get('commit')
        if self.args.expect_version and version != self.args.expect_version:
            self.fail('version', f'build-info.json says {version}, expected {self.args.expect_version}')
        if self.args.expect_sha and commit != self.args.expect_sha:
            self.fail('version', f'build-info.json says commit {commit}, expected {self.args.expect_sha}')
        if self.info.get('mode') == 'release':
            if (self.info.get('tag') or '').lstrip('v') != version:
                self.fail('version', f'release tag {self.info.get("tag")} does not match version {version}')
        elif self.info.get('mode') != 'preview':
            self.fail('version', f'unknown mode {self.info.get("mode")}')
        landing = os.path.join(self.site, 'index.html')
        if os.path.isfile(landing):
            text = open(landing, encoding='utf-8').read()
            if f'<meta name="docs:version" content="{version}">' not in text:
                self.fail('version', 'the landing page states another version')
            if f'<meta name="docs:commit" content="{commit}">' not in text:
                self.fail('version', 'the landing page states another commit')
            if f'from: &quot;{version}&quot;)' not in text and f'from: "{version}")' not in text:
                self.fail('version', f'the package line does not say from: "{version}"')
            if self.info.get('mode') == 'preview' and 'class="preview-banner"' not in text:
                self.fail('version', 'a preview lacks its preview banner')
            if self.info.get('mode') == 'release' and 'class="preview-banner"' in text:
                self.fail('version', 'a release shows the preview banner')
        for name in self.info.get('modules', {}):
            shell = os.path.join(self.site, name, 'index.html')
            if os.path.isfile(shell) and f'Documentation for {version}' not in open(shell, encoding='utf-8').read():
                self.fail('version', f'{name}: the header bar does not state {version}')
        self.count('version checks')

    # -------------------------------------------------------------------
    def leaks(self):
        needles = [p for p in (self.args.source and os.path.abspath(self.args.source),
                               os.environ.get('RUNNER_TEMP'), os.environ.get('GITHUB_WORKSPACE')) if p]
        needles += ['/Users/runner/', '/home/runner/', 'file://']
        for path in glob.glob(os.path.join(self.site, '**', '*'), recursive=True):
            if not path.endswith(('.html', '.json', '.css', '.js', '.svg')):
                continue
            # DocC's shells and render JSON are checked one archive at a time.
            text = open(path, encoding='utf-8', errors='replace').read()
            for needle in needles:
                if needle in text:
                    self.fail('leaks', f'{os.path.relpath(path, self.site)} contains {needle}')
                    break
            self.count('files scanned')

    # -------------------------------------------------------------------
    def external_links(self):
        for url in sorted(self.external):
            status = None
            for attempt in range(3):
                try:
                    request = urllib.request.Request(url, method='GET', headers={'User-Agent': 'docs-site-check'})
                    with urllib.request.urlopen(request, timeout=20) as response:
                        status = response.status
                    break
                except urllib.error.HTTPError as error:
                    status = error.code
                    if error.code not in (429, 500, 502, 503, 504):
                        break
                except (urllib.error.URLError, TimeoutError) as error:
                    status = str(error)
                time.sleep(2 * (attempt + 1))
            if status != 200:
                self.fail('external', f'{url}: {status}')
            self.count('external links')

    def run(self):
        self.external = set()
        self.structure()
        self.links()
        self.docc()
        self.version()
        self.leaks()
        if self.args.external:
            self.external_links()
        return not self.problems


def reference_urls(ref):
    if isinstance(ref.get('url'), str):
        yield ref['url']
    for variant in ref.get('variants') or []:
        if isinstance(variant.get('url'), str):
            yield variant['url']
    poster = ref.get('poster')
    if isinstance(poster, str) and poster.startswith('/'):
        yield poster


def main(argv):
    parser = argparse.ArgumentParser(description='Checks a built documentation site.')
    parser.add_argument('site')
    parser.add_argument('--source', help='the documented checkout, whose path must not appear in the site')
    parser.add_argument('--expect-modules', help='comma-separated modules the site must document')
    parser.add_argument('--expect-version')
    parser.add_argument('--expect-sha')
    parser.add_argument('--external', action='store_true', help='also request every https link of the landing page')
    parser.add_argument('--report', help='write the summary as Markdown to this file')
    args = parser.parse_args(argv)
    checker = Checker(args)
    ok = checker.run()
    info = checker.info
    lines = [f'Site {info.get("version")} ({info.get("mode")}) at {str(info.get("commit"))[:7]}, prefix {checker.prefix}',
             '', '| Check | Count |', '| --- | --- |']
    lines += [f'| {k} | {v:,} |' for k, v in checker.counts.items()]
    lines += ['', f'Modules: {", ".join(info.get("modules", {}))}']
    if checker.problems:
        lines += ['', f'{len(checker.problems)} problems:'] + [f'- {p}' for p in checker.problems]
    else:
        lines += ['', 'No problems.']
    report = '\n'.join(lines)
    print(report)
    if args.report:
        with open(args.report, 'a', encoding='utf-8') as f:
            f.write(report + '\n')
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
