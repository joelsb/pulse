import SwiftUI

/// Capsule segmented control with a matched-geometry pill behind the active
/// provider. Inactive labels brighten on hover; the pill is reserved for
/// selection.
struct ProviderTabBar: View {
    let providers: [ProviderID]
    let names: (ProviderID) -> String
    @Binding var selection: ProviderID

    @Namespace private var pillNamespace
    @State private var hovered: ProviderID?

    var body: some View {
        let badges = ProviderBrandBadge.accountBadges(for: providers)
        HStack(spacing: 0) {
            ForEach(providers) { provider in
                segment(for: provider, accountNumber: badges[provider])
            }
        }
        .padding(2)
        .background(
            Capsule().fill(PulseColor.trackFill)
        )
        .frame(height: Layout.tabBarHeight)
    }

    private func segment(for provider: ProviderID, accountNumber: Int?) -> some View {
        let isActive = provider == selection
        return Button {
            withAnimation(Motion.tabPill) { selection = provider }
        } label: {
            HStack(spacing: 5) {
                ProviderBrandLogoView(id: provider, accountNumber: accountNumber, size: 12)
                    .opacity(isActive ? 1 : 0.65)
                Text(names(provider))
                    .font(Typo.tabLabel)
                    .foregroundStyle(
                        isActive || hovered == provider ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)
                    )
            }
            .frame(maxWidth: .infinity)
            .frame(height: Layout.tabBarHeight - 4)
            .background {
                if isActive {
                    Capsule()
                        .fill(PulseColor.pillFill)
                        .matchedGeometryEffect(id: "tab-pill", in: pillNamespace)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering in
            withAnimation(Motion.hover) { hovered = hovering ? provider : nil }
        }
    }
}
