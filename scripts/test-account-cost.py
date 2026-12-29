#!/usr/bin/env python3
"""Tests for account-cost.py, against a throwaway HOME. Run: python3 scripts/test-account-cost.py"""
import importlib.util
import json
import os
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location('account_cost', Path(__file__).with_name('account-cost.py'))
cost = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cost)

DAY = '2026-12-28'


def reply(id, usd, provider='anthropic', at=f'{DAY}T10:00:00.000Z'):
    return {'type': 'message', 'id': id, 'timestamp': at,
            'message': {'role': 'assistant', 'provider': provider, 'usage': {'cost': {'total': usd}}}}


def memory(id, usd, provider='anthropic'):
    return {'type': 'custom', 'customType': 'om.observe', 'id': id, 'timestamp': f'{DAY}T10:00:00.000Z',
            'data': {'worker': {'provider': provider, 'usage': {'cost': usd}}}}


def spawned():
    return {'id': 's', 'timestamp': f'{DAY}T09:00:00.000Z', 'message': {'role': 'user', 'toolsAdded': [{'name': 'ask_question'}]}}


def varint(n):
    out = b''
    while n > 127:
        out, n = out + bytes([n & 127 | 128]), n >> 7
    return out + bytes([n])


def field(number, value):
    if isinstance(value, int):
        return varint(number << 3) + varint(value)
    return varint(number << 3 | 2) + varint(len(value)) + value


class Collector(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = Path(self.tmp.name)
        self.old = os.environ['HOME']
        os.environ['HOME'] = str(self.home)
        (self.home / '.config/agents').mkdir(parents=True)
        (self.home / '.config/agents/hosts').write_text('# comment\nmac 1 mac\n')

    def tearDown(self):
        os.environ['HOME'] = self.old
        self.tmp.cleanup()

    def session(self, name, *entries):
        path = self.home / '.pi/agent/sessions/p' / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(''.join(json.dumps(e) + '\n' for e in entries))
        return path

    def antigravity(self, model, tokens, at=1798452000):  # 2026-12-28 10:00 UTC
        path = self.home / '.gemini/antigravity-cli/conversations/c.db'
        path.parent.mkdir(parents=True, exist_ok=True)
        db = sqlite3.connect(path)
        db.execute('create table gen_metadata (idx integer, data blob)')
        db.execute('create table steps (idx integer, metadata blob)')
        usage = b''.join(field(n, v) for n, v in zip((2, 3, 4, 5), tokens))
        db.execute('insert into gen_metadata values (0, ?)', (field(1, field(4, usage) + field(19, model.encode())) + field(2, varint(7)),))
        db.execute('insert into steps values (7, ?)', (field(1, field(1, at)),))
        db.commit()
        db.close()

    def saved(self):
        return json.loads(cost.saved_file().read_text())['machines']

    def test_splits_by_kind_and_counts_a_fork_once(self):
        self.session('1.jsonl', reply('a', 1.0), memory('m', 0.25))
        self.session('2.jsonl', reply('a', 1.0), spawned(), reply('b', 2.0), reply('c', 4.0, 'openai-codex-2'), reply('x', 9.0, 'openrouter'))
        self.assertEqual(cost.collect('0'), {DAY: {
            'anthropic': {'memory': 0.25, 'subagent': 2.0, 'main': 1.0}, 'openai-codex-2': {'memory': 0, 'subagent': 4.0, 'main': 0}}})

    def test_antigravity_tokens_are_priced_on_the_day_of_their_step(self):
        self.antigravity('gemini-4-neon', (1_000_000, 100_000, 0, 2_000_000))
        self.assertEqual(cost.collect('0'), {DAY: {'antigravity': {'main': 4.8, 'unpriced': 0}}})

    def test_antigravity_model_without_a_price_is_counted_not_zero(self):
        self.antigravity('gemini-9-new', (10, 10, 0, 0))
        self.assertEqual(cost.collect('0'), {DAY: {'antigravity': {'main': 0, 'unpriced': 1}}})

    def test_second_run_saves_the_same_totals(self):
        self.session('1.jsonl', reply('a', 1.0))
        self.assertEqual(cost.main([]), 0)
        first = self.saved()['mac']['days']
        cost.main([])
        self.assertEqual(self.saved()['mac']['days'], first)
        self.assertEqual(first[DAY]['anthropic']['main'], 1.0)

    def test_deleted_sessions_never_lower_a_saved_day(self):
        path = self.session('1.jsonl', reply('a', 5.0))
        cost.main([])
        path.unlink()
        self.session('2.jsonl', reply('b', 1.0))
        cost.main(['--full'])
        self.assertEqual(self.saved()['mac']['days'][DAY]['anthropic']['main'], 5.0)

    def test_unreachable_machine_keeps_its_days_and_its_old_read_time(self):
        (self.home / '.config/agents/hosts').write_text('mac 1 mac\nfar 1 no-such-host.invalid\n')
        old = {'readAt': '2026-12-27T08:00:00Z', 'days': {DAY: {'anthropic': {'memory': 0, 'subagent': 0, 'main': 3.0}}}}
        cost.saved_file().parent.mkdir(parents=True)
        cost.saved_file().write_text(json.dumps({'version': 1, 'machines': {'far': old}}))
        self.assertEqual(cost.main([]), 1)
        self.assertEqual(self.saved()['far'], old)
        self.assertIsNotNone(self.saved()['mac']['readAt'])

    def test_a_machine_never_read_is_listed_without_a_time(self):
        (self.home / '.config/agents/hosts').write_text('far 1 no-such-host.invalid\n')
        cost.main([])
        self.assertEqual(self.saved(), {'far': {'readAt': None, 'days': {}}})

    def test_a_damaged_saved_file_stops_the_run_and_is_kept(self):
        cost.saved_file().parent.mkdir(parents=True)
        cost.saved_file().write_text('{broken')
        with self.assertRaises(ValueError):
            cost.main([])
        self.assertEqual(cost.saved_file().read_text(), '{broken')


if __name__ == '__main__':
    unittest.main()
