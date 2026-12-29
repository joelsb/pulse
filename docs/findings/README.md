# Findings

Diagnosed errors: symptom, wrong diagnosis it invites, mechanism, fix, proof, status, do-not-undo.

| Date | File | Symptom | Status |
|---|---|---|---|
| 2026-12-29 | [2026-12-29-swift-test-signal-5-view-static-isolation.md](2026-12-29-swift-test-signal-5-view-static-isolation.md) | `swift test` exits with `unexpected signal code 5` and names no failing test | fixed, verified locally |
| 2026-12-29 | [2026-12-29-oauth-callback-page-dropped.md](2026-12-29-oauth-callback-page-dropped.md) | Loopback listener tests fail with `Code=-1004 "Could not connect to the server."`; sign-in page can be lost | fixed, verified by tests |
| 2026-12-19 | [2026-12-19-agy-primary-probe.md](2026-12-19-agy-primary-probe.md) | Signed-in agy blocked by legacy Keychain probe | proven working |
| 2026-12-12 | [2026-12-12-oauth-refresh-cap-froze-account-usage.md](2026-12-12-oauth-refresh-cap-froze-account-usage.md) | Connected Claude accounts showed days-old usage; Pulse grants expired, refresh had stopped after 3 failures for the life of the process | fixed, verified in harness |
| 2026-12-01 | [2026-12-01-panel-account-switch-layout-crash.md](2026-12-01-panel-account-switch-layout-crash.md) | Panel freezes and crashes with SIGABRT (`_postWindowNeedsUpdateConstraints` loop) when switching accounts | fixed, verified in harness |
| 2026-11-21 | [2026-11-21-settings-form-clipped-by-fixed-size-toggles.md](2026-11-21-settings-form-clipped-by-fixed-size-toggles.md) | Settings window cut off on both sides; Form 744pt wide inside the 500pt window | fixed, seen in isolated real window |
| 2026-10-23 | [2026-10-23-codex-weekly-window-mislabeled-session.md](2026-10-23-codex-weekly-window-mislabeled-session.md) | Codex prolite weekly-only window mislabeled or rejected; simple view needs empty session ring above weekly bar | proven working |
| 2026-09-17 | [2026-09-17-menubar-drops-weekly-spend-provider.md](2026-09-17-menubar-drops-weekly-spend-provider.md) | Connected provider (Codex) with real weekly spend disappeared from the menu bar when its 5-hour window read 0% | proven working |
