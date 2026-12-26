#!/usr/bin/env python3
# test-agent-permissions.py — offline contract tests for the shipped agents'
# frontmatter permission rules. Each file's ordered permissions list is parsed
# into (action, resource, effect) tuples and evaluated last-match-wins against
# sample requests — effective verdicts, not deny-string greps. Coverage: the
# coordinator's file-tool allows, its ten sensitive read/edit denials and the
# glob/grep parity with worker, its four named subagent allows and the denied
# spawn targets, the worker sensitive-set parity, the primaries' six named
# spawn allows and the leaves' total spawn denial. Wildcards are fnmatch-style
# on both sides; a request matching no rule falls through to the platform
# default, and every request asserted here matches at least one explicit rule.
# Stdlib only; no network, no live config, no writes.
import fnmatch
import re
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
AGENTS = REPO / 'agents'

COORDINATOR_MODEL = 'basalt/atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4-256k#high'

# One sample path per sensitive rule resource (.env, .env.*, .git/**,
# opencode.json*, service.json, opencode.db*, .ssh/**, .aws/**,
# .codex/auth.json, hybrid-backups/**).
SENSITIVE_PATHS = [
    'proj/.env',
    'proj/.env.local',
    'repo/.git/config',
    'config/opencode.json',
    'config/service.json',
    'data/opencode.db',
    'home/.ssh/id_ed25519',
    'home/.aws/credentials',
    'home/.codex/auth.json',
    'state/hybrid-backups/2026/snapshot.json',
]

# The only rules the coordinator adds over worker: four named subagent allows
# and the explicit unsubscribe_* deny.
COORDINATOR_ADDITIONS = {
    ('subagent', 'scout', 'allow'),
    ('subagent', 'worker', 'allow'),
    ('subagent', 'verifier', 'allow'),
    ('subagent', 'local', 'allow'),
    ('unsubscribe_*', '*', 'deny'),
}

# The primaries' six named spawn allows, and every shipped agent name plus one
# unknown — a leaf must deny every target.
PRIMARY_SPAWN_ALLOWS = {'scout', 'local', 'expert', 'worker', 'verifier', 'coordinator'}
SPAWN_TARGETS = ['scout', 'local', 'expert', 'worker', 'verifier', 'coordinator',
                 'hybrid', 'qybrid', 'local-mac', 'local-lin', 'local-win',
                 'unknown-agent']
LEAVES = ['scout.md', 'worker.md', 'verifier.md',
          'local-mac.md', 'local-lin.md', 'local-win.md']


def _rules(name):
    # One agent file's frontmatter permissions list as ordered
    # (action, resource, effect) tuples, plus the frontmatter text itself.
    text = (AGENTS / name).read_text(encoding='utf-8-sig')
    lines = text.splitlines()
    assert lines[0] == '---', f'{name}: no opening frontmatter fence'
    front = '\n'.join(lines[1:lines.index('---', 1)]) + '\n'
    rules = re.findall(
        r'  - action: "([^"]*)"\n    resource: "([^"]*)"\n    effect: "?([^"\n]+)"?',
        front)
    assert front.count('  - action: "') == len(rules), \
        f'{name}: unparsed permission entry'
    return rules, front


def _verdict(rules, action, resource):
    # Last-match-wins over the ordered rules; fnmatch-style wildcards on both
    # sides. No matching rule falls through to the platform default — denied
    # here, fail-closed; every asserted request matches an explicit rule.
    effect = 'deny'
    for rule_action, rule_resource, rule_effect in rules:
        if fnmatch.fnmatchcase(action, rule_action) and \
                fnmatch.fnmatchcase(resource, rule_resource):
            effect = rule_effect
    return effect


def _front_field(front, field):
    # One raw frontmatter scalar line's value.
    match = re.search(rf'^{field}: (.+)$', front, re.MULTILINE)
    assert match, f'{field}: missing from the frontmatter'
    return match.group(1)


def _sensitive_denials(rules):
    # The read/edit deny rules, in order — the sensitive-file contract.
    return [(a, r, e) for a, r, e in rules if a in ('read', 'edit') and e == 'deny']


class CoordinatorTests(unittest.TestCase):
    def setUp(self):
        self.rules, self.front = _rules('coordinator.md')

    def test_file_tools_allowed(self):
        for action in ('read', 'glob', 'grep', 'edit'):
            self.assertEqual(
                _verdict(self.rules, action, 'agents/hybrid.md'), 'allow',
                f'{action} on a normal path')

    def test_sensitive_read_and_edit_denied(self):
        for path in SENSITIVE_PATHS:
            for action in ('read', 'edit'):
                self.assertEqual(
                    _verdict(self.rules, action, path), 'deny',
                    f'{action} on {path}')

    def test_sensitive_glob_and_grep_allowed(self):
        # Documented parity with worker: the sensitive rules are action-scoped
        # to read/edit, so glob and grep on a sensitive path stay allowed —
        # pinned here so the behavior cannot drift silently.
        for path in SENSITIVE_PATHS:
            for action in ('glob', 'grep'):
                self.assertEqual(
                    _verdict(self.rules, action, path), 'allow',
                    f'{action} on {path}')

    def test_unlisted_actions_denied(self):
        # shell/execute/websearch/webfetch fall to the catch-all; the
        # external-directory and wildcard actions deny by their own rules.
        for action, resource in [('shell', 'ls -la'),
                                 ('execute', 'ls -la'),
                                 ('websearch', 'opencode permissions'),
                                 ('webfetch', 'https://example.invalid/'),
                                 ('external_directory', '/somewhere/else'),
                                 ('unsubscribe_test', '*'),
                                 ('gmail_send', '*')]:
            self.assertEqual(
                _verdict(self.rules, action, resource), 'deny',
                f'{action} {resource}')

    def test_subagent_allows(self):
        for name in ('scout', 'worker', 'verifier', 'local'):
            self.assertEqual(
                _verdict(self.rules, 'subagent', name), 'allow', name)

    def test_subagent_denies(self):
        # No expert, coordinator, primary or unknown spawn target: the
        # catch-all deny is the last match for every one.
        for name in ('expert', 'coordinator', 'hybrid', 'qybrid',
                     'unknown-agent'):
            self.assertEqual(
                _verdict(self.rules, 'subagent', name), 'deny', name)

    def test_skill_gmail_resources_denied(self):
        for resource in ('gmail-archive', 'Gmail-inbox', 'complain'):
            self.assertEqual(
                _verdict(self.rules, 'skill', resource), 'deny', resource)

    def test_mode_and_model(self):
        self.assertEqual(_front_field(self.front, 'mode'), 'subagent')
        self.assertEqual(_front_field(self.front, 'model'),
                         f'"{COORDINATOR_MODEL}"')


class SensitiveSetParityTests(unittest.TestCase):
    def test_sensitive_deny_rules_identical_to_worker(self):
        coord_rules, _ = _rules('coordinator.md')
        worker_rules, _ = _rules('worker.md')
        self.assertEqual(_sensitive_denials(coord_rules),
                         _sensitive_denials(worker_rules))
        self.assertEqual(len(_sensitive_denials(worker_rules)), 20)

    def test_coordinator_additions_over_worker(self):
        # Stripping the four named subagent allows and the explicit
        # unsubscribe_* deny must leave worker's list exactly — same rules,
        # same order, nothing else added or removed.
        coord_rules, _ = _rules('coordinator.md')
        worker_rules, _ = _rules('worker.md')
        stripped = [r for r in coord_rules if r not in COORDINATOR_ADDITIONS]
        self.assertEqual(stripped, worker_rules)
        for addition in sorted(COORDINATOR_ADDITIONS):
            self.assertEqual(coord_rules.count(addition), 1, str(addition))


class PrimaryTests(unittest.TestCase):
    def test_named_subagent_allow_set(self):
        for name in ('hybrid.md', 'qybrid.md'):
            rules, _ = _rules(name)
            allows = {r for a, r, e in rules if a == 'subagent' and e == 'allow'}
            self.assertEqual(allows, PRIMARY_SPAWN_ALLOWS, name)
            self.assertIn(('subagent', '*', 'deny'), rules, name)

    def test_subagent_verdicts(self):
        for name in ('hybrid.md', 'qybrid.md'):
            rules, _ = _rules(name)
            for spawn in sorted(PRIMARY_SPAWN_ALLOWS):
                self.assertEqual(_verdict(rules, 'subagent', spawn), 'allow',
                                 f'{name}: {spawn}')
            self.assertEqual(_verdict(rules, 'subagent', 'unknown-agent'),
                             'deny', f'{name}: unknown-agent')


class LeafTests(unittest.TestCase):
    def test_no_subagent_allows(self):
        for name in LEAVES:
            rules, _ = _rules(name)
            outgoing = [(a, r, e) for a, r, e in rules
                        if a == 'subagent' and e == 'allow']
            self.assertEqual(outgoing, [], name)

    def test_subagent_requests_denied(self):
        for name in LEAVES:
            rules, _ = _rules(name)
            for target in SPAWN_TARGETS:
                self.assertEqual(_verdict(rules, 'subagent', target), 'deny',
                                 f'{name}: {target}')


if __name__ == '__main__':
    unittest.main()
