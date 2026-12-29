#!/usr/bin/env python3
"""Save what each AI account cost per day, by Memory, Subagent and Main chat, for Pulse to show.

Reads, never writes, the pi sessions and Antigravity conversations of every machine in ~/.config/agents/hosts
(over ssh for all but mac). Amounts are list-price estimates in US dollars, days are UTC. Saved days outlive
the sessions they came from. Prints machine names, dates and totals only, never conversation text.

Usage: account-cost.py [--full]    (--full reads all sessions again, not only those since the last read)
Saves: ~/Library/Application Support/Pulse/account-costs.json. Test: python3 scripts/test-account-cost.py
"""
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile

ACCOUNT = re.compile(r'(anthropic|openai-codex)(-\d+)?')
# Dollars per million tokens: input, output, cache write, cache read. Antigravity saves tokens, not cost.
PRICES = {
    'gemini-4-neon': (3, 15, 0, .15),
    'gemini-4-hydrogen': (1.5, 7.5, 0, .075),
    'claude-opus-4-6': (5, 25, 6.25, .5),
}
UTC = '%Y-%m-%dT%H:%M:%SZ'


def saved_file():
    return Path.home() / 'Library/Application Support/Pulse/account-costs.json'


# Worker: runs on each machine.

def collect(since):
    """{day: {account: {kind: USD}}} for every UTC day from `since` ('YYYY-MM-DD', or '0' for all)."""
    days = defaultdict(dict)
    oldest = 0 if since == '0' else datetime.fromisoformat(since).replace(tzinfo=timezone.utc).timestamp()
    add_pi(days, since, oldest)
    add_antigravity(days, since, oldest)
    return days


def add_pi(days, since, oldest):
    seen = set()
    # Sorted: a file name starts with its time, so a fork comes after the session whose entries it repeats.
    for path in sorted((Path.home() / '.pi/agent/sessions').rglob('*.jsonl'), key=lambda p: (p.name, str(p))):
        try:
            if path.stat().st_mtime < oldest:
                continue
            lines = open(path, errors='replace')
        except FileNotFoundError:
            continue
        chat = 'main'
        with lines:
            for line in lines:
                if '"om.' not in line and '"assistant"' not in line and '"toolsAdded"' not in line:
                    continue
                try:
                    entry = json.loads(line)
                except ValueError:
                    continue
                message = entry.get('message') or {}
                # Only a spawned agent holds ask_question.
                if any((t.get('name') if isinstance(t, dict) else t) == 'ask_question' for t in message.get('toolsAdded') or []):
                    chat = 'subagent'
                if str(entry.get('customType', '')).startswith('om.'):
                    kind, source = 'memory', (entry.get('data') or {}).get('worker') or {}
                elif message.get('role') == 'assistant':
                    kind, source = chat, message
                else:
                    continue
                key = (entry.get('id'), entry.get('timestamp') or '')
                if not ACCOUNT.fullmatch(source.get('provider') or '') or key[1] < since or key in seen:
                    continue
                seen.add(key)
                usd = (source.get('usage') or {}).get('cost') or 0
                usd = (usd.get('total') or 0) if isinstance(usd, dict) else usd
                if usd:
                    kinds = days[key[1][:10]].setdefault(source['provider'], {'memory': 0, 'subagent': 0, 'main': 0})
                    kinds[kind] += usd


def varint(data, at):
    value = shift = 0
    while True:
        byte = data[at]
        at += 1
        value |= (byte & 127) << shift
        shift += 7
        if byte < 128:
            return value, at


def fields(data):
    """The first value of each field of one protobuf message."""
    at, found = 0, {}
    while at < len(data):
        tag, at = varint(data, at)
        wire = tag & 7
        if wire == 0:
            value, at = varint(data, at)
        elif wire == 2:
            size, at = varint(data, at)
            value, at = data[at:at + size], at + size
        elif wire in (1, 5):
            size = 8 if wire == 1 else 4
            value, at = data[at:at + size], at + size
        else:
            raise ValueError('not a protobuf message')
        found.setdefault(tag >> 3, value)
    return found


def add_antigravity(days, since, oldest):
    for root in ('antigravity', 'antigravity-cli'):
        for path in sorted((Path.home() / '.gemini' / root / 'conversations').glob('*.db')):
            files = [Path(f'{path}{end}') for end in ('', '-wal', '-shm')]
            changed = max(f.stat().st_mtime for f in files if f.exists())
            if changed < oldest:
                continue
            # A copy, so a running Antigravity is never locked or changed.
            with tempfile.TemporaryDirectory() as copy:
                try:
                    for f in files:
                        if f.exists():
                            shutil.copy(f, copy)
                    db = sqlite3.connect(Path(copy) / path.name)
                    calls = [data for (data,) in db.execute('select data from gen_metadata')]
                    steps = dict(db.execute('select idx, metadata from steps'))
                    db.close()
                except (OSError, sqlite3.Error) as error:
                    print(f'{root} {path.stem}: not readable: {type(error).__name__}', file=sys.stderr)
                    continue
            for data in calls:
                try:
                    call = fields(data)
                    body = fields(call[1])
                    usage = fields(body[4])
                    tokens = [usage.get(n, 0) for n in (2, 3, 4, 5)]
                except (KeyError, IndexError, ValueError, TypeError):
                    print(f'{root} {path.stem}: a call without readable usage', file=sys.stderr)
                    continue
                if not any(tokens):
                    continue
                try:
                    at = fields(fields(steps[varint(call[2], 0)[0]])[1])[1]
                except (KeyError, IndexError, ValueError, TypeError):
                    at = changed
                day = datetime.fromtimestamp(at, timezone.utc).strftime('%Y-%m-%d')
                if day < since:
                    continue
                model = body.get(19, b'').decode(errors='replace')
                price = next((p for name, p in PRICES.items() if model == name or model.startswith(name + '-')), None)
                cost = days[day].setdefault('antigravity', {'main': 0, 'unpriced': 0})
                if price:
                    cost['main'] += sum(t * p for t, p in zip(tokens, price)) / 1e6
                else:
                    cost['unpriced'] += 1


# Launcher, on the Mac.

def ask(host, since):
    label, _, address = host
    argv = ['/usr/bin/env', 'python3', '-', '--worker', since]
    if label != 'mac':
        argv = ['ssh', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=10', address, f'python3 - --worker {since}']
    try:
        run = subprocess.run(argv, input=Path(__file__).read_text(), capture_output=True, text=True, timeout=1500)
        for line in run.stderr.splitlines()[-5:]:
            print(f'{label}: {line}')
        return json.loads(run.stdout) if run.returncode == 0 else None
    except (subprocess.TimeoutExpired, ValueError):
        return None


def main(argv):
    now = datetime.now(timezone.utc)
    hosts = [line.split()[:3] for line in (Path.home() / '.config/agents/hosts').read_text().splitlines()
             if line.strip() and not line.startswith('#')]
    out = saved_file()
    # A damaged file stops the run here: writing over it would lose the saved days.
    saved = json.loads(out.read_text())['machines'] if out.exists() else {}

    def since(label):
        read = (saved.get(label) or {}).get('readAt')
        if not read or '--full' in argv:
            return '0'
        # An hour back, so entries written around midnight are read again.
        return (datetime.strptime(read, UTC) - timedelta(hours=1)).strftime('%Y-%m-%d')

    with ThreadPoolExecutor() as pool:
        answers = list(pool.map(lambda host: ask(host, since(host[0])), hosts))
    for (label, *_), answer in zip(hosts, answers):
        machine = saved.setdefault(label, {'readAt': None, 'days': {}})
        if answer is None:
            print(f'{now:{UTC}} {label}: not read, last read {machine["readAt"]}')
            continue
        machine['readAt'] = now.strftime(UTC)
        for day, accounts in answer.items():
            kept = machine['days'].setdefault(day, {})
            for account, kinds in accounts.items():
                # Lower than saved means its sessions were deleted since: keep what was saved.
                if sum(kinds.values()) >= sum(kept.get(account, {}).values()):
                    kept[account] = kinds
        print(f'{now:{UTC}} {label}: read {len(answer)} days')

    out.parent.mkdir(parents=True, exist_ok=True)
    draft = out.with_suffix('.tmp')
    draft.write_text(json.dumps({'version': 1, 'machines': saved}, sort_keys=True))
    os.replace(draft, out)
    return 1 if None in answers else 0


if __name__ == '__main__':
    if sys.argv[1:2] == ['--worker']:
        print(json.dumps(collect(sys.argv[2])))
    else:
        sys.exit(main(sys.argv[1:]))
