#!/usr/bin/env bash
# Verifies PanelChromeView and PanelController do not trigger reentrant
# NSHostingView layout or Auto Layout constraint cycles during rapid account
# switching.
#
# WHY THIS EXISTS: On macOS 26, PanelChromeView left NSHostingView.sizingOptions
# at its default (.standardBounds) while PanelController called panel.setFrame
# synchronously from SwiftUI's .onGeometryChange. Switching between accounts
# with different detail heights triggered reentrant NSHostingView layout faults
# and an NSDisplayCycle constraint-update loop ending in SIGABRT
# (NSGenericException: "The window has been marked as needing another Update
# Constraints in Window pass, but it has already had more Update Constraints in
# Window passes than there are views in the window.").
#
# Usage: bash scripts/verify-panel-layout-stability.sh
set -euo pipefail

cd "$(dirname "$0")/.."
REPO="$PWD"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/pulse-panel-stability.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# 1. Static check on PanelController.swift: hostingView.sizingOptions must be []
#    and geometry callbacks must not call position() synchronously.
python3 - "$REPO/Sources/Pulse/App/PanelController.swift" <<'PY'
import re, sys

path = sys.argv[1]
text = open(path).read()

if "hostingView.sizingOptions = []" not in text:
    sys.exit("FAIL: PanelChromeView must set hostingView.sizingOptions = [] so Auto Layout does not fight panel.setFrame")

# Verify contentHeightChanged / contentWidthChanged do not call position() directly
for fn in ("contentHeightChanged", "contentWidthChanged"):
    m = re.search(rf"private func {fn}\([^)]*\)\s*\{{([^}}]*)\}}", text, re.S)
    if not m:
        sys.exit(f"FAIL: missing {fn} in PanelController.swift")
    body = m.group(1)
    if re.search(r"\bposition\(\)", body):
        sys.exit(f"FAIL: {fn} calls position() synchronously inside SwiftUI geometry callback")

print("OK: PanelController static checks passed")
PY

# 2. Runtime check: compile PanelChromeView + PulsePanel from PanelController.swift
#    (via a small Swift harness) and verify sizingOptions == [] and zero
#    reentrant layout faults across 40 rapid tall/short switches.
# Extract PulsePanel and PanelChromeView directly from PanelController.swift so
# we test the real production classes without dragging in AppEnvironment.
python3 - "$REPO/Sources/Pulse/App/PanelController.swift" "$WORK/PanelClasses.swift" <<'PY'
import sys
src = open(sys.argv[1]).read()
marker = "\n@MainActor\nfinal class PanelController:"
idx = src.find(marker)
if idx == -1:
    sys.exit("FAIL: could not locate PanelController boundary")
chunk = src[:idx]
# Replace the single reference to PanelController in cancelOperation so it compiles standalone
chunk = chunk.replace("(delegate as? PanelController)?.hide()", "")
open(sys.argv[2], "w").write(chunk)
PY

cat <<'SWIFT' > "$WORK/main.swift"
import AppKit
import SwiftUI

@MainActor
@Observable
final class SwitchModel {
    var selected: Int = 0
}

struct StressView: View {
    let model: SwitchModel
    let onHeightChange: (CGFloat) -> Void
    @State private var cardsHeight: CGFloat = 300
    @State private var railHeight: CGFloat = 300

    var body: some View {
        let areaHeight = min(max(railHeight, cardsHeight), 700)
        ZStack(alignment: .top) {
            VStack(spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(0..<10, id: \.self) { idx in
                                Text("Account \(idx)").frame(width: 180, height: 60)
                            }
                        }
                        .onGeometryChange(for: CGFloat.self, of: \.size.height) { h in
                            railHeight = h
                        }
                    }
                    .frame(width: 200, height: areaHeight)
                    .animation(nil, value: areaHeight)

                    ScrollView {
                        VStack(spacing: 8) {
                            let count = model.selected % 2 == 0 ? 18 : 2
                            ForEach(0..<count, id: \.self) { i in
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color.blue.opacity(0.2))
                                    .frame(height: 44)
                                    .overlay(Text("Card \(model.selected)-\(i)"))
                            }
                        }
                        .onGeometryChange(for: CGFloat.self, of: \.size.height) { h in
                            cardsHeight = h + 32
                        }
                        .id(model.selected)
                        .transition(.asymmetric(
                            insertion: .offset(x: 12).combined(with: .opacity),
                            removal: .offset(x: -8).combined(with: .opacity)
                        ))
                    }
                    .frame(width: 340, height: areaHeight)
                    .animation(nil, value: areaHeight)
                }
                Text("Footer").frame(height: 120)
            }
            .padding(12)
            .frame(width: 600)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { h in
                onHeightChange(h)
            }
        }
    }
}

@MainActor
final class HarnessApp: NSObject, NSApplicationDelegate {
    var panel: PulsePanel!
    let model = SwitchModel()
    var contentHeight: CGFloat = 560
    var needsPosition = false
    var switches = 0
    var timer: Timer?

    private static func findHostingView(in view: NSView) -> NSHostingView<StressView>? {
        if let h = view as? NSHostingView<StressView> { return h }
        for sub in view.subviews {
            if let found = findHostingView(in: sub) { return found }
        }
        return nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let p = PulsePanel(contentRect: NSRect(x: 200, y: 200, width: 600, height: 560))
        self.panel = p

        let root = StressView(model: model) { [weak self] h in
            guard let self, abs(h - self.contentHeight) > 0.5 else { return }
            self.contentHeight = h
            guard !self.needsPosition else { return }
            self.needsPosition = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.needsPosition = false
                let target = NSRect(x: 200, y: 200, width: 600, height: min(self.contentHeight, 760))
                if abs(self.panel.frame.height - target.height) > 0.5 {
                    self.panel.setFrame(target, display: true)
                    self.panel.invalidateShadow()
                }
            }
        }

        let chrome = PanelChromeView(rootView: root)
        guard let hosting = Self.findHostingView(in: chrome) else {
            fputs("FAIL: NSHostingView not found inside PanelChromeView\n", stderr)
            exit(1)
        }
        guard hosting.sizingOptions == [] else {
            fputs("FAIL: PanelChromeView hostingView.sizingOptions is \(hosting.sizingOptions), expected []\n", stderr)
            exit(1)
        }

        p.contentView = chrome
        p.makeKeyAndOrderFront(nil)

        self.timer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.switches += 1
                withAnimation(.easeInOut(duration: 0.16)) {
                    self.model.selected = self.switches
                }
                if self.switches >= 40 {
                    self.timer?.invalidate()
                    print("ALL PASS: 40 switches, sizingOptions=[]")
                    NSApp.terminate(nil)
                }
            }
        }
    }
}

@main
struct Main {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = HarnessApp()
        app.delegate = delegate
        app.run()
    }
}
SWIFT

swiftc -swift-version 6 -parse-as-library \
  "$REPO/Sources/Pulse/UI/DesignSystem/DesignSystem.swift" \
  "$REPO/Sources/Pulse/Core/Models/ProviderID.swift" \
  "$REPO/Sources/Pulse/Core/Models/Pace.swift" \
  "$WORK/PanelClasses.swift" \
  "$WORK/main.swift" \
  -o "$WORK/panel_stability_harness"

START_TS="$(date -u '+%Y-%m-%d %H:%M:%S')"
OUT="$("$WORK/panel_stability_harness" 2>&1)"
echo "$OUT"
grep -q "^ALL PASS" <<<"$OUT" || { echo "FAIL: harness did not pass"; exit 1; }

# Verify unified log recorded zero reentrant NSHostingView faults for this run
sleep 0.5
FAULTS="$(log show --predicate 'process == "panel_stability_harness" AND (eventMessage CONTAINS "reentrantly" OR eventMessage CONTAINS "_NSDetectedLayoutRecursion")' --start "$START_TS" --style compact 2>/dev/null | grep -E "reentrantly|_NSDetectedLayoutRecursion" || true)"
if [ -n "$FAULTS" ]; then
    echo "FAIL: reentrant layout fault observed:"
    echo "$FAULTS"
    exit 1
fi

echo "OK: panel layout stability verified (zero reentrant faults)"
