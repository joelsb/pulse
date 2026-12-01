#!/usr/bin/env bash
# check.sh - local gate: guardrail scripts, then swift build. Exits non-zero on the first failure.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

python3 scripts/check-gauge-direction.py
python3 scripts/check-panel-height.py
python3 scripts/check-timeline-animation.py
python3 scripts/check-provider-wiring.py
swift build
echo "check.sh: ok"
