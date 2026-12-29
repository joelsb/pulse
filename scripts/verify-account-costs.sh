#!/usr/bin/env bash
# Runs the collector's tests, then Tests/PulseTests/AccountCostsTests.swift without Xcode: a tiny stand-in for
# the Testing module turns each #expect into a check on the real sources.
# Usage: bash scripts/verify-account-costs.sh
set -euo pipefail
cd "$(dirname "$0")/.."
WORK="$(mktemp -d "${TMPDIR:-/tmp}/pulse-account-costs.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

python3 scripts/test-account-cost.py

SERVICES=Sources/Pulse/Core/Services
cp $SERVICES/{AccountCosts,Formatters,AppPaths}.swift Sources/Pulse/Core/Models/ProviderID.swift "$WORK/"
python3 - "$WORK/main.swift" <<'PY'
import re, sys
text = open("Tests/PulseTests/AccountCostsTests.swift").read()
names = re.findall(r"@Test func (\w+)\(\)", text)
for line in ("import Testing\n", "@testable import Pulse\n", '@Suite("AccountCosts")\n'):
    assert line in text, line
    text = text.replace(line, "")
text = text.replace("@Test ", "").replace("#expect(", "expect(")
calls = "".join(f'print("- {n}"); try suite.{n}()\n' for n in names)
open(sys.argv[1], "w").write(text + f"""
nonisolated(unsafe) var failed = 0
func expect(_ ok: Bool, line: Int = #line) {{
    if !ok {{ failed += 1; print("  FAIL at line \\(line)") }}
}}
let suite = AccountCostsTests()
{calls}print(failed == 0 ? "ALL PASS ({len(names)} tests)" : "\\(failed) FAILED")
exit(failed == 0 ? 0 : 1)
""")
PY
swiftc -swift-version 6 -o "$WORK/harness" "$WORK"/*.swift
"$WORK/harness"
