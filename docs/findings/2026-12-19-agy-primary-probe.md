# Signed-in Antigravity appeared disconnected

Symptom: “Antigravity isn't connected.” despite working `agy usage`. Signing in again is not the diagnosis.

The scheduler stopped at the legacy Keychain probe before asking the CLI for quota. Fix 385c37c allows the local executable probe and reads `agy usage` first. Only fall back to the legacy API without usable CLI data.

Proof: `/tmp/pulse-agy-live/check` (temporary Swift 6 harness calling the real provider with a missing Keychain item) printed `FAIL: probe blocked signed-in agy` before and `PASS remaining: 5h 62.0 weekly 76.0 extras 2` after. The installed app recorded 38% and 24% used against 62% and 76% remaining in `agy usage`.

Status: proven working by the coding agent on Joel's Mac, 2026-12-19. Do not require the legacy Keychain item before running the CLI. Regression: `signedInCLIWithoutLegacyKeychain`.
