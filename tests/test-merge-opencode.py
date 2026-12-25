#!/usr/bin/env python3
# test-merge-opencode.py — offline direct tests for merge-opencode.py, the
# Windows installer's fallback config merge helper. Most tests drive the
# helper as the installer does — `python -I merge-opencode.py BASELINE
# SNAPSHOT STAGE` against temporary files, no network, no real config
# directory: usage and path refusals, encoding, no-ops and merge equality,
# shape validation, parse refusals, the 512-container cap, merge semantics,
# the emission format, byte-exact no-ops, in-place stage writes and the
# real baseline. A final parity suite compares merge results when Ruby is
# on PATH. JSON formatting and diagnostic wording can differ by runtime.
import copy
import json
import os
import runpy
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

REPO = Path(__file__).resolve().parents[1]
HELPER = REPO / 'merge-opencode.py'
REAL_BASELINE = REPO / 'baseline.json'
RUBY = shutil.which('ruby')

# A small synthetic baseline mirroring baseline.json's shipped shape: the
# three top-level defaults and a providers container with one fully-shaped
# managed provider (two shipped model IDs) and a second minimal provider.
BASELINE_DOC = {
    "$schema": "https://opencode.ai/config.json",
    "default_agent": "hybrid",
    "model": "openai/gpt-6.2-sol",
    "providers": {
        "basalt": {
            "name": "Basalt",
            "package": "@opencode/ai/providers/openai-compatible",
            "settings": {
                "baseURL": "{env:OPENAI_API_URL}",
                "apiKey": "{env:OPENAI_API_KEY}",
                "options": {"retries": 2, "timeout": 30},
            },
            "models": {
                "qwen4-35b-a3b-nvfp4-64k": {
                    "name": "Qwen4 35B (Basalt) · 64k",
                    "limit": {"output": 32768, "context": 65536,
                              "input": 65536},
                },
                "atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4-256k": {
                    "name": "atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4 · 256k",
                    "limit": {"output": 32768, "context": 262144,
                              "input": 262144},
                },
            },
        },
        "native": {
            "name": "Native",
            "models": {},
        },
    },
}


def _pretty(obj):
    # The helper's emission format: two-space indent, one member per line,
    # empty containers inline, ': ' after keys, raw non-ASCII, trailing
    # newline — json.dumps(indent=2, ensure_ascii=False) for fixture content.
    return json.dumps(obj, indent=2, ensure_ascii=False) + '\n'


def _nested(depth):
    # A document of exactly `depth` nested containers: 512 is the cap, 513
    # one past it.
    return '{"a":' * depth + '1' + '}' * depth


def _depth(value):
    depth = 0
    while isinstance(value, dict):
        depth += 1
        value = value['a']
    return depth


def _with_context(value):
    doc = copy.deepcopy(BASELINE_DOC)
    doc['providers']['basalt']['models']['qwen4-35b-a3b-nvfp4-64k'][
        'limit']['context'] = value
    return doc


class MergeHelperTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.baseline = self.root / 'baseline.json'
        self.snapshot = self.root / 'snapshot.json'
        self.stage = self.root / 'stage.json'
        self.baseline.write_bytes(_pretty(BASELINE_DOC).encode('utf-8'))
        self.stage.write_bytes(b'untouched')

    def snap_text(self, text):
        self.snapshot.write_bytes(text.encode('utf-8'))

    def snap_doc(self, doc):
        self.snap_text(_pretty(doc))

    def run_helper(self, baseline=None, snapshot=None, stage=None):
        return subprocess.run(
            [sys.executable, '-I', str(HELPER),
             str(self.baseline if baseline is None else baseline),
             str(self.snapshot if snapshot is None else snapshot),
             str(self.stage if stage is None else stage)],
            capture_output=True)

    def stage_tree(self):
        return json.loads(self.stage.read_bytes().decode('utf-8'))

    def assert_refused(self, result, message):
        self.assertEqual(result.returncode, 1)
        self.assertEqual(
            result.stderr.decode('utf-8').strip(), 'merge-opencode: ' + message)
        self.assertEqual(self.stage.read_bytes(), b'untouched')

    # -- usage and paths ----------------------------------------------------

    def test_usage_error(self):
        expected = (b'merge-opencode: usage: python merge-opencode.py '
                    b'BASELINE SNAPSHOT STAGE')
        argsets = [[], [str(self.baseline)],
                   [str(self.baseline), str(self.snapshot), str(self.stage),
                    'extra']]
        for args in argsets:
            with self.subTest(args=args):
                result = subprocess.run(
                    [sys.executable, '-I', str(HELPER)] + args,
                    capture_output=True)
                self.assertEqual(result.returncode, 1)
                self.assertEqual(result.stderr.strip(), expected)

    def test_path_refusals(self):
        def reset():
            # Unlink before recreating: a stage left over as a hardlink to
            # a source would otherwise be written through by write_bytes.
            self.snapshot.unlink(missing_ok=True)
            self.stage.unlink(missing_ok=True)
            self.snap_text('{"unmanaged": true}')
            self.stage.write_bytes(b'untouched')

        missing = self.root / 'missing.json'
        adir = self.root / 'adir'
        adir.mkdir()
        target = self.root / 'target.json'
        target.write_bytes(b'{"unmanaged": true}')
        for override, message in [
                (dict(baseline=missing),
                  'baseline is not a regular file'),
                (dict(snapshot=missing),
                  'snapshot is not a regular file'),
                (dict(stage=missing),
                  'stage is not a regular file'),
                (dict(baseline=adir),
                  'baseline is not a regular file')]:
            with self.subTest(message=message):
                reset()
                self.assert_refused(self.run_helper(**override), message)

        # A symlinked snapshot is refused; a symlinked stage is refused and
        # the link survives unwritten (the stage is never replaced).
        with self.subTest('symlinked snapshot'):
            reset()
            self.snapshot.unlink()
            try:
                os.symlink(target, self.snapshot)
            except OSError:
                self.skipTest('symlinks unavailable')
            self.assert_refused(
                self.run_helper(),
                'snapshot is not a regular file')
        with self.subTest('symlinked stage'):
            reset()
            self.stage.unlink()
            try:
                os.symlink(self.baseline, self.stage)
            except OSError:
                self.skipTest('symlinks unavailable')
            result = self.run_helper()
            self.assertEqual(result.returncode, 1)
            self.assertTrue(result.stderr.startswith(b'merge-opencode: '))
            self.assertTrue(self.stage.is_symlink())
            self.assertEqual(
                self.baseline.read_bytes(),
                _pretty(BASELINE_DOC).encode('utf-8'))

        # A hardlinked stage aliases a source: refused by device/inode
        # identity before any write, so neither file is touched.
        for source in (self.snapshot, self.baseline):
            with self.subTest('hardlinked to %s' % source.name):
                reset()
                content = source.read_bytes()
                self.stage.unlink()
                try:
                    os.link(source, self.stage)
                except OSError:
                    self.skipTest('hardlinks unavailable')
                result = self.run_helper()
                self.assertEqual(result.returncode, 1)
                self.assertTrue(result.stderr.startswith(
                    b'merge-opencode: stage resolves'))
                self.assertEqual(source.read_bytes(), content)

    def test_stage_refuses_unverifiable_open_file(self):
        helper = runpy.run_path(str(HELPER))
        stage = self.stage.stat()
        for inode in (0, stage.st_ino + 1):
            with self.subTest(inode=inode), patch.object(
                    os, 'fstat', return_value=SimpleNamespace(
                        st_mode=stage.st_mode, st_dev=stage.st_dev, st_ino=inode)):
                with self.assertRaises(helper['MergeError']):
                    helper['_stage'](self.stage, b'new bytes', ())
            self.assertEqual(self.stage.read_bytes(), b'untouched')

    # -- encoding -----------------------------------------------------------

    def test_invalid_utf8(self):
        for path, label in ((self.snapshot, 'snapshot'),
                            (self.baseline, 'baseline')):
            with self.subTest(label):
                self.snap_text('{"unmanaged": true}')
                self.baseline.write_bytes(
                    _pretty(BASELINE_DOC).encode('utf-8'))
                path.write_bytes(b'{"fixture-private": "\xff"}')
                self.assert_refused(
                    self.run_helper(),
                    '%s document is not valid UTF-8' % label)

    def test_bom_noop_preserves_bytes(self):
        text = _pretty(BASELINE_DOC)
        self.snapshot.write_bytes(('\ufeff' + text).encode('utf-8'))
        result = self.run_helper()
        self.assertEqual(result.returncode, 0)
        self.assertEqual(self.stage.read_bytes(),
                         ('\ufeff' + text).encode('utf-8'))

    def test_bom_with_change_drops_bom(self):
        self.snapshot.write_bytes('\ufeff{"unmanaged": true}'.encode('utf-8'))
        result = self.run_helper()
        self.assertEqual(result.returncode, 0)
        staged = self.stage.read_bytes()
        self.assertTrue(staged.startswith(b'{'))
        self.assertEqual(self.stage_tree()['unmanaged'], True)

    # -- no-ops and merge equality -------------------------------------------

    def test_noop_reuses_snapshot_bytes(self):
        # Semantically equal but differently formatted: every comparison
        # reports equal, so the snapshot's bytes are reused as-is.
        for content in (_pretty(BASELINE_DOC),
                        json.dumps(BASELINE_DOC, ensure_ascii=False)):
            with self.subTest(content[:16]):
                self.snap_text(content)
                result = self.run_helper()
                self.assertEqual(result.returncode, 0)
                self.assertEqual(self.stage.read_bytes(),
                                 content.encode('utf-8'))

    def test_number_token_equality_skip(self):
        # Same tokens as the baseline at every position, compact format.
        compact = json.dumps(_with_context(65536), ensure_ascii=False)
        self.snap_text(compact)
        result = self.run_helper()
        self.assertEqual(result.returncode, 0)
        self.assertEqual(self.stage.read_bytes(), compact.encode('utf-8'))

    def test_type_and_token_equality(self):
        # (baseline model, snapshot model, changed?) — integer tokens
        # compare numerically (-0 == 0 as in Ruby), decimal tokens by exact
        # token, and types never cross: True is not 1, '1' is not 1.
        cases = [
            ('{"model": 0}', '{"model": -0}', False),
            ('{"model": 0.0}', '{"model": -0.0}', True),
            ('{"model": 1.50}', '{"model": 1.5}', True),
            ('{"model": true}', '{"model": 1}', True),
            ('{"model": 1}', '{"model": "1"}', True),
            ('{"model": null}', '{"model": null}', False),
        ]
        for base_text, snap_text, changed in cases:
            with self.subTest(baseline=base_text, snapshot=snap_text):
                self.baseline.write_bytes(base_text.encode('utf-8'))
                self.snap_text(snap_text)
                result = self.run_helper()
                self.assertEqual(result.returncode, 0)
                staged = self.stage.read_bytes()
                if not changed:
                    self.assertEqual(staged, snap_text.encode('utf-8'))
                else:
                    self.assertNotEqual(staged, snap_text.encode('utf-8'))
                    self.assertEqual(json.loads(staged)['model'],
                                     json.loads(base_text)['model'])

    def test_large_integer_equality_and_replacement(self):
        number = '9' * 10000
        baseline = ('{"model":' + number + '}').encode()
        self.baseline.write_bytes(baseline)
        for candidate in (number, number[:-1] + '8'):
            self.snap_text('{"model":' + candidate + '}')
            result = self.run_helper()
            self.assertEqual(result.returncode, 0, result.stderr)
            if candidate == number:
                self.assertEqual(self.stage.read_bytes(), baseline)
            else:
                self.assertEqual(self.stage.read_bytes(),
                                 ('{\n  "model": ' + number + '\n}\n').encode())

    def test_deep_managed_value_no_op(self):
        original = '{"model":' + _nested(511) + '}'
        self.baseline.write_bytes(original.encode())
        self.snap_text(' ' + original)
        result = self.run_helper()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.stage.read_bytes(), (' ' + original).encode())

    # -- shape validation ----------------------------------------------------

    def test_shape_refusals(self):
        cases = [
            (None, '{"providers":{"basalt":{"models":null}}}',
             'a snapshot managed provider (models) is not an object'),
            (None, '{"providers":{"basalt":{"settings":[]}}}',
             'a snapshot managed provider (settings) is not an object'),
            (None, '{"providers": null}',
             'the snapshot providers container is not an object'),
            ({'providers': []}, '{"unmanaged": true}',
             'the baseline providers container is not an object'),
            ({'providers': {'basalt': None}}, '{"unmanaged": true}',
             'a baseline managed provider is not an object'),
            ({'providers': {'basalt': {'settings': []}}},
             '{"unmanaged": true}',
             'a baseline managed provider (settings) is not an object'),
        ]
        for base_doc, snap_text, message in cases:
            with self.subTest(message):
                self.baseline.write_bytes(
                    _pretty(BASELINE_DOC if base_doc is None else base_doc
                            ).encode('utf-8'))
                self.snap_text(snap_text)
                self.assert_refused(self.run_helper(), message)

    # -- parse refusals ------------------------------------------------------

    def test_parse_refusals(self):
        cases = [
            (r'{"fixture-private":1,"fixture-private":2}',
             'duplicate object key'),
            # A decoded duplicate: the escape and the literal spell the
            # same key, so the guard must see it after decoding.
            (r'{"fixture-private":1,"\u0066ixture-private":2}',
             'duplicate object key'),
            (r'{"fixture-private": /* ignored */ 1}',
             'malformed JSON document'),
            (r'{"fixture-private":1,}', 'malformed JSON document'),
            ('{"fixture-private":"\\uDC00"}',
             'unpaired surrogate in an object'),
            ('{"fixture-private":"\\uD800\\u0041"}',
             'unpaired surrogate in an object'),
            ('{"fixture-private":1,"\\uD800k":2}',
             'unpaired surrogate in an object'),
            ('["\\uD800"]', 'unpaired surrogate in an array'),
            ('{"fixture-private":NaN}', 'malformed JSON document'),
            ('{"fixture-private":Infinity}', 'malformed JSON document'),
            ('{"fixture-private":-Infinity}', 'malformed JSON document'),
            ('{"fixture-private":١}', 'malformed JSON document'),
            ('{"fixture-private":"a\x01b"}', 'malformed JSON document'),
            ('[1, 2]', 'snapshot document is not a JSON object'),
            ('', 'malformed JSON document'),
            ('[1}', 'malformed JSON document'),
            ('{"a":01}', 'malformed JSON document'),
            ('\ufeff\ufeff{"a":1}', 'malformed JSON document'),
            ('\ufeff', 'malformed JSON document'),
        ]
        for content, message in cases:
            with self.subTest(content):
                self.snap_text(content)
                self.stage.write_bytes(b'untouched')
                self.assert_refused(self.run_helper(), message)

    def test_baseline_top_level_not_object(self):
        self.snap_text('{"unmanaged": true}')
        self.baseline.write_bytes('[1, 2]'.encode('utf-8'))
        self.assert_refused(
            self.run_helper(), 'baseline document is not a JSON object')

    def test_duplicate_key_is_case_sensitive(self):
        self.snap_text(r'{"fixture-private":1,"FIXTURE-PRIVATE":2}')
        result = self.run_helper()
        self.assertEqual(result.returncode, 0)
        staged = self.stage_tree()
        self.assertEqual(staged['fixture-private'], 1)
        self.assertEqual(staged['FIXTURE-PRIVATE'], 2)

    def test_duplicate_diagnostic_is_sterile(self):
        # "fixture-private" and "\u0066ixture-private" both decode to the
        # same key: refused, and the diagnostic never echoes the private key.
        self.snap_text(r'{"fixture-private":1,"\u0066ixture-private":2}')
        result = self.run_helper()
        self.assertEqual(result.returncode, 1)
        self.assertNotIn(b'fixture-private', result.stderr)

    def test_surrogate_pair_accepted(self):
        # D83D DE00 is a real high+low pair (U+1F600): the parser combines
        # it and the audit passes it.
        self.snap_text(r'{"glyph":"\uD83D\uDE00"}')
        result = self.run_helper()
        self.assertEqual(result.returncode, 0)
        self.assertEqual(self.stage_tree()['glyph'], '\U0001F600')

    # -- depth ---------------------------------------------------------------

    def test_depth_512_accepted(self):
        self.snap_text(_nested(512))
        result = self.run_helper()
        self.assertEqual(result.returncode, 0)
        self.assertEqual(_depth(self.stage_tree()), 512)

    def test_depth_513_rejected(self):
        self.snap_text(_nested(513))
        self.assert_refused(
            self.run_helper(),
            'document nests deeper than 512 containers')

    def test_depth_513_in_baseline_rejected(self):
        self.snap_text('{"unmanaged": true}')
        self.baseline.write_bytes(_nested(513).encode('utf-8'))
        self.assert_refused(
            self.run_helper(),
            'document nests deeper than 512 containers')

    # -- merge semantics ------------------------------------------------------

    def test_top_keys_inserted_unmanaged_preserved(self):
        self.snap_text('{"unmanaged": 1}')
        result = self.run_helper()
        self.assertEqual(result.returncode, 0)
        staged = self.stage_tree()
        self.assertEqual(
            list(staged.keys()),
            ['unmanaged', '$schema', 'default_agent', 'model', 'providers'])
        self.assertEqual(staged['unmanaged'], 1)
        self.assertEqual(staged['$schema'], BASELINE_DOC['$schema'])
        self.assertEqual(staged['default_agent'], 'hybrid')
        self.assertEqual(staged['model'], 'openai/gpt-6.2-sol')
        self.assertEqual(staged['providers']['basalt']['name'], 'Basalt')
        self.assertIn('native', staged['providers'])

    def test_top_keys_overwritten_when_differing(self):
        self.snap_doc({
            '$schema': 'old', 'default_agent': 'custom',
            'model': 'custom/model', 'unmanaged': True,
        })
        result = self.run_helper()
        staged = self.stage_tree()
        self.assertEqual(staged['$schema'], BASELINE_DOC['$schema'])
        self.assertEqual(staged['default_agent'], 'hybrid')
        self.assertEqual(staged['model'], 'openai/gpt-6.2-sol')
        self.assertEqual(staged['unmanaged'], True)

    def test_model_replaced_wholesale_private_kept(self):
        self.snap_doc({'providers': {'basalt': {'models': {
            'qwen4-35b-a3b-nvfp4-64k': {'name': 'stale'},
            'private-model': {'name': 'mine'},
        }}}})
        result = self.run_helper()
        staged = self.stage_tree()
        basalt = staged['providers']['basalt']
        self.assertEqual(
            list(basalt.keys()), ['models', 'name', 'package', 'settings'])
        self.assertEqual(basalt['name'], 'Basalt')
        self.assertEqual(basalt['settings'], BASELINE_DOC['providers']
                         ['basalt']['settings'])
        models = basalt['models']
        self.assertEqual(
            list(models.keys()),
            ['qwen4-35b-a3b-nvfp4-64k', 'private-model',
             'atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4-256k'])
        self.assertEqual(
            models['qwen4-35b-a3b-nvfp4-64k'],
            BASELINE_DOC['providers']['basalt']['models'][
                'qwen4-35b-a3b-nvfp4-64k'])
        self.assertEqual(models['private-model'], {'name': 'mine'})

    def test_settings_fill_preserves_and_recurses(self):
        self.snap_doc({'providers': {'basalt': {
            'settings': {'baseURL': 'custom', 'options': {'retries': 5}}}}})
        result = self.run_helper()
        settings = self.stage_tree()['providers']['basalt']['settings']
        self.assertEqual(
            list(settings.keys()), ['baseURL', 'options', 'apiKey'])
        self.assertEqual(settings['baseURL'], 'custom')
        self.assertEqual(settings['options'], {'retries': 5, 'timeout': 30})
        self.assertEqual(settings['apiKey'], '{env:OPENAI_API_KEY}')

    def test_provider_inserted_wholesale(self):
        self.snap_doc({'providers': {'other': {'name': 'Other'}}})
        result = self.run_helper()
        providers = self.stage_tree()['providers']
        self.assertEqual(
            list(providers.keys()), ['other', 'basalt', 'native'])
        self.assertEqual(providers['other'], {'name': 'Other'})
        self.assertEqual(providers['basalt'],
                         BASELINE_DOC['providers']['basalt'])

    def test_managed_provider_metadata_filled(self):
        self.snap_doc({'providers': {'basalt': {'models': {}}}})
        result = self.run_helper()
        basalt = self.stage_tree()['providers']['basalt']
        self.assertEqual(
            list(basalt.keys()), ['models', 'name', 'package', 'settings'])
        self.assertEqual(
            list(basalt['models'].keys()),
            ['qwen4-35b-a3b-nvfp4-64k',
             'atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4-256k'])

    # -- emission format and bytes --------------------------------------------

    def test_pretty_emission_format(self):
        self.snap_text('{"unmanaged": true}')
        result = self.run_helper()
        self.assertEqual(result.returncode, 0)
        expected = {'unmanaged': True}
        expected.update(BASELINE_DOC)
        text = self.stage.read_bytes().decode('utf-8')
        self.assertEqual(text, _pretty(expected))
        lines = text.splitlines()
        self.assertEqual(lines[0], '{')
        self.assertEqual(lines[1], '  "unmanaged": true,')
        self.assertIn('  "model": "openai/gpt-6.2-sol",', lines)
        self.assertNotIn('\t', text)
        self.assertIn('·', text)  # raw non-ASCII, never \u-escaped
        self.assertTrue(text.endswith('}\n'))

    def test_empty_containers_inline(self):
        self.snap_text('{"empty_obj": {}, "empty_arr": [], "keep": 1}')
        result = self.run_helper()
        text = self.stage.read_bytes().decode('utf-8')
        self.assertIn('"empty_obj": {}', text)
        self.assertIn('"empty_arr": []', text)

    def test_raw_tokens_and_glyph(self):
        # A huge integer, an underflowing float and a surrogate-pair glyph,
        # behind a BOM: every token survives the parse-emit round trip
        # exactly.
        self.snapshot.write_bytes((
            '\ufeff' + r'{"int":98765432109876543210987654321,'
            r'"val":1.234567890123456789e-120,'
            r'"glyph":"\uD83D\uDE00\uF900"}').encode('utf-8'))
        result = self.run_helper()
        self.assertEqual(result.returncode, 0)
        staged = self.stage.read_bytes()
        self.assertTrue(staged.startswith(b'{'))
        self.assertIn(b'98765432109876543210987654321', staged)
        self.assertIn(b'1.234567890123456789e-120', staged)
        self.assertEqual(
            json.loads(staged.decode('utf-8'))['glyph'],
            '\U0001F600\uF900')

    # -- stage mechanics ------------------------------------------------------

    def test_stage_written_in_place_preserves_inode_and_mode(self):
        self.snap_text('{"unmanaged": true}')
        self.stage.chmod(0o600)
        before = os.stat(self.stage)
        result = self.run_helper()
        self.assertEqual(result.returncode, 0)
        after = os.stat(self.stage)
        self.assertEqual((after.st_ino, after.st_dev),
                         (before.st_ino, before.st_dev))
        self.assertEqual(stat.S_IMODE(after.st_mode), 0o600)
        self.assertNotEqual(self.stage.read_bytes(), b'untouched')
        self.assertEqual(self.stage_tree()['unmanaged'], True)

    # -- the shipped baseline -------------------------------------------------

    def test_real_baseline_noop(self):
        real = self.root / 'real-baseline.json'
        real.write_bytes(REAL_BASELINE.read_bytes())
        self.snapshot.write_bytes(REAL_BASELINE.read_bytes())
        result = self.run_helper(baseline=real)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(self.stage.read_bytes(), REAL_BASELINE.read_bytes())

    def test_real_baseline_customized_merge(self):
        real = self.root / 'real-baseline.json'
        real.write_bytes(REAL_BASELINE.read_bytes())
        self.snap_text('{"sentinel":true}')
        result = self.run_helper(baseline=real)
        staged = self.stage_tree()
        self.assertEqual(staged['sentinel'], True)
        self.assertEqual(staged['model'], 'openai/gpt-6.2-sol')
        self.assertEqual(len(staged['providers']['basalt']['models']), 6)


# Compare the merged values, not indentation of empty containers.
# The 512-depth success case is covered directly: Ruby's generator can
# impose a lower version-dependent limit than its own parser.
PARITY_SNAPSHOTS = [
    ('noop', _pretty(BASELINE_DOC)),
    ('insert', '{"unmanaged": true}'),
    ('compact-equal', json.dumps(BASELINE_DOC, ensure_ascii=False)),
    ('raw-tokens-bom', '\ufeff' + r'{"int":98765432109876543210987654321,'
     r'"val":1.234567890123456789e-120,'
     r'"glyph":"\uD83D\uDE00\uF900"}'),
    ('raw-numeric-forms',
     r'{"big": 98765432109876543210987654321, "trail": 1.50, '
     r'"exp": 1E+2, "expneg": 5e-7}'),
    ('string-escapes', r'{"s": "a\"b\\c\td\u0041"}'),
    ('dup-key', r'{"fixture-private":1,"fixture-private":2}'),
    ('case-sensitive-keys', r'{"fixture-private":1,"FIXTURE-PRIVATE":2}'),
    ('inline-comment', r'{"fixture-private": /* ignored */ 1}'),
    ('trailing-comma', r'{"fixture-private":1,}'),
    ('lone-surrogate', r'{"fixture-private":"\uDC00"}'),
    ('mispaired-surrogate', r'{"fixture-private":"\uD800\u0041"}'),
    ('surrogate-pair', r'{"glyph":"\uD83D\uDE00"}'),
    ('nan', r'{"fixture-private":NaN}'),
    ('unicode-digit', '{"fixture-private":١}'),
    ('control-char', '{"fixture-private":"a\x01b"}'),
    ('models-null', r'{"providers":{"basalt":{"models":null}}}'),
    ('snap-providers-null', r'{"providers": null}'),
    ('top-level-array', '[1, 2]'),
    ('empty', ''),
    ('mismatched-close', '[1}'),
    ('leading-zero', '{"a":01}'),
    ('bom-change', '\ufeff{"unmanaged": true}'),
    ('depth-513', _nested(513)),
    ('invalid-utf8', b'{"fixture-private": "\xff"}'),
]


class RubyParityTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.baseline = self.root / 'baseline.json'
        self.snapshot = self.root / 'snapshot.json'
        self.stage = self.root / 'stage.json'
        self.baseline.write_bytes(_pretty(BASELINE_DOC).encode('utf-8'))

    @unittest.skipUnless(RUBY, 'ruby not on PATH')
    def test_parity(self):
        for label, content in PARITY_SNAPSHOTS:
            with self.subTest(label):
                outcomes = []
                for argv in ([sys.executable, '-I', str(HELPER)],
                             [RUBY, str(REPO / 'merge-opencode.rb')]):
                    data = (content.encode('utf-8')
                            if isinstance(content, str) else content)
                    self.snapshot.write_bytes(data)
                    self.stage.write_bytes(b'untouched')
                    result = subprocess.run(
                        argv + [str(self.baseline), str(self.snapshot),
                                str(self.stage)],
                        capture_output=True)
                    stderr = (b'' if result.returncode == 0 else
                              b'diagnostic'
                              if result.stderr.startswith(b'merge-opencode: ')
                              else result.stderr)
                    staged = self.stage.read_bytes()
                    if result.returncode == 0:
                        staged = json.loads(
                            staged.decode('utf-8-sig'),
                            parse_int=lambda token: ('int', token),
                            parse_float=lambda token: ('float', token))
                    outcomes.append((result.returncode, stderr, staged))
                self.assertEqual(outcomes[0], outcomes[1])


if __name__ == '__main__':
    unittest.main()
