#!/usr/bin/env python3
"""Tests of the documentation site's release decisions and template.

    python3 Scripts/Docs/test_docs_site.py
"""
import importlib.util
import json
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, file))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


resolve = load('resolve_release', 'resolve-release.py')
site = load('site_builder', 'site.py')


def release(tag, draft=False, prerelease=False):
    return {'tag_name': tag, 'draft': draft, 'prerelease': prerelease,
            'html_url': f'https://github.com/o/r/releases/tag/{tag}', 'published_at': '2026-12-18T14:28:30Z', 'assets': []}


RELEASES = [release('1.1.0-rc.1', prerelease=True), release('1.0.9'), release('1.0.10'), release('2.0.0', draft=True)]
SHAS = {'1.0.10': 'a' * 40, '1.0.9': 'b' * 40}


class ReleaseDecisions(unittest.TestCase):
    def decide(self, name, event, ref='refs/tags/x', releases=RELEASES):
        return resolve.decide(name, event, ref, 'main', releases, SHAS.__getitem__)

    def test_newest_stable_release_is_published(self):
        plan = self.decide('release', {'action': 'published', 'release': release('1.0.10')})
        self.assertEqual((plan['deploy'], plan['mode'], plan['sha']), (True, 'release', 'a' * 40))

    def test_other_releases_build_nothing(self):
        for other in (release('1.0.9'), release('1.1.0-rc.1', prerelease=True), release('1.1.0-rc.1'), release('2.0.0', draft=True)):
            with self.assertRaises(resolve.Rejected) as context:
                self.decide('release', {'action': 'published', 'release': other})
            self.assertFalse(context.exception.fatal)

    def test_manual_rebuild_only_from_main(self):
        self.assertEqual(self.decide('workflow_dispatch', {}, ref='refs/heads/main')['tag'], '1.0.10')
        with self.assertRaises(resolve.Rejected) as context:
            self.decide('workflow_dispatch', {}, ref='refs/heads/feature')
        self.assertTrue(context.exception.fatal)

    def test_pull_request_is_a_preview(self):
        plan = self.decide('pull_request', {'pull_request': {'number': 7, 'head': {'sha': 'd' * 40}}})
        self.assertEqual((plan['build'], plan['deploy'], plan['mode'], plan['sha']), (True, False, 'preview', 'd' * 40))

    def test_recheck_refuses_stale_builds(self):
        resolve.recheck('1.0.10', 'a' * 40, RELEASES, SHAS.__getitem__)
        with self.assertRaisesRegex(resolve.Rejected, 'no longer the newest'):
            resolve.recheck('1.0.10', 'a' * 40, RELEASES + [release('1.1.0')], SHAS.__getitem__)
        with self.assertRaisesRegex(resolve.Rejected, 'moved'):
            resolve.recheck('1.0.10', 'e' * 40, RELEASES, SHAS.__getitem__)


class Page(unittest.TestCase):
    def test_template(self):
        text = '<!-- if:a -->A{{x}}<!-- endif:a --><!-- if:b -->B<!-- endif:b -->'
        self.assertEqual(site.render_template(text, {'a'}, {'x': '1'}.get), 'A1')
        for wrong in ('{{y}}', '<!-- if:a -->'):
            with self.assertRaises(site.SiteError):
                site.render_template(wrong, {'a'}, {}.get)

    def test_numbers_keep_their_digits(self):
        text = '{"n": [170141183460469231731687303715884105727, 0.10], "s": "a"}'
        value = json.loads(text, parse_int=site.Literal, parse_float=site.Literal)
        self.assertEqual(site.dump(value), text)
        self.assertEqual(site.pretty(value, width=20), '{\n  "n": [\n    170141183460469231731687303715884105727,\n    0.10\n  ],\n  "s": "a"\n}')

    def test_table(self):
        table = site.html_table({'columns': ['a<b'], 'rows': [{'values': [None], 'sourceRows': []}]})
        self.assertIn('a&lt;b', table)
        self.assertIn('<td class="number">–</td><td class="from">none</td>', table)


if __name__ == '__main__':
    unittest.main(verbosity=2)
