# Panel freezes and crashes with SIGABRT when switching accounts

## Symptom

Clicking between accounts in the Pulse panel (`Pulse.app`) froze the panel for ~3 seconds and terminated with `EXC_CRASH` / `SIGABRT` (`Abort trap: 6`) across five crash reports after `afd350b` (`Pulse-2026-11-30-182440.ips` through `Pulse-2026-12-01-003855.ips`).
Unified log recorded repeated SwiftUI faults followed by an uncaught `NSGenericException`:
- `[com.apple.SwiftUI:Invalid Configuration] NSHostingView is being laid out reentrantly while rendering its SwiftUI content. This is not supported and the current layout pass will be skipped.`
- `The window has been marked as needing another Update Constraints in Window pass, but it has already had more Update Constraints in Window passes than there are views in the window. <Pulse.PulsePanel: ...> {{852, 215}, {838, 866}}`

## Wrong diagnosis it invites

Blaming a specific provider view (`ProviderDetailView`, Antigravity's extra model rows, or `ProviderOverviewRail`) or trying to remove the tab transition animation alone.
The crash happens because of how `PanelChromeView` and `PanelController` own the window frame, not because of a single provider card.

## Mechanism

Two layout mechanisms in `Sources/Pulse/App/PanelController.swift` fought each other during `NSDisplayCycle`:
1. `PanelChromeView` created `NSHostingView(rootView:)` with its default `sizingOptions` (`.standardBounds` = `[.minSize, .intrinsicContentSize, .maxSize]`) and pinned it to `effectView` and `PanelChromeView` with Auto Layout constraints. That published `NSHostingView`'s size constraints onto `PulsePanel`, so `-[NSWindow(NSConstraintBasedLayoutInternal) _changeWindowFrameFromConstraintsIfNecessary]` resized the window during `NSDisplayCycle`, firing `NSNextStepFrame.setFrameSize:` -> `NSHostingView.didChangeValue(forKey:)` -> `NSHostingView.invalidateSafeAreaCornerInsets()` -> `NSHostingView.setNeedsUpdate()` -> `-[NSWindow(NSDisplayCycle) _postWindowNeedsUpdateConstraints]` in a loop until AppKit aborted.
2. `PanelController.contentHeightChanged(_:)` and `contentWidthChanged(_:)` called `position()` -> `panel.setFrame(..., display: true)` synchronously inside SwiftUI's `.onGeometryChange` callback while `NSHostingView` was mid-render, causing reentrant `NSHostingView` layout faults (`_NSDetectedLayoutRecursion`).
3. In `Sources/Pulse/UI/Panel/PanelRootView.swift`, `columnArea` disabled animation on `railHeight` and `cardsHeight` separately instead of `areaHeight`, so switching accounts animated the rail's height frame-by-frame and fired `onHeightChange` repeatedly during the transition.

## Fix

Commit `f08ba4b`:
- `Sources/Pulse/App/PanelController.swift`: set `hostingView.sizingOptions = []` in `PanelChromeView.init`; coalesce and defer `position()` + `panel.invalidateShadow()` out of `.onGeometryChange` via `schedulePosition()` (`DispatchQueue.main.async`); skip `panel.setFrame` when the target frame already matches `panel.frame` within `0.5pt`.
- `Sources/Pulse/UI/Panel/PanelRootView.swift`: disable implicit animation on `value: areaHeight` for both the overview rail `ScrollView` and the inspector `VStack`.
- Added `scripts/verify-panel-layout-stability.sh` and `Tests/PulseTests/PanelLayoutStabilityTests.swift`.

## Proof

- Failing case (before `f08ba4b`):
  - `bash scripts/verify-panel-layout-stability.sh`: `FAIL: PanelChromeView must set hostingView.sizingOptions = [] so Auto Layout does not fight panel.setFrame`
  - Standalone `NSPanel` + `NSHostingView` stress repro switching tall/short content: `log show` recorded `NSHostingView is being laid out reentrantly while rendering its SwiftUI content. This is not supported and the current layout pass will be skipped.` and `It's not legal to call -layoutSubtreeIfNeeded on a view which is already being laid out.`
- Passing case (on `f08ba4b`):
  - `bash scripts/verify-panel-layout-stability.sh`: `ALL PASS: 40 switches, sizingOptions=[]` and `OK: panel layout stability verified (zero reentrant faults)`
  - `bash scripts/check.sh`: `check.sh: ok`

## Status

Fixed and verified in the standalone `PulsePanel` + `PanelChromeView` stress harness on 2026-12-01; installed into `/Applications/Pulse.app` via `scripts/build-app.sh --update-binary`. Real-use click testing across accounts in `/Applications/Pulse.app` awaits Joel's confirmation.

## Do not undo

Keep `hostingView.sizingOptions = []` in `PanelChromeView` and keep `PanelController.schedulePosition()` asynchronous outside SwiftUI's `.onGeometryChange`. Keep `scripts/verify-panel-layout-stability.sh` and `Tests/PulseTests/PanelLayoutStabilityTests.swift` passing.
