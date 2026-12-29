# `swift test` died with signal 5: a static helper on a View ran off the main actor

## Symptom

CI run 50552144307, step Test: `error: Process '.../swiftpm-testing-helper --test-bundle-path ... --testing-library swift-testing' exited with unexpected signal code 5`.
The log lists many started tests and names no failing one.

## Wrong diagnosis it invites

"The runner or Xcode image is broken", or "the last test started is the one that crashed".
Tests run in parallel, so the last line printed belongs to an unrelated test.

## Mechanism

`ProviderOverviewRail` (`Sources/Pulse/UI/Panel/ProviderOverviewRail.swift`) is a SwiftUI `View`, so its static functions are main-actor isolated.
The nonisolated tests in `Tests/PulseTests/ProviderOverviewRailTests.swift` called `grouped` directly.
The compiler only warned: `call to main actor-isolated static method 'grouped' in a synchronous nonisolated context [#ActorIsolatedCall]`.
At run time the closure in `order.map { ... }` checks its executor, and `_dispatch_assert_queue_fail` traps with SIGTRAP, which kills the whole test process.

The crash hid three more failures:

- `LoopbackCallbackListener` lost its reply page, see [2026-12-29-oauth-callback-page-dropped.md](2026-12-29-oauth-callback-page-dropped.md).
- `#expect(x?.windowDuration == 5 * 3600)` in the Gemini and Grok tests: the macro types the right side alone as Int, so it fails with `18000.0 == 18000`.
- `extraCodexAccountIsItsOwnMenuBarProvider` expected the built-in order from before Grok was added.

## Fix

Commit 1e373b8: `grouped`, `familyName` and `paceMarker` are `nonisolated`, the durations are the literals 18000 and 604800, and the expected order includes `.grok`.

## Proof

Find the crashing test with lldb: `lldb -b -o run -k bt -- <swiftpm-testing-helper> --test-bundle-path <binary> <binary> --testing-library swift-testing`.
It printed `name = '[Swift Testing] test groupsAccountsByProviderPreservingOrder()', stop reason = EXC_BREAKPOINT`.

`swift test` runs with CommandLineTools only when given the framework paths:

```
F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
L=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
swift test -Xswiftc -F$F -Xlinker -F$F -Xlinker -rpath -Xlinker $F -Xlinker -rpath -Xlinker $L
```

- Failing, before: `exited with unexpected signal code 5`
- Passing, after, 10 runs of 10: `Test run with 366 tests in 86 suites passed`

## Status

Fixed, verified locally on 2026-12-29 by the agent that wrote this. The CI result is in the pull request.

## Do not undo

Keep pure static helpers on a `View` `nonisolated`.
Treat an `[#ActorIsolatedCall]` warning in the test build as a crash, not as noise.
