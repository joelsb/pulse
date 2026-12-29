# 0006. Account costs are collected hourly from three machines and kept

Status: Accepted (JSB-239).

## Decision

`scripts/account-cost.py`, an hourly LaunchAgent on the Mac (`scripts/install-account-cost.sh`), reads the pi sessions and Antigravity conversations of every machine in `~/.config/agents/hosts` and saves dollars per machine, UTC day, account and kind (Memory, Subagent, Main chat) in `~/Library/Application Support/Pulse/account-costs.json`. Pulse only reads that file (`AccountCosts`).

- A saved day is replaced only by an equal or higher total, so deleting sessions never lowers history.
- A machine that cannot be read keeps its old read time, and the card names it after 3 hours.
- Antigravity saves tokens and no cost, so its calls are priced from `PRICES` in the script. It does not mark memory or subagent work: those two show a dash, never $0. A call to a model without a price is counted and named, never shown as $0.
- Rows match pi keys by login (Anthropic uuid, ChatGPT account id), as in `PiAccountResolver`. Antigravity does not save which login ran a call, so its costs go on the first Antigravity row.
- Days before 2026-11-07 are saved but not shown.

## What forced it

pi sessions are the only source that holds all three kinds, and two of the three machines are remote. A full read of the three machines took 106 s and a daily one 13 s (2026-12-29), so neither belongs in a panel refresh. The job must also run with the app closed.
pi saves only a key name per message. The Mac's `multi-pass.json` backups label `anthropic-2` as joeld on 2026-10-09 and as elara on 2026-11-06, so older days would name the wrong account.

## Consequences

Amounts are list-price estimates, not bills. Work done outside pi and Antigravity (Claude Code, Codex CLI) is not in them. "Today" is the UTC day. The 2026-11-07 date rests on the Mac's labels: the oldest label is from 2026-11-16 on OMEN and 2026-12-02 on ssh-joel. If a key gets another login again, move `AccountCosts.loginsSettled`.

## Rejected

- Extending `PiLogParser`: it reads this Mac only, drops Memory entries and has no subagent mark.
- Extending `quota-watch`: it runs daily, only for accounts near their limit, and its alerts must not change.

## Revisit when

pi or Antigravity saves the login or the kind per call.
