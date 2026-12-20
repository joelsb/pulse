# Pulse

macOS menu bar app showing remaining usage on each AI subscription account and the Mac's own health.
Stack: Swift 6.2 SwiftPM package (`Package.swift`), SwiftUI, macOS 26, installed as `/Applications/Pulse.app`.

## Non-negotiables

- Never claim success from a previous turn. Re-run the check in this session or say it is unverified.
- Minimum code that solves the stated task. No speculative features, no drive-by refactors.
- `swift test` fails locally on CommandLineTools without Xcode (`no such module 'Testing'`), so never report it as a code failure and never skip testing because of it. Test locally with a standalone `swiftc -swift-version 6` harness that compiles the real sources, the pattern in `scripts/verify-rate-limit-backoff.sh` and the other `scripts/verify-*.sh`. CI (`.github/workflows/ci.yml`) runs `swift test`.
- `scripts/check-gauge-direction.py` reads `Sources/Pulse/UI/StatusBar/StatusBarLabelView.swift` directly for `GaugeDirection` and `displayValue`. Keep those references in that file; moving them into a helper fails the guard.
- Before reading code to debug the installed app, run `defaults read /Applications/Pulse.app/Contents/Info PulseGitCommit` and `defaults read /Applications/Pulse.app/Contents/Info PulseGitBranch` and check out that commit, never debug from your branch tip. Either command printing `does not exist` means an unstamped build: report its source as unverified, and name any branch or commit you pick from `CFBundleShortVersionString`, the binary date (`stat -f %Sm /Applications/Pulse.app/Contents/MacOS/Pulse`) or `git log` as inferred, never verified. Only a stamped `PulseGitCommit` that `git cat-file -e <commit>` finds is verified.
- Any menu bar visual change: after relaunching `/Applications/Pulse.app`, capture the top-right menu bar strip with `mac-tools` (`~/.agents/skills/mac-tools/SKILL.md`), `cd ~/MYNE/Projects/mac-tools && ./screenshot.js --region <screen width - 700>,0,700,30`, and read the image before reporting done.

## Commands

| What | Command |
|---|---|
| local gate (guards, debug build, OAuth rotation verifiers on the real Keychain, so never in CI), run before "done" | `bash scripts/check.sh` |
| replace the binary in the installed app, re-sign, relaunch | `bash scripts/build-app.sh --update-binary` |
| build the app bundle (add `--install` to replace `/Applications/Pulse.app`) | `bash scripts/build-app.sh` |
| 429 / Retry-After planted-defect verifier | `bash scripts/verify-rate-limit-backoff.sh` |
| other standalone harnesses | `bash scripts/verify-<name>.sh` |
| full test suite (CI or a Mac with Xcode only) | `swift test` |

## Map: wiring a provider

A new or renamed provider touches every file below.

| Path | What lives there |
|---|---|
| `Sources/Pulse/Core/Models/ProviderID.swift` | provider identifiers |
| `Sources/Pulse/Providers/ProviderFactory.swift` | builds the provider for an ID |
| `Sources/Pulse/UI/DesignSystem/DesignSystem.swift` | provider colours and tokens |
| `Sources/Pulse/UI/Components/ProviderBrandLogo.swift` | provider logo |
| `Sources/Pulse/UI/Panel/ProviderOverviewRail.swift` | overview rail entry |
| `Sources/Pulse/Core/Services/AccountNames.swift` | local display names and rename support per family |
| `Sources/Pulse/App/AppEnvironment.swift` | loads multi-account stores and binds account names |
| `Sources/Pulse/UI/Settings/AccountsSection.swift` | connect / disconnect in Settings |
| `Sources/Pulse/UI/Components/ProviderTabBar.swift` | panel tab |

## Read when relevant

- `docs/adr/` - why a constraint exists. Read before undoing one.
- `docs/findings/` - diagnosed failures. Read before touching the same area.
- `docs/ARCHITECTURE.md` - layers and data flow.
- `docs/DESIGN.md` - visual rules for the panel and menu bar.
- `future.md` - purpose and direction.

## Definition of done

1. `bash scripts/check.sh` prints `check.sh: ok` in this session, plus the `scripts/verify-*.sh` harness for any area you changed.
2. Menu bar visual changes: installed with `bash scripts/build-app.sh --update-binary` and the menu bar screenshot read.
3. Diff matches the request, nothing extra.
