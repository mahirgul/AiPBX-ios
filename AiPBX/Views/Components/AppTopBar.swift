import SwiftUI

/// Fixed, pinned top navigation bar shared identically across all 5 root tabs.
/// Eliminates iOS 26/27 floating Liquid Glass toolbar circles and inconsistent headers.
public struct AppTopBar<Trailing: View>: View {
    @EnvironmentObject private var appState: AppState
    public let title: String
    public let onStatusTap: () -> Void
    private let trailing: Trailing

    public init(
        title: String,
        onStatusTap: @escaping () -> Void,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.onStatusTap = onStatusTap
        self.trailing = trailing()
    }

    private var isDndOn: Bool {
        appState.features?.dndEnabled ?? false
    }

    private var dotColor: Color {
        if isDndOn {
            return AppTheme.warningAmber
        }
        return AppTheme.statusColor(for: appState.connectionStatus)
    }

    private var leadingLabel: String {
        if let ext = appState.userProfile?.extensionNumber, !ext.isEmpty {
            return ext
        }
        return appState.connectionStatus.localizedText
    }

    public var body: some View {
        VStack(spacing: 0) {
            ZStack {
                // Dead-center title independent of leading/trailing button widths
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .padding(.horizontal, 96)

                HStack(spacing: 8) {
                    // Compact Yeastar-style presence + extension pill
                    Button(action: {
                        AppTheme.lightHaptic()
                        onStatusTap()
                    }) {
                        HStack(spacing: 6) {
                            if isDndOn {
                                Image(systemName: "moon.fill")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(AppTheme.warningAmber)
                            } else {
                                Circle()
                                    .fill(dotColor)
                                    .frame(width: 8, height: 8)
                            }

                            Text(leadingLabel)
                                .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundColor(.primary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isDndOn ? AppTheme.warningAmberSoft : AppTheme.controlFill)
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(isDndOn ? AppTheme.warningAmber.opacity(0.35) : AppTheme.cardBorder, lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("Status"))

                    Spacer(minLength: 8)

                    trailing
                }
                .padding(.horizontal, AppTheme.horizontalPadding)
            }
            .frame(height: AppTheme.topBarHeight)
            .background(AppTheme.chromeSurface.ignoresSafeArea(edges: .top))

            Rectangle()
                .fill(AppTheme.divider)
                .frame(height: 0.5)
        }
    }
}

public extension AppTopBar where Trailing == EmptyView {
    init(title: String, onStatusTap: @escaping () -> Void) {
        self.init(title: title, onStatusTap: onStatusTap) {
            EmptyView()
        }
    }
}

/// Uniform flat circular icon button used inside `AppTopBar`'s trailing slot.
public struct TopBarIconButton: View {
    public let systemName: String
    public let tint: Color
    public let background: Color
    public let badgeCount: Int
    public let accessibilityText: String
    public let action: () -> Void

    public init(
        systemName: String,
        tint: Color = AppTheme.brand,
        background: Color = AppTheme.controlFill,
        badgeCount: Int = 0,
        accessibilityText: String,
        action: @escaping () -> Void
    ) {
        self.systemName = systemName
        self.tint = tint
        self.background = background
        self.badgeCount = badgeCount
        self.accessibilityText = accessibilityText
        self.action = action
    }

    public var body: some View {
        Button(action: {
            AppTheme.lightHaptic()
            action()
        }) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: systemName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(tint)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(background))
                    .overlay(Circle().stroke(AppTheme.cardBorder, lineWidth: 0.5))

                if badgeCount > 0 {
                    Text(badgeCount > 99 ? "99+" : "\(badgeCount)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 4.5)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(Capsule().fill(AppTheme.dangerRed))
                        .overlay(Capsule().stroke(AppTheme.chromeSurface, lineWidth: 1.5))
                        .offset(x: 4, y: -3)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityText)
    }
}

/// Quick status & DND sheet triggered by tapping the pinned top-bar status pill.
public struct QuickStatusSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: AppState
    @State private var isUpdatingDnd: Bool = false

    public let onOpenPbxTab: () -> Void
    public let onOpenVoicemail: () -> Void

    public init(onOpenPbxTab: @escaping () -> Void, onOpenVoicemail: @escaping () -> Void) {
        self.onOpenPbxTab = onOpenPbxTab
        self.onOpenVoicemail = onOpenVoicemail
    }

    private var dndOn: Bool {
        appState.features?.dndEnabled ?? false
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                // Profile summary card
                HStack(spacing: 14) {
                    ZStack(alignment: .bottomTrailing) {
                        AvatarView(name: appState.userProfile?.displayName ?? L("User"), size: 50)
                        Circle()
                            .fill(AppTheme.statusColor(for: appState.connectionStatus))
                            .frame(width: 13, height: 13)
                            .overlay(Circle().stroke(AppTheme.cardSurface, lineWidth: 2))
                            .offset(x: 1, y: 1)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(appState.userProfile?.displayName ?? L("Unknown"))
                            .font(.system(size: 16, weight: .semibold))
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            Text(L("Extension: %@", appState.userProfile?.extensionNumber ?? "-"))
                                .font(.caption.monospacedDigit())
                                .foregroundColor(.secondary)

                            if let role = appState.userProfile?.role, !role.isEmpty {
                                RoleBadgeView(role: role)
                            }
                        }

                        Text(appState.baseUrl)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                        .fill(AppTheme.cardSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                                .stroke(AppTheme.cardBorder, lineWidth: 0.5)
                        )
                )

                // Live status & quick DND toggle card
                VStack(spacing: 0) {
                    HStack {
                        Label(L("SIP Status"), systemImage: "phone.connection")
                            .font(.subheadline)
                        Spacer()
                        HStack(spacing: 6) {
                            Circle()
                                .fill(AppTheme.statusColor(for: appState.connectionStatus))
                                .frame(width: 8, height: 8)
                            Text(appState.connectionStatus.localizedText)
                                .font(.subheadline.weight(.medium))
                                .foregroundColor(appState.connectionStatus == .connected ? AppTheme.callGreen : .secondary)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)

                    Divider().padding(.leading, 14)

                    HStack {
                        Label(L("Chat Service"), systemImage: "bubble.left.and.bubble.right")
                            .font(.subheadline)
                        Spacer()
                        let chatConnected = ChatWebSocketManager.shared.isConnected
                        HStack(spacing: 6) {
                            Circle()
                                .fill(chatConnected ? AppTheme.callGreen : Color.secondary.opacity(0.5))
                                .frame(width: 8, height: 8)
                            Text(chatConnected ? L("Connected") : L("Not Connected"))
                                .font(.subheadline.weight(.medium))
                                .foregroundColor(chatConnected ? AppTheme.callGreen : .secondary)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)

                    if appState.features != nil {
                        Divider().padding(.leading, 14)

                        Toggle(isOn: Binding(
                            get: { dndOn },
                            set: { toggleDnd($0) }
                        )) {
                            Label(L("Do Not Disturb (DND)"), systemImage: "moon.fill")
                                .font(.subheadline)
                                .foregroundColor(dndOn ? AppTheme.warningAmber : .primary)
                        }
                        .tint(AppTheme.warningAmber)
                        .disabled(isUpdatingDnd)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                        .fill(AppTheme.cardSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                                .stroke(AppTheme.cardBorder, lineWidth: 0.5)
                        )
                )

                // Quick action buttons
                HStack(spacing: 10) {
                    Button(action: {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            onOpenVoicemail()
                        }
                    }) {
                        HStack(spacing: 6) {
                            Image(systemName: "recordingtape")
                            Text(L("Voicemail"))
                            if appState.newVoicemailCount > 0 {
                                Text("\(appState.newVoicemailCount)")
                                    .font(.caption2.bold())
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(AppTheme.dangerRed)
                                    .clipShape(Capsule())
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(AppTheme.cardSurface)
                        .foregroundColor(.primary)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(AppTheme.cardBorder, lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)

                    Button(action: {
                        dismiss()
                        onOpenPbxTab()
                    }) {
                        HStack(spacing: 6) {
                            Image(systemName: "slider.horizontal.3")
                            Text(L("PBX"))
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(AppTheme.brand)
                        .foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 0)
            }
            .padding(16)
            .background(AppTheme.groupedCanvas.ignoresSafeArea())
            .navigationTitle(L("Status"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("OK")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    private func toggleDnd(_ newValue: Bool) {
        guard var current = appState.features else { return }
        isUpdatingDnd = true
        current.dndEnabled = newValue
        Task {
            await appState.updateFeatures(current)
            await MainActor.run {
                isUpdatingDnd = false
            }
        }
    }
}
