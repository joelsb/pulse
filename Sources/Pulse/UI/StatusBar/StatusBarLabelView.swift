import SwiftUI

/// Fixed slot geometry for compact menu-bar split-shard gauges so hit-testing
/// hovered account icons in `StatusItemController` needs zero layout feedback.
enum StatusBarGaugeLayout {
    static let itemSize: CGFloat = 22
    static let itemSpacing: CGFloat = 5
    static let horizontalPadding: CGFloat = 5

    // Compact gauge geometry (6 o'clock account badge sits in the arc gap).
    static let arcRadius: CGFloat = 9.4
    static let arcLineWidth: CGFloat = 2.15
    /// Degrees each side of 6 o'clock left free so arcs end above the badge.
    static let badgeArcGapDegrees: Double = 52
    static let badgeOffsetY: CGFloat = 7.5
    static let badgeDiameter: CGFloat = 10
    static let badgeFontSize: CGFloat = 8.5

    /// Capital first letter of the account's name ("elara" -> "E"); a raw id
    /// like "claudeAccount.elara" uses the part after the dot.
    static func badgeInitial(name: String) -> String? {
        let tail = name.split(separator: ".").last.map(String.init) ?? name
        return tail.first.map { String($0).uppercased() }
    }

    static func hoveredIndex(atX x: CGFloat, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let stride = itemSize + itemSpacing
        let relative = x - horizontalPadding
        guard relative >= 0 else { return nil }
        let index = Int(relative / stride)
        guard index >= 0, index < count else { return nil }
        let offsetInSlot = relative - CGFloat(index) * stride
        guard offsetInSlot <= itemSize + itemSpacing * 0.5 else { return nil }
        return index
    }

    static func itemCenterX(at index: Int) -> CGFloat {
        horizontalPadding + CGFloat(index) * (itemSize + itemSpacing) + itemSize * 0.5
    }

    static func fillFraction(utilization: Double, direction: SettingsStore.GaugeDirection) -> Double {
        let displayed = direction.displayValue(utilization: utilization)
        return min(max(displayed / 100.0, 0.0), 1.0)
    }
}

/// The menu bar label: one compact 22×22 split-shard gauge per visible
/// account — left curved shard for 5-hour limit, right curved shard for weekly
/// limit, monochrome brand mark in the center, and a circled 6 o'clock `1`/`2`
/// keystone when a provider has multiple accounts.
struct StatusBarLabelView: View {
    let store: UsageStore
    let settings: SettingsStore
    let descriptors: [ProviderID: ProviderDescriptor]
    /// NSStatusItem cannot size itself from a hosted SwiftUI view — the
    /// controller sets `statusItem.length` from this measurement.
    var onWidthChange: (CGFloat) -> Void = { _ in }
    /// The name each account is shown by (Joel's own when set, JSB-112).
    var name: (ProviderID) -> String = { $0.rawValue }
    /// The status item's fallback tooltip names the shown accounts.
    var onTooltipChange: (String) -> Void = { _ in }

    /// Enabled ∩ user-allowed ∩ recently active. Dormant or unconnected
    /// providers keep their tab but never occupy menu bar width.
    private var activeProviders: [ProviderID] {
        Self.menuBarAccounts(selected: settings.visibleMenuBarProviders, store: store, showIdle: settings.showIdleAccounts)
    }

    static func tooltip(shown: [ProviderID], name: (ProviderID) -> String) -> String {
        shown.isEmpty ? "Byte Pulse — AI usage" : "Byte Pulse — " + shown.map(name).joined(separator: ", ")
    }

    /// Selected accounts (Menu icon switch on) that get a gauge. Normally only
    /// recently used ones; with "Show idle accounts" (JSB-112) also those whose
    /// last refresh succeeded with measured limits at zero use. Never an
    /// account with no data, a failed refresh or a sign-in problem: a gauge
    /// must not show a 0 nobody measured.
    static func menuBarAccounts(selected: [ProviderID], store: UsageStore, showIdle: Bool) -> [ProviderID] {
        selected.filter { id in
            let record = store.record(for: id)
            if record.isActiveRecently { return true }
            guard showIdle, let snapshot = record.snapshot,
                  record.lastError == nil, record.notConnectedStrikes == 0
            else { return false }
            return snapshot.primary != nil || snapshot.secondary != nil
        }
    }

    var body: some View {
        HStack(spacing: StatusBarGaugeLayout.itemSpacing) {
            if settings.menuBarStyle == .icon || activeProviders.isEmpty {
                Image(nsImage: PulseIcons.byteMark)
                    .renderingMode(.template)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 14, height: 14)
                    .foregroundStyle(.primary)
            } else {
                let badges = ProviderBrandBadge.accountBadges(for: activeProviders)
                let direction: SettingsStore.GaugeDirection = settings.gaugeDirection
                ForEach(activeProviders) { id in
                    ProviderCompactGaugeView(
                        id: id,
                        accountBadge: badges[id].map { StatusBarGaugeLayout.badgeInitial(name: name(id)) ?? String($0) },
                        record: store.record(for: id),
                        direction: direction
                    )
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(name(id))
                }
            }
        }
        .padding(.horizontal, StatusBarGaugeLayout.horizontalPadding)
        .fixedSize()
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width in
            onWidthChange(width)
        }
        .onChange(of: Self.tooltip(shown: settings.menuBarStyle == .icon ? [] : activeProviders, name: name), initial: true) { _, tip in
            onTooltipChange(tip)
        }
        .allowsHitTesting(false)
    }
}

/// Option B1 compact menu-bar gauge:
/// - Left curved shard = 5-Hour limit (fills bottom-to-top)
/// - Right curved shard = Weekly limit (fills bottom-to-top)
/// - Center = monochrome template brand mark
/// - 6 o'clock gap = optional account initial (E, D, P) inside a small high-contrast
///   backing circle so it stays readable over colorful photo wallpapers.
struct ProviderCompactGaugeView: View {
    let id: ProviderID
    /// Badge text (account initial); nil when the family has one account.
    let accountBadge: String?
    let record: ProviderRecord
    var direction: SettingsStore.GaugeDirection = .remaining

    @Environment(\.colorScheme) private var colorScheme

    private var fiveHourUtilization: Double? { record.snapshot?.primary?.utilization }
    private var weeklyUtilization: Double? { record.snapshot?.secondary?.utilization }

    private func arcColor(for utilization: Double?) -> Color {
        guard let utilization else { return .clear }
        if record.isStale { return PulseColor.warnStrong }
        return PulseColor.threshold(utilization: utilization)
    }

    var body: some View {
        let hasBadge = accountBadge != nil
        let isDark = colorScheme == .dark
        let trackColor = isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.15)
        let absentTrackColor = isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10)

        // Clock angles in degrees where 0° = 12 o'clock, increasing clockwise.
        // Left shard (5h) sweeps bottom-to-top clockwise; Right shard (Weekly)
        // sweeps bottom-to-top counter-clockwise.
        let gap = StatusBarGaugeLayout.badgeArcGapDegrees
        let leftStart: Double = hasBadge ? 180 + gap : 202
        let leftEnd: Double = hasBadge ? 342 : 338
        let rightStart: Double = hasBadge ? 180 - gap : 158
        let rightEnd: Double = hasBadge ? 18 : 22

        ZStack {
            Canvas { context, size in
                let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                let radius = StatusBarGaugeLayout.arcRadius
                let lineWidth = StatusBarGaugeLayout.arcLineWidth

                // Left shard (5-Hour)
                let leftTrack = shardPath(center: center, radius: radius, startDeg: leftStart, endDeg: leftEnd, clockwise: false)
                if let u = fiveHourUtilization {
                    context.stroke(leftTrack, with: .color(trackColor), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    let frac = StatusBarGaugeLayout.fillFraction(utilization: u, direction: direction)
                    if frac <= 0.005 {
                        context.stroke(
                            leftTrack,
                            with: .color(arcColor(for: u).opacity(0.55)),
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: [1.8, 2.2])
                        )
                    } else {
                        let span = leftEnd - leftStart
                        let fillEnd = leftStart + span * max(frac, 0.06)
                        let fillPath = shardPath(center: center, radius: radius, startDeg: leftStart, endDeg: fillEnd, clockwise: false)
                        context.stroke(fillPath, with: .color(arcColor(for: u)), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    }
                } else {
                    context.stroke(
                        leftTrack,
                        with: .color(absentTrackColor),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: [1.8, 2.2])
                    )
                }

                // Right shard (Weekly)
                let rightTrack = shardPath(center: center, radius: radius, startDeg: rightStart, endDeg: rightEnd, clockwise: true)
                if let u = weeklyUtilization {
                    context.stroke(rightTrack, with: .color(trackColor), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    let frac = StatusBarGaugeLayout.fillFraction(utilization: u, direction: direction)
                    if frac <= 0.005 {
                        context.stroke(
                            rightTrack,
                            with: .color(arcColor(for: u).opacity(0.55)),
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: [1.8, 2.2])
                        )
                    } else {
                        let span = rightStart - rightEnd
                        let fillEnd = rightStart - span * max(frac, 0.06)
                        let fillPath = shardPath(center: center, radius: radius, startDeg: rightStart, endDeg: fillEnd, clockwise: true)
                        context.stroke(fillPath, with: .color(arcColor(for: u)), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    }
                } else {
                    context.stroke(
                        rightTrack,
                        with: .color(absentTrackColor),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: [1.8, 2.2])
                    )
                }
            }
            .frame(width: StatusBarGaugeLayout.itemSize, height: StatusBarGaugeLayout.itemSize)

            ProviderBrandGlyph(family: ProviderBrandFamily(providerID: id))
                .fill(.primary, style: FillStyle(eoFill: true))
                .frame(width: hasBadge ? 9.5 : 10.5, height: hasBadge ? 9.5 : 10.5)
                .offset(y: hasBadge ? -2 : 0)

            if let accountBadge {
                keystoneCircleBadge(accountBadge, isDark: isDark)
            }
        }
        .frame(width: StatusBarGaugeLayout.itemSize, height: StatusBarGaugeLayout.itemSize)
        .opacity(record.isStale ? 0.72 : 1)
    }

    /// Small contrasting circle at 6 o'clock so the account number stays
    /// crisp over colorful photo wallpapers without covering either arc.
    private func keystoneCircleBadge(_ label: String, isDark: Bool) -> some View {
        let bg: Color = isDark ? Color.white.opacity(0.95) : Color.black.opacity(0.88)
        let fg: Color = isDark ? .black : .white
        let halo: Color = isDark ? Color.black.opacity(0.85) : Color.white.opacity(0.92)
        let d = StatusBarGaugeLayout.badgeDiameter
        return Text(label)
            .font(.system(size: StatusBarGaugeLayout.badgeFontSize, weight: .heavy, design: .rounded))
            .foregroundStyle(fg)
            .frame(width: d, height: d)
            .background(
                Circle()
                    .fill(bg)
                    .overlay(Circle().stroke(halo, lineWidth: 1.0))
            )
            .offset(y: StatusBarGaugeLayout.badgeOffsetY)
    }

    /// Converts clock-style degrees (0° = 12 o'clock, increasing clockwise)
    /// into a SwiftUI arc `Path`.
    private func shardPath(
        center: CGPoint,
        radius: CGFloat,
        startDeg: Double,
        endDeg: Double,
        clockwise: Bool
    ) -> Path {
        var path = Path()
        path.addArc(
            center: center,
            radius: radius,
            startAngle: .degrees(startDeg - 90),
            endAngle: .degrees(endDeg - 90),
            clockwise: clockwise
        )
        return path
    }
}

/// Compact floating hover pill rendered directly beneath the hovered menu-bar
/// account icon so exact 5h and Weekly percentages are instant on mouse-over.
struct StatusBarHoverPillView: View {
    let name: String
    let record: ProviderRecord
    let direction: SettingsStore.GaugeDirection

    private var fiveHourUtilization: Double? { record.snapshot?.primary?.utilization }
    private var weeklyUtilization: Double? { record.snapshot?.secondary?.utilization }

    private func formatted(_ utilization: Double?) -> String {
        guard let utilization else { return "––" }
        return Formatters.percent(direction.displayValue(utilization: utilization))
    }

    private func dotColor(_ utilization: Double?) -> Color {
        guard let utilization else { return Color.secondary.opacity(0.35) }
        if record.isStale { return PulseColor.warnStrong }
        return PulseColor.threshold(utilization: utilization)
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(name)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.primary)

            metric(label: "5h", utilization: fiveHourUtilization)

            Text("·")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)

            metric(label: "Weekly", utilization: weeklyUtilization)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.regularMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
                )
        )
        .fixedSize()
    }

    private func metric(label: String, utilization: Double?) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(dotColor(utilization))
                .frame(width: 5.5, height: 5.5)
            Text("\(label) \(formatted(utilization))")
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.primary)
        }
    }
}
