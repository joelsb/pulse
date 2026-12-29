#!/usr/bin/env bash
# Draws the real account rows and AI Cost cards to a PNG, without opening the panel.
# Needs no Accessibility access. Shows the last 7 days, rows named by saved key,
# cards in the same order as the rows, three to a column.
#
# Usage: bash scripts/render-account-costs.sh <out.png> [account-costs.json]
set -euo pipefail

[ $# -ge 1 ] && [ $# -le 2 ] || { echo "usage: bash scripts/render-account-costs.sh <out.png> [account-costs.json]" >&2; exit 2; }
absolute() { case "$1" in /*) echo "$1" ;; *) echo "$PWD/$1" ;; esac; }
OUT="$(absolute "$1")"
JSON="$(absolute "${2:-$HOME/Library/Application Support/Pulse/account-costs.json}")"
[ -f "$JSON" ] || { echo "FAIL: no cost file at $JSON" >&2; exit 1; }

cd "$(dirname "$0")/.."
WORK="$(mktemp -d "${TMPDIR:-/tmp}/pulse-render-costs.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

mkdir "$WORK/src"
# PulseApp.swift holds @main, which cannot live next to main.swift.
find Sources/Pulse -name '*.swift' ! -name PulseApp.swift -exec cp {} "$WORK/src/" \;
RAIL="$WORK/src/ProviderOverviewRail.swift"
ANCHOR='private struct ProviderOverviewRow: View'
grep -q "^$ANCHOR" "$RAIL" || { echo "FAIL: source anchor is stale, not in ProviderOverviewRail.swift: $ANCHOR" >&2; exit 1; }
sed -i '' 's/^private struct ProviderOverviewRow: View/struct ProviderOverviewRow: View/' "$RAIL"
# SwiftPM generates Bundle.module; plain swiftc does not.
echo 'import Foundation; extension Bundle { static var module: Bundle { .main } }' > "$WORK/src/BundleModule.swift"
cp scripts/render-account-costs.swift "$WORK/src/main.swift"

# The binary's name is its defaults domain, so it must never be de.byte.pulse.
BIN="$WORK/pulse-render-account-costs"
if ! swiftc -swift-version 6 -o "$BIN" "$WORK"/src/*.swift 2>"$WORK/build.log"; then
  echo "FAIL: build failed" >&2
  grep -m5 "error:" "$WORK/build.log" >&2 || cat "$WORK/build.log" >&2
  exit 1
fi
"$BIN" "$OUT" "$JSON"
