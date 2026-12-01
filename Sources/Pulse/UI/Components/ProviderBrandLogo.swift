import SwiftUI

/// Canonical brand family for a `ProviderID` (grouping multi-account Claude
/// and Codex IDs under one brand mark and badge counter).
enum ProviderBrandFamily: String, Hashable, Sendable {
    case claude
    case codex
    case gemini
    case grok
    case cursor
    case copilot
    case other

    init(providerID: ProviderID) {
        if providerID.isClaudeAccount || providerID.isClaudeConnected {
            self = .claude
        } else if providerID.isCodexFamily {
            self = .codex
        } else if providerID.isGeminiFamily {
            self = .gemini
        } else {
            switch providerID {
            case .grok: self = .grok
            case .cursor: self = .cursor
            case .copilot: self = .copilot
            default: self = .other
            }
        }
    }
}

/// Computes floating 1-based corner account numbers for providers that have
/// more than one visible account in the same brand family. Single-account
/// families get `nil` so the logo renders clean.
enum ProviderBrandBadge {
    static func accountBadges(for orderedIDs: [ProviderID]) -> [ProviderID: Int] {
        var counts: [ProviderBrandFamily: Int] = [:]
        for id in orderedIDs {
            counts[ProviderBrandFamily(providerID: id), default: 0] += 1
        }
        var seen: [ProviderBrandFamily: Int] = [:]
        var result: [ProviderID: Int] = [:]
        for id in orderedIDs {
            let family = ProviderBrandFamily(providerID: id)
            guard (counts[family] ?? 0) > 1 else { continue }
            let next = (seen[family] ?? 0) + 1
            seen[family] = next
            result[id] = next
        }
        return result
    }
}

/// Monochrome macOS-template brand logo with an optional floating cutout
/// `1` / `2` corner badge when a provider family has multiple accounts.
struct ProviderBrandLogoView: View {
    let id: ProviderID
    var accountNumber: Int? = nil
    var size: CGFloat = 13.5

    @Environment(\.colorScheme) private var colorScheme

    private var family: ProviderBrandFamily { ProviderBrandFamily(providerID: id) }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ProviderBrandGlyph(family: family)
                .fill(.primary, style: FillStyle(eoFill: true))
                .frame(width: size, height: size)

            if let accountNumber {
                cornerBadge(accountNumber)
            }
        }
        .frame(width: size + (accountNumber == nil ? 1 : 3), height: size + 2, alignment: .center)
        .accessibilityHidden(true)
    }

    private func cornerBadge(_ number: Int) -> some View {
        let isDark = colorScheme == .dark
        let badgeSize = max(size * 0.62, 8.5)
        let fontSize = max(size * 0.48, 6.5)
        let fg: Color = isDark ? .black : .white
        let bg: Color = isDark ? Color.white.opacity(0.95) : Color.black.opacity(0.88)
        let halo: Color = isDark ? Color.black.opacity(0.9) : Color.white.opacity(0.92)
        return Text("\(number)")
            .font(.system(size: fontSize, weight: .heavy, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(fg)
            .frame(minWidth: badgeSize, minHeight: badgeSize)
            .padding(.horizontal, number > 9 ? 2 : 0)
            .background(
                Capsule()
                    .fill(bg)
                    .overlay(Capsule().stroke(halo, lineWidth: 1.15))
            )
            .offset(x: 2.5, y: 2)
    }
}

/// Crisp vector brand marks normalized to a 24×24 coordinate space.
struct ProviderBrandGlyph: Shape {
    let family: ProviderBrandFamily

    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24.0
        let sy = rect.height / 24.0
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }

        var path = Path()
        switch family {
        case .claude:
            // Anthropic A\ logomark
            // Right slanted leg "\"
            path.move(to: pt(13.83, 4.0))
            path.addLine(to: pt(16.68, 4.0))
            path.addLine(to: pt(22.0, 20.0))
            path.addLine(to: pt(19.15, 20.0))
            path.closeSubpath()
            // Left "A" outer silhouette
            path.move(to: pt(7.32, 4.0))
            path.addLine(to: pt(10.30, 4.0))
            path.addLine(to: pt(15.60, 20.0))
            path.addLine(to: pt(12.77, 20.0))
            path.addLine(to: pt(11.69, 16.57))
            path.addLine(to: pt(5.92, 16.57))
            path.addLine(to: pt(4.84, 20.0))
            path.addLine(to: pt(2.0, 20.0))
            path.closeSubpath()
            // Inner triangle cutout of "A" (even-odd fill)
            path.move(to: pt(6.72, 14.1))
            path.addLine(to: pt(10.90, 14.1))
            path.addLine(to: pt(8.80, 7.45))
            path.closeSubpath()

        case .codex:
            // OpenAI / ChatGPT 6-petal woven blossom knot
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let unit = min(rect.width, rect.height) / 24.0
            let strokeWidth = 1.95 * unit
            for i in 0..<6 {
                let angle = CGFloat(i) * (.pi / 3.0) - .pi / 2.0
                var petal = Path()
                let rx = 4.2 * unit
                let ry = 7.4 * unit
                let loopRect = CGRect(x: -rx, y: -ry - 2.6 * unit, width: rx * 2, height: ry * 1.48)
                petal.addRoundedRect(in: loopRect, cornerSize: CGSize(width: rx, height: rx))
                let stroked = petal.strokedPath(StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round))
                let transform = CGAffineTransform(translationX: center.x, y: center.y)
                    .rotated(by: angle)
                path.addPath(stroked.applying(transform))
            }

        case .gemini:
            // Official Google Antigravity arch mark (from antigravity.google, viewBox 0 0 180 180)
            func ag(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(
                    x: rect.minX + (x - 12.0) / 156.0 * rect.width,
                    y: rect.minY + (y - 12.0) / 156.0 * rect.height
                )
            }
            path.move(to: ag(144.248, 149.062))
            path.addCurve(to: ag(152.685, 140.625), control1: ag(151.748, 154.688), control2: ag(162.998, 150.938))
            path.addCurve(to: ag(89.873, 28.125), control1: ag(121.748, 110.625), control2: ag(128.310, 28.125))
            path.addCurve(to: ag(27.060, 140.625), control1: ag(51.435, 28.125), control2: ag(57.998, 110.625))
            path.addCurve(to: ag(35.498, 149.062), control1: ag(15.810, 151.875), control2: ag(27.998, 154.688))
            path.addCurve(to: ag(89.873, 94.688), control1: ag(64.560, 129.375), control2: ag(62.685, 94.688))
            path.addCurve(to: ag(144.248, 149.062), control1: ag(117.060, 94.688), control2: ag(115.185, 129.375))
            path.closeSubpath()

        case .grok:
            // xAI / Grok diagonal slash + open orbit ring
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let unit = min(rect.width, rect.height) / 24.0
            var ring = Path()
            ring.addArc(
                center: center,
                radius: 7.4 * unit,
                startAngle: .degrees(24),
                endAngle: .degrees(308),
                clockwise: false
            )
            path.addPath(ring.strokedPath(StrokeStyle(lineWidth: 2.35 * unit, lineCap: .round)))

            var slash = Path()
            slash.move(to: pt(9.2, 14.8))
            slash.addLine(to: pt(20.6, 3.4))
            path.addPath(slash.strokedPath(StrokeStyle(lineWidth: 2.55 * unit, lineCap: .round)))

        case .cursor:
            // Isometric cube
            let unit = min(rect.width, rect.height) / 24.0
            var hex = Path()
            hex.move(to: pt(12, 2.2))
            hex.addLine(to: pt(20.5, 7.1))
            hex.addLine(to: pt(20.5, 16.9))
            hex.addLine(to: pt(12, 21.8))
            hex.addLine(to: pt(3.5, 16.9))
            hex.addLine(to: pt(3.5, 7.1))
            hex.closeSubpath()
            path.addPath(hex.strokedPath(StrokeStyle(lineWidth: 2.0 * unit, lineJoin: .round)))

            var inner = Path()
            inner.move(to: pt(3.5, 7.1))
            inner.addLine(to: pt(12, 12.0))
            inner.addLine(to: pt(20.5, 7.1))
            inner.move(to: pt(12, 12.0))
            inner.addLine(to: pt(12, 21.8))
            path.addPath(inner.strokedPath(StrokeStyle(lineWidth: 1.8 * unit, lineCap: .round, lineJoin: .round)))

        case .copilot:
            // Visor silhouette with two eye cutouts (even-odd fill)
            path.addRoundedRect(
                in: CGRect(x: rect.minX + 2.5 * sx, y: rect.minY + 5.0 * sy, width: 19.0 * sx, height: 14.0 * sy),
                cornerSize: CGSize(width: 5.5 * sx, height: 5.5 * sy)
            )
            path.addEllipse(in: CGRect(x: rect.minX + 7.2 * sx, y: rect.minY + 10.2 * sy, width: 3.1 * sx, height: 3.8 * sy))
            path.addEllipse(in: CGRect(x: rect.minX + 13.7 * sx, y: rect.minY + 10.2 * sy, width: 3.1 * sx, height: 3.8 * sy))

        case .other:
            path.addEllipse(in: rect.insetBy(dx: rect.width * 0.2, dy: rect.height * 0.2))
        }
        return path
    }
}
