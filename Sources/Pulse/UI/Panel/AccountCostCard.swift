import SwiftUI

/// "AI Cost" card: what the selected account cost in the chosen period, split
/// by Memory, Subagent and Main chat (JSB-239). The rail shows the same total.
struct AccountCostCard: View {
    let costs: AccountCosts
    let key: String

    @AppStorage(AccountCostStore.periodKey) private var period = CostPeriod.week

    var body: some View {
        let cost = costs.cost(of: key, in: period)
        CardView {
            VStack(alignment: .leading, spacing: 8) {
                CardTitleRow(systemImage: "dollarsign.circle", title: "AI Cost") { EmptyView() }

                Picker("Period", selection: $period) {
                    ForEach(CostPeriod.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                VStack(spacing: 5) {
                    row("Memory", cost.memory)
                    row("Subagent", cost.subagent)
                    row("Main chat", cost.main)
                    Divider().overlay(PulseColor.hairline.opacity(0.5))
                    row("Total", cost.total)
                        .fontWeight(.semibold)
                }

                note(cost)
            }
        }
    }

    private func row(_ label: String, _ value: Double?) -> some View {
        let text = value.map(Formatters.groupedMoney) ?? "—"
        return HStack {
            Text(label)
                .font(Typo.tableLabel)
            Spacer(minLength: 8)
            Text(text)
                .font(Typo.tableValue)
                .contentTransition(.numericText())
                .animation(Motion.numberTick, value: text)
                .accessibilityLabel(value == nil ? "not recorded" : text)
        }
        .foregroundStyle(.primary)
        .accessibilityElement(children: .combine)
    }

    private func note(_ cost: AccountCost) -> some View {
        var parts = ["List price, not a bill"]
        if period == .all { parts.append("Since 7 Nov") }
        if cost.unpriced > 0 { parts.append("\(cost.unpriced) calls have no price") }
        parts.append(costs.readNote())
        return Text(parts.joined(separator: " · "))
            .font(Typo.footer)
            .foregroundStyle(costs.lateMachines().isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(PulseColor.warnStrong))
            .fixedSize(horizontal: false, vertical: true)
    }
}
