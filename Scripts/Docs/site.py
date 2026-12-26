#!/usr/bin/env python3
"""Assembles the documentation site from DocC archives and one source checkout.

The site is one static directory, served below /<pathPrefix>/ (GitHub Pages of
a project repository):

    index.html, site.css, site.js   the landing page, from Docs/Site
    <Module>/                       one DocC archive per product, built with
                                    --hosting-base-path <pathPrefix>/<Module>
    pipeline.schema.json            the JSON Schema of the documented release
    recipes.json                    its tested recipes
    assets/                         banner and mark
    build-info.json                 version, tag, commit and every route

Version, products, articles, schema, recipes and every computed table come from
the source checkout that is documented. The page itself comes from the tooling
checkout. Docs/Site/site.json configures the content; Docs/DOCS-SITE.md
explains it. Scripts/Docs/site.sh runs this script after building the archives.
Adapted from Swift-Math-Engine.
"""
import argparse
import datetime
import html
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile


class SiteError(Exception):
    pass


def read(path):
    with open(path, encoding='utf-8') as f:
        return f.read()


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w', encoding='utf-8') as f:
        f.write(text)


def esc(text):
    return html.escape(text, quote=True)


def inline_text(fragments):
    """Plain text of a DocC inline content list (abstracts)."""
    out = []
    for item in fragments or []:
        kind = item.get('type')
        if kind == 'text':
            out.append(item.get('text', ''))
        elif kind == 'codeVoice':
            out.append(item.get('code', ''))
        elif 'inlineContent' in item:
            out.append(inline_text(item['inlineContent']))
        elif kind == 'reference':
            out.append(item.get('overridingTitle') or item.get('identifier', '').rsplit('/', 1)[-1])
    return ''.join(out)


# ---------------------------------------------------------------------------
# Template: <!-- if:NAME --> … <!-- endif:NAME -->, <!-- if-not:NAME --> …
# <!-- endif-not:NAME -->, and {{placeholder}}. Blocks of different names may
# nest; an unknown placeholder or an unbalanced block is an error.

BLOCK = re.compile(r'[ \t]*<!-- (if|if-not):([^ ]+) -->\n?(.*?)[ \t]*<!-- end\1:\2 -->\n?', re.S)
PLACEHOLDER = re.compile(r'\{\{([^{}]+)\}\}')


def render_template(text, flags, resolve):
    while True:
        new = BLOCK.sub(lambda m: m.group(3) if (m.group(2) in flags) == (m.group(1) == 'if') else '', text)
        if new == text:
            break
        text = new
    left = re.search(r'<!-- (end)?(if|if-not)[:-][^>]*-->', text)
    if left:
        raise SiteError(f'unbalanced template block: {left.group(0)}')

    def substitute(m):
        value = resolve(m.group(1).strip())
        if value is None:
            raise SiteError(f'unknown placeholder {{{{{m.group(1)}}}}}')
        return value
    return PLACEHOLDER.sub(substitute, text)


# ---------------------------------------------------------------------------

class Site:
    def __init__(self, args):
        self.args = args
        self.tooling = os.path.abspath(args.tooling)
        self.source = os.path.abspath(args.source)
        self.out = os.path.abspath(args.out)
        self.config = json.loads(read(os.path.join(self.tooling, args.config)))
        self.prefix = '/' + self.config['pathPrefix'].strip('/') + '/'
        self.repo_url = f'https://github.com/{self.config["repository"]}'
        self.version = read(os.path.join(self.source, 'VERSION')).strip()
        self.flags = {args.mode}
        self.values = {}
        self.routes = {}
        self.articles = []

    # -- DocC archives --------------------------------------------------------
    def docc(self):
        listed = os.path.join(self.args.archives, 'modules.txt')
        built = [line.strip() for line in read(listed).splitlines() if line.strip()]
        if not built:
            raise SiteError('no DocC archive was built')
        known = [m['name'] for m in self.config['modules']]
        unknown = [m for m in built if m not in known]
        if unknown:
            raise SiteError(f'archives without an entry in site.json: {", ".join(unknown)}')
        self.modules = [m for m in self.config['modules'] if m['name'] in built]
        theme = json.loads(read(os.path.join(self.tooling, self.config['docc']['theme'])))
        header = read(os.path.join(self.tooling, self.config['docc']['header']))
        for module in self.modules:
            name = module['name']
            archive = os.path.join(self.args.archives, f'{name}.doccarchive')
            target = os.path.join(self.out, name)
            shutil.copytree(archive, target)
            base = read(os.path.join(target, 'index.html'))
            expected = f'var baseUrl = "{self.prefix}{name}/"'
            if expected not in base:
                raise SiteError(f'{name}: archive is not built for {self.prefix}{name}/ (docs.sh needs DOCS_HOSTING_BASE)')
            # The site's colours and quick navigation, over the catalog's own theme.
            theme_path = os.path.join(target, 'theme-settings.json')
            own = json.loads(read(theme_path)) if os.path.exists(theme_path) else {}
            write(theme_path, json.dumps(deep_merge(own, theme), indent=2) + '\n')
            # A bar above DocC's navigation that leads back to the landing page.
            bar = render_template(header, self.flags, self.value)
            template = f'<template id="custom-header">{bar}</template>'
            for folder, _, files in os.walk(target):
                for file in files:
                    if file.endswith('.html'):
                        path = os.path.join(folder, file)
                        page = read(path)
                        if 'id="custom-header"' not in page:
                            page = re.sub(r'(<body[^>]*>)', lambda m: m.group(1) + template, page, count=1)
                            # DocC's own icon gives way to the project's mark.
                            page = re.sub(r'<link rel="icon" href="[^"]*/favicon\.ico">',
                                          f'<link rel="icon" href="{self.prefix}assets/mark.svg" type="image/svg+xml">', page)
                        write(path, page)
            lower = name.lower()
            data = os.path.join(target, 'data', 'documentation', f'{lower}.json')
            if not os.path.exists(data):
                raise SiteError(f'{name}: no documentation/{lower} in the archive')
            page = json.loads(read(data))
            route = f'{name}/documentation/{lower}/'
            if not os.path.exists(os.path.join(self.out, route, 'index.html')):
                raise SiteError(f'{name}: {route} has no static index.html')
            module['route'] = route
            module['abstract'] = inline_text(page.get('abstract'))
            module['title'] = page.get('metadata', {}).get('title', name)
            self.routes[name] = route
            self.flags.add(f'module:{name}')

        for entry in self.config.get('articles', []):
            name, file = entry['module'], entry['file']
            if name not in self.routes:
                continue
            lower = file.lower()
            data = os.path.join(self.out, name, 'data', 'documentation', name.lower(), f'{lower}.json')
            if not os.path.exists(data):
                continue
            page = json.loads(read(data))
            route = f'{name}/documentation/{name.lower()}/{lower}/'
            if not os.path.exists(os.path.join(self.out, route, 'index.html')):
                raise SiteError(f'{name}/{file}: {route} has no static index.html')
            self.articles.append({
                'module': name, 'file': file, 'route': route,
                'title': page.get('metadata', {}).get('title', file),
                'abstract': inline_text(page.get('abstract')),
            })
            self.routes[f'{name}/{file}'] = route
            self.flags.add(f'article:{name}/{file}')
        if self.articles:
            self.flags.add('articles')

    # -- Files from the tooling and the source --------------------------------
    def copy_files(self):
        for root, files in ((self.tooling, self.config['tooling']), (self.source, self.config['source'])):
            for source, name in files.items():
                target = os.path.join(self.out, name)
                os.makedirs(os.path.dirname(target), exist_ok=True)
                shutil.copy2(os.path.join(root, source), target)

    # -- Output of the documented revision ------------------------------------
    def quickstart(self):
        self.values['quickstart_code'] = esc(read(os.path.join(
            self.tooling, self.config['quickStart'], 'Sources/QuickStart/main.swift')).rstrip())
        self.values['quickstart_output'] = esc(self.run('QuickStart'))
        recipes = json.loads(read(os.path.join(self.source, 'Examples/recipes.json')))
        self.values['recipe_types'] = str(len({r['type'] for r in recipes}))

    def run(self, tool, *arguments):
        result = subprocess.run([os.path.join(self.args.examples, tool), *arguments], capture_output=True, text=True)
        if result.returncode != 0:
            raise SiteError(f'{tool} failed: {result.stderr.strip()}')
        return result.stdout.strip()

    def examples(self):
        text = read(os.path.join(self.tooling, self.config['examples']))
        for example in json.loads(text, parse_int=Literal, parse_float=Literal):
            with tempfile.TemporaryDirectory() as folder:
                files = [os.path.join(folder, f'{part}.json') for part in ('pipeline', 'rows')]
                for file, part in zip(files, ('pipeline', 'rows')):
                    write(file, dump(example[part]))
                table = json.loads(self.run('evaluate', *files), parse_int=Literal, parse_float=Literal)
            name = example['id']
            step, = example['pipeline']['steps']
            definition, = step.values()
            self.values[f'definition:{name}'] = (
                f'<div class="code"><pre><code>{esc(pretty(definition))}</code></pre></div>')
            self.values[f'table:{name}'] = html_table(table)
            if name == 'forecast':
                self.values[f'chart:{name}'] = forecast_chart(example['rows'], table)

    # -- Values for the template ---------------------------------------------
    def value(self, key):
        if key in self.values:
            return self.values[key]
        kind, _, name = key.partition(':')
        if kind in ('doc', 'article'):
            if name not in self.routes:
                raise SiteError(f'{{{{{key}}}}}: {name} is not part of this build; wrap it in <!-- if:{"module" if kind == "doc" else "article"}:{name} -->')
            return self.routes[name]
        return None

    def base_values(self):
        a = self.args
        sha = a.sha
        release_url = a.release_url or f'{self.repo_url}/tree/{sha}'
        self.values.update({
            'title': esc(self.config['title']),
            'repository': esc(self.config['repository']),
            'repo_url': self.repo_url,
            # A preview shows the revision it documents next to the version it carries.
            'version': esc(self.version if a.mode == 'release' else f'{self.version}+{sha[:7]}'),
            'package_version': esc(self.version),
            'tag': esc(a.tag or ''),
            'sha': sha,
            'sha_short': sha[:7],
            'source_tree': f'{self.repo_url}/tree/{sha}',
            'source_blob': f'{self.repo_url}/blob/{sha}',
            'release_url': esc(release_url),
            'release_date': esc(format_date(a.release_date)) if a.release_date else '',
            'build_date': format_date(a.build_time),
            'site_root': self.prefix,
            'preview_note': ' (preview of an unreleased revision)' if a.mode == 'preview' else '',
            'package_line': esc(f'.package(url: "{self.repo_url}.git", from: "{self.version}")'),
        })

    def finish_values(self):
        cards = []
        for module in self.modules:
            cards.append(
                f'      <li><a href="{module["route"]}"><strong>{esc(module["name"])}</strong>'
                f'<span class="abstract">{esc(module["abstract"])}</span>'
                f'<span class="meta">{esc(module["platforms"])} · <code>{esc(module["entry"])}</code></span></a></li>')
        self.values['module_cards'] = '\n'.join(cards)
        self.values['article_cards'] = '\n'.join(
            f'      <li><a href="{a["route"]}"><strong>{esc(a["title"])}</strong><span>{esc(a["abstract"])}</span>'
            f'</a></li>' for a in self.articles)

    def build(self):
        if os.path.exists(self.out):
            shutil.rmtree(self.out)
        os.makedirs(self.out)
        self.base_values()
        self.docc()
        self.copy_files()
        self.quickstart()
        self.examples()
        self.finish_values()
        page = render_template(read(os.path.join(self.tooling, self.config['template'])), self.flags, self.value)
        write(os.path.join(self.out, 'index.html'), page)
        write(os.path.join(self.out, '404.html'), not_found_page(self))
        self.build_info()

    def build_info(self):
        a = self.args
        info = {
            'project': self.config['title'],
            'repository': self.config['repository'],
            'mode': a.mode,
            'version': self.version,
            'tag': a.tag or None,
            'commit': a.sha,
            'releaseURL': a.release_url or None,
            'releaseDate': a.release_date or None,
            'toolingCommit': a.tooling_sha,
            'built': a.build_time,
            'pathPrefix': self.prefix,
            'modules': {m['name']: m['route'] for m in self.modules},
            'articles': {f'{x["module"]}/{x["file"]}': x['route'] for x in self.articles},
        }
        write(os.path.join(self.out, 'build-info.json'), json.dumps(info, indent=2) + '\n')


# ---------------------------------------------------------------------------
# Definitions and tables. Numbers keep their spelling: json would round them.

class Literal(str):
    """A number as it was written."""


def dump(value):
    if isinstance(value, Literal):
        return str(value)
    if isinstance(value, dict):
        return '{' + ', '.join(f'{json.dumps(k)}: {dump(v)}' for k, v in value.items()) + '}'
    if isinstance(value, list):
        return '[' + ', '.join(map(dump, value)) + ']'
    return json.dumps(value, ensure_ascii=False)


def pretty(value, indent=0, used=0, width=62):
    """JSON with one line per member, except where it fits into one line."""
    line = dump(value)
    if (indent and len(line) + indent + used < width) or not isinstance(value, (dict, list)):
        return line
    inner = ' ' * (indent + 2)
    if isinstance(value, dict) and indent > 2:
        # A step of a list: as many members as fit into each line.
        lines = ['']
        for part in (f'{json.dumps(k)}: {dump(v)}, ' for k, v in value.items()):
            if lines[-1] and len(lines[-1] + part) + indent > width:
                lines.append('')
            lines[-1] += part
        return '{' + ('\n' + ' ' * (indent + 1)).join(line.rstrip() for line in lines).rstrip(',') + '}'
    if isinstance(value, dict):
        items = [f'{json.dumps(k)}: {pretty(v, indent + 2, len(k) + 4, width)}' for k, v in value.items()]
    else:
        items = [pretty(v, indent + 2, 0, width) for v in value]
    opening, closing = '{}' if isinstance(value, dict) else '[]'
    return opening + '\n' + inner + f',\n{inner}'.join(items) + '\n' + ' ' * indent + closing


def html_table(table):
    numeric = [all(isinstance(r['values'][i], Literal) or r['values'][i] is None for r in table['rows'])
               for i in range(len(table['columns']))]
    kind = [' class="number"' if n else '' for n in numeric]
    head = ''.join(f'<th scope="col"{k}>{esc(c)}</th>' for c, k in zip(table['columns'], kind))
    body = ''.join('<tr>' + ''.join(f'<td{k}>{"–" if v is None else esc(v)}</td>' for v, k in zip(row['values'], kind))
                   + f'<td class="from">{", ".join(row["sourceRows"]) or "none"}</td></tr>' for row in table['rows'])
    return (f'<div class="table"><table><thead><tr>{head}<th scope="col" class="from">source rows</th></tr></thead>'
            f'<tbody>{body}</tbody></table></div>')


def forecast_chart(rows, table):
    """The observed values, then the line and its band. One scale, grid lines at round numbers."""
    seen = [(float(r['year']), float(r['pupils'])) for r in rows]
    place = {name: i for i, name in enumerate(table['columns'])}
    ahead = [tuple(float(r['values'][place[c]]) for c in ('x', 'estimate', 'lower', 'upper')) for r in table['rows']]
    first, last = seen[0][0], ahead[-1][0]
    step = 20
    low = min(v for _, v in seen) // step * step
    high = -(-max(u for *_, u in ahead) // step) * step
    x = lambda v: 46 + (v - first) / (last - first) * 500
    y = lambda v: 212 - (v - low) / (high - low) * 190
    grid = ''.join(f'<path class="grid" d="M46 {y(v):.1f}H562"/><text x="36" y="{y(v) + 4.5:.1f}" text-anchor="end">{v:.0f}</text>'
                   for v in range(int(low), int(high) + 1, step))
    years = ''.join(f'<text x="{x(v):.1f}" y="234" text-anchor="middle">{v:.0f}</text>' for v in range(int(first), int(last) + 1))
    band = 'M' + 'L'.join(f'{x(a):.1f} {y(u):.1f}' for a, _, _, u in ahead) + 'L' + 'L'.join(
        f'{x(a):.1f} {y(l):.1f}' for a, _, l, _ in reversed(ahead)) + 'Z'
    line = 'M' + 'L'.join(f'{x(a):.1f} {y(e):.1f}' for a, e, _, _ in ahead)
    dots = ''.join(f'<circle class="dot" cx="{x(a):.1f}" cy="{y(v):.1f}" r="5"><title>{a:.0f}: {v:g} pupils</title></circle>' for a, v in seen)
    dots += ''.join(f'<circle class="dot estimate" cx="{x(a):.1f}" cy="{y(e):.1f}" r="5"><title>{a:.0f}: {e:g}, from {l:g} to {u:g}</title></circle>'
                    for a, e, l, u in ahead)
    label = f'Pupils from {first:.0f} to {seen[-1][0]:.0f} and the forecast to {last:.0f} with its 80 % interval'
    return (f'<figure class="chart"><svg viewBox="0 0 580 244" role="img" aria-label="{label}">{grid}{years}'
            f'<path class="band" d="{band}"/><path class="line" d="{line}"/>{dots}</svg>'
            f'<figcaption>{label}. The package computes the numbers, this page draws them.</figcaption></figure>')


def deep_merge(base, over):
    merged = dict(base)
    for key, value in over.items():
        merged[key] = deep_merge(merged[key], value) if isinstance(value, dict) and isinstance(merged.get(key), dict) else value
    return merged


def format_date(stamp):
    day = datetime.datetime.fromisoformat(stamp.replace('Z', '+00:00'))
    return f'{day.day} {day.strftime("%B %Y")}'


def not_found_page(site):
    return f'''<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Page not found · {site.values["title"]}</title>
<link rel="stylesheet" href="{site.prefix}site.css"><link rel="icon" href="{site.prefix}assets/mark.svg" type="image/svg+xml"></head>
<body><main id="main" class="band"><div class="wrap">
<h1>Page not found</h1>
<p class="lead">This address is not part of the documentation for {site.values["title"]} {site.values["version"]}. A page may have moved between releases.</p>
<p class="actions"><a class="button primary" href="{site.prefix}">Home</a> <a class="button" href="{site.prefix}#reference">API reference</a></p>
</div></main></body></html>
'''


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('--tooling', required=True, help='checkout with Docs/Site and this script')
    parser.add_argument('--tooling-sha', required=True)
    parser.add_argument('--source', required=True, help='checkout that was documented')
    parser.add_argument('--sha', required=True, help='commit of the source checkout')
    parser.add_argument('--archives', required=True, help='output directory of Scripts/Docs/docs.sh')
    parser.add_argument('--examples', required=True, help='directory with QuickStart and evaluate, built against the source')
    parser.add_argument('--out', required=True)
    parser.add_argument('--mode', choices=['release', 'preview'], required=True)
    parser.add_argument('--tag', default='')
    parser.add_argument('--release-url', default='')
    parser.add_argument('--release-date', default='')
    parser.add_argument('--build-time', default=datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'))
    parser.add_argument('--config', default='Docs/Site/site.json')
    args = parser.parse_args(argv)
    if args.mode == 'release' and not (args.tag and args.release_url and args.release_date):
        parser.error('--mode release needs --tag, --release-url and --release-date')
    try:
        site = Site(args)
        if args.mode == 'release' and site.version != args.tag.lstrip('v'):
            raise SiteError(f'the source says version {site.version}, but the release is {args.tag}')
        site.build()
    except SiteError as error:
        print(f'error: {error}', file=sys.stderr)
        return 1
    print(f'site for {site.version} ({args.mode}, {args.sha[:7]}) in {args.out}: '
          f'{len(site.modules)} modules, {len(site.articles)} articles')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
