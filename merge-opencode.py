#!/usr/bin/env python3
# merge-opencode.py — merge the shipped opencode config baseline into the
# bytes of an existing target's opencode.json, staging the result. Python
# 3.10+, stdlib only; the Windows installer fallback for when no usable Ruby
# is on PATH. Invoked by the installer (isolated mode) as:
#
#   python -I merge-opencode.py BASELINE SNAPSHOT STAGE
#
#   BASELINE  the repo's baseline.json (regular, non-symlink file)
#   SNAPSHOT  the target's opencode.json bytes, snapshotted by the caller
#   STAGE     the caller's pre-created protected stage (existing regular,
#             non-symlink, non-reparse-point file); the caller owns the swap
#             into the target, and the three paths are always distinct files
#
# Mirrors merge-opencode.rb — same CLI, same strict merge contract, with no
# lexical scanner of its own: both documents are decoded as strict UTF-8 (an
# optional leading BOM through the utf-8-sig codec) and parsed by json.loads
# with every permissive flag off — object_pairs_hook rejects duplicate keys,
# parse_constant refuses NaN/Infinity, and parse_int/parse_float carry each
# number as its exact raw token, so no number round-trips through a float,
# an int limit or an under/overflow. A post-parse iterative walk refuses
# what the stdlib parser lets through: nesting over 512 containers and
# unpaired surrogate codepoints in keys and strings. Shape checks are
# isinstance-dict; equality is type-aware (True is not 1) over number
# tokens — integer tokens compare numerically, so -0 == 0 as in Ruby — and
# a no-op merge reuses the snapshot's bytes. Diagnostics never echo a key,
# value or contents of either document. Only the stage is
# written here: it is opened in place without truncating first, its lstat
# and the opened descriptor's fstat are verified regular, non-reparse and
# distinct from both sources, and only then is it truncated and written;
# the existing installer owns the ACL and the atomic publication.
import json
import os
import stat
import sys

MAX_NESTING = 512
TOP_KEYS = frozenset({'$schema', 'default_agent', 'model'})
_FILE_ATTRIBUTE_REPARSE_POINT = getattr(
    stat, 'FILE_ATTRIBUTE_REPARSE_POINT', 0x400)


class MergeError(Exception):
    """A refusal whose message does not include document contents."""


class RawNumber:
    """A JSON number token carried exactly as its raw text; emission returns
    the token. Integer tokens compare numerically (Ruby's Integer semantics:
    -0 == 0, big integers exact); decimal tokens compare by exact token, so
    1.50 and 1.5 differ and huge or underflowing tokens survive untouched."""

    __slots__ = ('raw',)

    def __init__(self, raw):
        self.raw = raw

    def __eq__(self, other):
        if isinstance(other, RawNumber):
            # JSON forbids leading zeros. Only -0 and 0 can compare equal
            # while having different integer spellings.
            return self.raw == other.raw or {self.raw, other.raw} == {'-0', '0'}
        return NotImplemented


# Parsing: json.loads with every permissive flag off. A JSONDecodeError
# (ValueError) is the scanner's single malformed-document fault; hook raises
# propagate as-is. The working tree is plain dicts, so by-exact-ID model
# replacements never trip the duplicate guard.

def _unique_pairs(pairs):
    obj = {}
    for key, value in pairs:
        if key in obj:
            raise MergeError('duplicate object key')
        obj[key] = value
    return obj


def _reject_constant(name):
    raise MergeError('malformed JSON document')


def _loads(text):
    try:
        return json.loads(
            text,
            object_pairs_hook=_unique_pairs,
            parse_int=RawNumber,
            parse_float=RawNumber,
            parse_constant=_reject_constant)
    except ValueError:
        raise MergeError('malformed JSON document') from None


# Post-parse audit: the stdlib parser has no nesting cap and keeps unpaired
# surrogates (a lone \u escape survives; a high surrogate is combined only
# with a following low one). Both are refused here, iteratively, so no
# recursion-frame ceiling sits below the 512 cap.

def _lone_surrogate(value):
    return (isinstance(value, str)
            and any('\ud800' <= c <= '\udfff' for c in value))


def _audit(root):
    stack = [(root, 1)]
    while stack:
        value, depth = stack.pop()
        if depth > MAX_NESTING:
            raise MergeError(
                'document nests deeper than %d containers' % MAX_NESTING)
        if isinstance(value, dict):
            for key, item in value.items():
                if _lone_surrogate(key) or _lone_surrogate(item):
                    raise MergeError('unpaired surrogate in an object')
                if isinstance(item, (dict, list)):
                    stack.append((item, depth + 1))
        elif isinstance(value, list):
            for item in value:
                if _lone_surrogate(item):
                    raise MergeError('unpaired surrogate in an array')
                if isinstance(item, (dict, list)):
                    stack.append((item, depth + 1))


def _parse(text, label):
    tree = _loads(text)
    _audit(tree)
    if not isinstance(tree, dict):
        raise MergeError('%s document is not a JSON object' % label)
    return tree


def values_equal(a, b):
    """Compare values without consuming Python frames per container."""
    stack = [(a, b)]
    while stack:
        a, b = stack.pop()
        if type(a) is not type(b):
            return False
        if isinstance(a, dict):
            if a.keys() != b.keys():
                return False
            stack.extend((value, b[key]) for key, value in a.items())
        elif isinstance(a, list):
            if len(a) != len(b):
                return False
            stack.extend(zip(a, b))
        elif a != b:
            return False
    return True


def _fill(existing, base):
    changed = False
    for key, base_value in base.items():
        if key in existing:
            if (isinstance(base_value, dict)
                    and isinstance(existing[key], dict)
                    and _fill(existing[key], base_value)):
                changed = True
        else:
            existing[key] = base_value
            changed = True
    return changed


def _merge_provider(existing, base):
    changed = False
    for key, base_value in base.items():
        if key not in existing:
            existing[key] = base_value
            changed = True
        elif key == 'models':
            models = existing[key]
            for mid, model in base_value.items():
                if mid not in models or not values_equal(models[mid], model):
                    models[mid] = model
                    changed = True
        elif key == 'settings':
            if _fill(existing[key], base_value):
                changed = True
    return changed


def _merge_trees(snap_tree, base_tree):
    changed = False
    # Both trees are owned by this merge; only the original bytes are reused.
    merged = snap_tree
    for key, base_value in base_tree.items():
        if key in TOP_KEYS:
            if key in merged and values_equal(merged[key], base_value):
                continue
            merged[key] = base_value
            changed = True
        elif key == 'providers':
            if 'providers' in merged:
                existing = merged['providers']
                for pid, block in base_value.items():
                    if pid not in existing:
                        existing[pid] = block
                        changed = True
                    elif _merge_provider(existing[pid], block):
                        changed = True
            else:
                merged['providers'] = base_value
                changed = True
    return merged, changed


# Shape: managed containers on both sides — the providers container, each
# managed provider block, its settings and models. Presence, not truthiness,
# decides: the key plus isinstance-dict, so a present null is a present,
# wrong-shaped container.

def _require_object(value, what):
    if not isinstance(value, dict):
        raise MergeError('%s is not an object' % what)


def _check_managed(block, what):
    _require_object(block, what)
    for child in ('settings', 'models'):
        if child in block:
            _require_object(block[child], '%s (%s)' % (what, child))


def _validate_shapes(base_tree, snap_tree):
    providers = base_tree.get('providers')
    if 'providers' in base_tree:
        _require_object(providers, 'the baseline providers container')
        for block in providers.values():
            _check_managed(block, 'a baseline managed provider')
    if not isinstance(providers, dict) or 'providers' not in snap_tree:
        return
    snapshot = snap_tree['providers']
    _require_object(snapshot, 'the snapshot providers container')
    for pid, block in snapshot.items():
        if pid in providers:
            _check_managed(block, 'a snapshot managed provider')


# Emission: a JSON.pretty_generate mirror — two-space indent, one member per
# line, empty containers inline, RawNumber tokens verbatim, strings escaped
# for control characters below 0x20 (quote and backslash always), everything
# else — non-ASCII included — emitted raw.

def _dumps(value, depth):
    if isinstance(value, dict):
        if not value:
            return '{}'
        pad = '  ' * (depth + 1)
        parts = ['{\n']
        for index, (key, item) in enumerate(value.items()):
            parts.append(',\n' if index else '')
            parts.append(pad + json.dumps(key, ensure_ascii=False) + ': ')
            parts.append(_dumps(item, depth + 1))
        parts.append('\n' + '  ' * depth + '}')
        return ''.join(parts)
    if isinstance(value, list):
        if not value:
            return '[]'
        pad = '  ' * (depth + 1)
        parts = ['[\n']
        for index, item in enumerate(value):
            parts.append(',\n' if index else '')
            parts.append(pad + _dumps(item, depth + 1))
        parts.append('\n' + '  ' * depth + ']')
        return ''.join(parts)
    if isinstance(value, RawNumber):
        return value.raw
    return json.dumps(value, ensure_ascii=False)


# Reading and staging. A managed path must be a regular, non-symlink file;
# on Windows a reparse point (file symlink, junction, cloud placeholder) is
# refused too. The stage is opened in place — O_WRONLY without O_TRUNC — so
# the pre-created file and its Windows ACL survive rather than being
# replaced: the opened descriptor is fstat-verified against the lstat and
# against both sources before anything is truncated or written, so a stage
# that aliases a source is refused without touching it.

def _identity(st, what):
    if (not stat.S_ISREG(st.st_mode)
            or getattr(st, 'st_file_attributes', 0) & _FILE_ATTRIBUTE_REPARSE_POINT):
        raise MergeError('%s is not a regular file' % what)
    if not st.st_ino:
        raise MergeError('could not verify %s file identity' % what)
    return st.st_dev, st.st_ino


def _path_identity(path, what):
    try:
        return _identity(os.lstat(path), what)
    except OSError:
        raise MergeError('%s is not a regular file' % what) from None


def _checked_fd(fd, expected, what):
    st = os.fstat(fd)
    if _identity(st, what) != expected:
        raise MergeError('%s file identity changed' % what)
    return st


def _read_document(path, label):
    identity = _path_identity(path, label)
    with open(path, 'rb') as handle:
        _checked_fd(handle.fileno(), identity, label)
        data = handle.read()
    try:
        text = data.decode('utf-8-sig')
    except UnicodeDecodeError:
        raise MergeError('%s document is not valid UTF-8' % label) from None
    return text, data, identity


def _stage(path, out_bytes, identities):
    identity = _path_identity(path, 'stage')
    flags = os.O_WRONLY | getattr(os, 'O_BINARY', 0) | getattr(os, 'O_NOFOLLOW', 0)
    fd = os.open(path, flags)
    try:
        fd_st = _checked_fd(fd, identity, 'stage')
        if identity in identities:
            raise MergeError('stage resolves to the same file as a source')
        if fd_st.st_nlink != 1:
            raise MergeError('stage does not have exactly one link')
        os.ftruncate(fd, 0)
        remaining = memoryview(out_bytes)
        while remaining:
            written = os.write(fd, remaining)
            if not written:
                raise MergeError('could not finish writing the stage')
            remaining = remaining[written:]
        os.fsync(fd)
    finally:
        os.close(fd)


def _main(argv):
    if len(argv) != 3:
        raise MergeError(
            'usage: python merge-opencode.py BASELINE SNAPSHOT STAGE')
    baseline_path, snapshot_path, stage_path = argv
    base_text, _, base_id = _read_document(baseline_path, 'baseline')
    snap_text, snap_bytes, snap_id = _read_document(snapshot_path, 'snapshot')
    base_tree = _parse(base_text, 'baseline')
    snap_tree = _parse(snap_text, 'snapshot')
    _validate_shapes(base_tree, snap_tree)
    merged, changed = _merge_trees(snap_tree, base_tree)
    out_bytes = snap_bytes
    if changed:
        emitted = _dumps(merged, 0) + '\n'
        if emitted != snap_text:
            out_bytes = emitted.encode('utf-8')
    _stage(stage_path, out_bytes, (base_id, snap_id))


def _run(argv):
    try:
        _main(argv)
    except MergeError as exc:
        sys.stderr.write('merge-opencode: %s\n' % exc)
        raise SystemExit(1)
    except Exception:
        sys.stderr.write('merge-opencode: could not safely read, merge, '
                         'or stage the config\n')
        raise SystemExit(1)


if __name__ == '__main__':
    _run(sys.argv[1:])
