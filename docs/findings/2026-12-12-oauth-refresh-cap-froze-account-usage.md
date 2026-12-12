# Connected Claude accounts froze on stale usage: the refresh cap was a stop for the life of the process

## Symptom

The panel showed old numbers for the two connected Claude accounts (the cards dimmed), while the first account updated normally.
At 2026-12-12 22:35 UTC, compared with the live `GET https://api.anthropic.com/api/oauth/usage`:

| Account | Panel (remaining 5h / weekly) | Live API (used 5h / weekly) |
|---|---|---|
| first account | 65% / 5% | 36% / 95% (matches) |
| connected account 2 | 78% / 42% | 100% / 33% (stale) |
| connected account 3 | 100% / 71% | 30% / 96% (stale) |

Pulse's own grants (`de.byte.pulse.oauth`, one item per account uuid) had expired 7121 and 4623 minutes earlier, and the usage endpoint answered `HTTP 401` to both.
Pulse had been running since 2026-12-02 without relaunch.

## Wrong diagnosis it invites

"The refresh token is dead, reconnect the accounts."
It was not: the same refresh tokens, sent by hand with Pulse's own request body and `User-Agent: claude-cli/2.1.0` to `https://platform.claude.com/v1/oauth/token`, answered `200` for both accounts.

## Mechanism

`PulseOAuthStore.credentials(forAccountUUID:)` (`Sources/Pulse/Providers/Claude/PulseOAuthStore.swift`) only refreshed while `consecutiveRefreshFailures[uuid] < maxConsecutiveRefreshFailures` (3).
The counter only reset on a successful refresh, so three non-`invalid_grant` failures in a row (a sleep, a Wi-Fi drop, a 5xx) stopped refreshing that account for the rest of the process.
The access token then expired, `credentials` returned nil, `ClaudeConnectedProvider.fetch()` threw, and the panel kept the last good snapshot.
Connected accounts have no other token source (no Claude Code, jcode or pi fallback), so nothing else could refresh them.
`CodexOAuthStore` (`Sources/Pulse/Providers/Codex/CodexOAuthStore.swift`) had the same lifetime stop.

## Fix

The cap is now a 15 minute cooldown (`refreshCooldown`): after 3 failures in a row the account pauses, then the next call tries again.
Same change in `CodexOAuthStore`, where `refreshStalled()` now means "inside the cooldown".
Both verifiers also lacked `SecretStore.swift` in their source lists and no longer compiled; added.
Commit: see `git log --grep "refresh cap"` on the branch merged from `fix/connected-claude-refresh`.

## Proof

Failing case (before the fix), `bash scripts/verify-oauth-rotation.sh`:
`FAIL scenario 13: once the cooldown passes, the next call must try the refresh again: got 3, expected 4`
and `bash scripts/verify-codex-oauth-rotation.sh`:
`FAIL scenario 13: once the cooldown passes, the next call must try the refresh again: got 3, expected 4`

Passing case (after the fix), both scripts:
`PASS: clean sources pass and every planted defect is caught`

## Status

Fixed, verified in both harnesses. Live panel check after install recorded in the PR.

## Do not undo

Do not make the failure cap stop refreshing until relaunch again: an account with only Pulse's own grant has nothing else that refreshes it, and its usage freezes silently.
Do not drop the cap altogether either: scenario 10 still requires the pause, so a persistent failure does not hit the token endpoint every tick.
