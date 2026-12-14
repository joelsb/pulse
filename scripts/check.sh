#!/usr/bin/env bash
# check.sh - local gate: guardrail scripts, swift build, then the OAuth rotation verifiers. Exits non-zero on the first failure.
# The OAuth verifiers use the real macOS Keychain (scratch accounts), so they stay out of CI.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

python3 scripts/check-gauge-direction.py
python3 scripts/check-panel-height.py
python3 scripts/check-timeline-animation.py
python3 scripts/check-provider-wiring.py
swift build
bash scripts/verify-oauth-rotation.sh
bash scripts/verify-codex-oauth-rotation.sh
echo "check.sh: ok"
