#!/usr/bin/env bash
# Checks scripts/render-account-costs.sh on a made-up fixture, never on the real costs.
# Usage: bash scripts/verify-render-account-costs.sh
set -euo pipefail
cd "$(dirname "$0")/.."
WORK="$(mktemp -d "${TMPDIR:-/tmp}/pulse-verify-render.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $1"; cat "$WORK/log"; exit 1; }

DAY="$(date -u +%Y-%m-%d)" NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
cat > "$WORK/costs.json" <<JSON
{"machines": {"fixture": {"readAt": "$NOW", "days": {"$DAY": {
  "anthropic": {"memory": 1, "subagent": 2, "main": 3.5},
  "openai-codex": {"memory": 0, "subagent": 4, "main": 5},
  "antigravity": {"main": 7}}}}}}
JSON

echo "- draws a PNG from the fixture"
bash scripts/render-account-costs.sh "$WORK/out.png" "$WORK/costs.json" >"$WORK/log" 2>&1 || fail "render exited non-zero"
[ -s "$WORK/out.png" ] || fail "no PNG written"
[ "$(head -c 8 "$WORK/out.png" | xxd -p)" = 89504e470d0a1a0a ] || fail "output is not a PNG"
for line in 'anthropic $6.50' 'openai-codex $9.00' 'antigravity $7.00'; do
  grep -qxF -- "$line" "$WORK/log" || fail "missing line: $line"
done
[ -z "${KEEP_PNG:-}" ] || cp "$WORK/out.png" "$KEEP_PNG"

refuses() { # label, expected message, script, JSON
  echo "- $1"
  if bash "$3" "$WORK/refused.png" "$4" >"$WORK/log" 2>&1; then fail "exited 0"; fi
  grep -qF -- "$2" "$WORK/log" || fail "missing message: $2"
  [ ! -e "$WORK/refused.png" ] || fail "wrote a PNG anyway"
}

refuses "missing JSON" "FAIL: no cost file at $WORK/none.json" scripts/render-account-costs.sh "$WORK/none.json"

echo '{"machines": ' > "$WORK/broken.json"
refuses "broken JSON" "FAIL: cannot read costs in $WORK/broken.json" scripts/render-account-costs.sh "$WORK/broken.json"

echo '{"machines": {}}' > "$WORK/empty.json"
refuses "JSON without accounts" "FAIL: no known account in $WORK/empty.json" scripts/render-account-costs.sh "$WORK/empty.json"

mkdir "$WORK/repo"
cp -R Sources scripts "$WORK/repo/"
sed -i '' 's/struct ProviderOverviewRow: View/struct RenamedRow: View/' "$WORK/repo/Sources/Pulse/UI/Panel/ProviderOverviewRail.swift"
refuses "stale source anchor" "FAIL: source anchor is stale" "$WORK/repo/scripts/render-account-costs.sh" "$WORK/costs.json"

echo "ALL PASS"
