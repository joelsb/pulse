# OAuth callback page dropped: the listener closed the connection before sending it

## Symptom

`LoopbackCallbackListener` tests failed on most runs with `NSURLErrorDomain Code=-1004 "Could not connect to the server."`.

## Wrong diagnosis it invites

"The listener was not bound yet, sleep longer", or "the port is still in TIME_WAIT".
Both are wrong: a failing run left a TIME_WAIT socket on the listener's port, so it had accepted the request, and a run started with all three ports in TIME_WAIT passed.

## Mechanism

`handle(connection:box:)` in `Sources/Pulse/Providers/Claude/ClaudeOAuthClient.swift` had `defer { connection.cancel() }`.
It ran right after `respond` queued the page, so the connection usually closed before the page was sent.
The client then retried, and the one-shot listener was already closed, so the retry was refused.
The Claude, Codex and Gemini sign-ins share this listener.

## Fix

Commit 1e373b8: removed the `defer`. Every path answers through `respond`, which cancels the connection when the send completes.
`parsesCodeAndStateFromARealRequest` now also asserts that the page contains `<h2>Signed in</h2>`.

## Proof

`swift test --filter Loopback`, 40 runs each:

- Failing, before: `passed 3 failed 37`
- Passing, after: `passed 40 failed 0`

## Status

Fixed, verified by tests on 2026-12-29. Not checked with a real browser sign-in.

## Do not undo

Do not cancel the connection outside the send completion in `respond`.
