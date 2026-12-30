import SwiftUI

/// Fixed, full-width docked bottom tab bar flush with the bottom safe area.
/// Replaces the iOS 26/27 floating Liquid Glass TabView pill so content never leaks behind or underneath.
public struct AppBottomTabBar: View {
    @Binding public var selectedTab: AppTab
    public let unreadChatCount: Int

    public init(selectedTab: Binding<AppTab>, unreadChatCount: Int) {
        self._selectedTab = selectedTab
        self.unreadChatCount = unreadChatCount
    }

    public var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(AppTheme.divider)
                .frame(height: 0.5)

            HStack(spacing: 0) {
                ForEach(AppTab.allCases) { tab in
                    let isSelected = selectedTab == tab
                    Button(action: {
                        if selectedTab != tab {
                            AppTheme.lightHaptic()
                            selectedTab = tab
                        }
                    }) {
                        VStack(spacing: 3) {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: isSelected ? tab.activeIcon : tab.icon)
                                    .font(.system(size: 20, weight: isSelected ? .semibold : .regular))
                                    .frame(width: 34, height: 26)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(isSelected ? AppTheme.brandSoft : Color.clear)
                                    )

                                if tab == .chat && unreadChatCount > 0 {
                                    Text(unreadChatCount > 99 ? "99+" : "\(unreadChatCount)")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 4.5)
                                        .frame(minWidth: 16, minHeight: 16)
                                        .background(Capsule().fill(AppTheme.dangerRed))
                                        .overlay(Capsule().stroke(AppTheme.chromeSurface, lineWidth: 1.5))
                                        .offset(x: 9, y: -4)
                                }
                            }

                            Text(tab.title)
                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .foregroundColor(isSelected ? AppTheme.brand : Color(.secondaryLabel))
                        .frame(maxWidth: .infinity)
                        .frame(height: AppTheme.bottomBarHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tab.title)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 6)
            .background(AppTheme.chromeSurface.ignoresSafeArea(edges: .bottom))
        }
    }
}
