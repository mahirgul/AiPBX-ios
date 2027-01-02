import SwiftUI

public struct SettingsTabView: View {
    @EnvironmentObject private var appState: AppState

    @State private var dndEnabled: Bool = false
    @State private var callForwardAlways: String = ""
    @State private var callForwardBusy: String = ""
    @State private var callForwardNoAnswer: String = ""
    @State private var noAnswerTimeout: Int = 20
    @State private var isSavingFeatures: Bool = false
    @State private var saveStatusText: String? = nil
    @State private var showLogoutAlert: Bool = false
    @FocusState private var isForwardInputFocused: Bool

    public let canShowAgentSection: Bool
    public let onOpenRoute: (AppRoute) -> Void
    public let onStatusTap: () -> Void

    public init(
        canShowAgentSection: Bool = false,
        onOpenRoute: @escaping (AppRoute) -> Void = { _ in },
        onStatusTap: @escaping () -> Void = {}
    ) {
        self.canShowAgentSection = canShowAgentSection
        self.onOpenRoute = onOpenRoute
        self.onStatusTap = onStatusTap
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    public var body: some View {
        VStack(spacing: 0) {
            AppTopBar(title: L("PBX"), onStatusTap: onStatusTap) {
                TopBarIconButton(
                    systemName: "doc.text",
                    tint: .primary,
                    background: AppTheme.controlFill,
                    accessibilityText: L("System Logs")
                ) {
                    onOpenRoute(.logs)
                }
            }

            ScrollView {
                VStack(spacing: 16) {
                    profileCard

                    if appState.pushEnabledOnServer == false {
                        pushOffNotice
                    }

                    if canShowAgentSection {
                        agentCard
                    }

                    pbxFeaturesCard

                    preferencesAndSystemCard

                    signOutCard

                    if !appVersion.isEmpty {
                        Text("AiPBX v\(appVersion)")
                            .font(.caption2)
                            .foregroundColor(.secondary.opacity(0.7))
                            .padding(.top, 2)
                            .padding(.bottom, 8)
                    }
                }
                .padding(.horizontal, AppTheme.horizontalPadding)
                .padding(.top, 14)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(AppTheme.groupedCanvas)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    if isForwardInputFocused {
                        Spacer()
                        Button(L("OK")) {
                            isForwardInputFocused = false
                        }
                        .font(.subheadline.weight(.semibold))
                    }
                }
            }
        }
        .background(AppTheme.groupedCanvas)
        .onAppear {
            loadCurrentFeatures()
        }
        .onChange(of: appState.features?.dndEnabled) { _ in
            loadCurrentFeatures()
        }
        .onChange(of: appState.features?.callForwardNumber) { _ in
            loadCurrentFeatures()
        }
        .alert(isPresented: $showLogoutAlert) {
            Alert(
                title: Text(L("Sign Out")),
                message: Text(L("You will be signed out. Continue?")),
                primaryButton: .destructive(Text(L("Sign out"))) {
                    appState.logout()
                },
                secondaryButton: .cancel(Text(L("Cancel")))
            )
        }
    }

    // MARK: - Cards

    private var pushOffNotice: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "bell.slash.fill")
                .foregroundColor(AppTheme.warningAmber)
                .accessibilityHidden(true)
            Text(L("Push notifications are off on the PBX. Calls will not ring while the app is closed. Ask your administrator to enable them."))
                .font(.footnote)
                .foregroundColor(.primary)
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(AppTheme.warningAmberSoft, in: RoundedRectangle(cornerRadius: 14))
    }

    private var profileCard: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                ZStack(alignment: .bottomTrailing) {
                    AvatarView(name: appState.userProfile?.displayName ?? L("User"), size: 54)
                    Circle()
                        .fill(AppTheme.statusColor(for: appState.connectionStatus))
                        .frame(width: 14, height: 14)
                        .overlay(Circle().stroke(AppTheme.cardSurface, lineWidth: 2.5))
                        .offset(x: 1, y: 1)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(appState.userProfile?.displayName ?? L("Unknown"))
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text(L("Extension: %@", appState.userProfile?.extensionNumber ?? "-"))
                            .font(.footnote.monospacedDigit())
                            .foregroundColor(.secondary)

                        if let role = appState.userProfile?.role, !role.isEmpty {
                            RoleBadgeView(role: role)
                        }
                    }

                    Text(appState.baseUrl)
                        .font(.caption2)
                        .foregroundColor(.secondary.opacity(0.85))
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }

            Divider()

            HStack(spacing: 10) {
                statusPill(
                    title: L("SIP Status"),
                    value: appState.connectionStatus.localizedText,
                    dotColor: AppTheme.statusColor(for: appState.connectionStatus),
                    isGood: appState.connectionStatus == .connected
                )

                let chatOk = ChatWebSocketManager.shared.isConnected
                statusPill(
                    title: L("Chat Service"),
                    value: chatOk ? L("Connected") : L("Not Connected"),
                    dotColor: chatOk ? AppTheme.callGreen : Color.secondary.opacity(0.45),
                    isGood: chatOk
                )
            }
        }
        .padding(14)
        .background(cardBackground)
    }

    private func statusPill(title: String, value: String, dotColor: Color, isGood: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)

            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                Text(value)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(isGood ? AppTheme.callGreen : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AppTheme.controlFill)
        )
    }

    private var agentCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel(L("Call Center Agent"))

            Button(action: {
                AppTheme.lightHaptic()
                onOpenRoute(.agent)
            }) {
                HStack(spacing: 12) {
                    iconBadge(systemName: "headphones", fg: AppTheme.brand, bg: AppTheme.brandSoft)

                    Text(L("Agent"))
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(.primary)

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.secondary.opacity(0.6))
                }
                .padding(14)
                .background(cardBackground)
            }
            .buttonStyle(.plain)
        }
    }

    private var pbxFeaturesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel(L("PBX Features"))

            VStack(spacing: 0) {
                // DND Row
                HStack(spacing: 12) {
                    iconBadge(
                        systemName: "moon.fill",
                        fg: dndEnabled ? AppTheme.warningAmber : .secondary,
                        bg: dndEnabled ? AppTheme.warningAmberSoft : AppTheme.controlFill
                    )

                    Toggle(L("Do Not Disturb (DND)"), isOn: $dndEnabled)
                        .font(.system(size: 15, weight: .medium))
                        .tint(AppTheme.warningAmber)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                Divider().padding(.leading, 14)

                // Call Forwarding Inputs
                VStack(spacing: 12) {
                    forwardField(title: L("Always Forward"), text: $callForwardAlways)
                    forwardField(title: L("Forward When Busy"), text: $callForwardBusy)
                    forwardField(title: L("Forward When Unanswered"), text: $callForwardNoAnswer)
                }
                .padding(14)

                Divider().padding(.leading, 14)

                // Ring Time Row
                HStack {
                    Text(L("Ring Time"))
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(.primary)

                    Spacer()

                    Picker(L("Ring Time"), selection: $noAnswerTimeout) {
                        Text(L("10 seconds")).tag(10)
                        Text(L("15 seconds")).tag(15)
                        Text(L("20 seconds")).tag(20)
                        Text(L("30 seconds")).tag(30)
                        Text(L("45 seconds")).tag(45)
                    }
                    .pickerStyle(.menu)
                    .tint(AppTheme.brand)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Divider().padding(.leading, 14)

                // Save Button
                VStack(spacing: 8) {
                    Button(action: saveFeatures) {
                        HStack(spacing: 8) {
                            if isSavingFeatures {
                                ProgressView()
                                    .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                    .scaleEffect(0.85)
                            }
                            Text(L("Save Settings"))
                                .font(.system(size: 15, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(AppTheme.brand)
                        .foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(isSavingFeatures)

                    if let status = saveStatusText {
                        Text(status)
                            .font(.caption.weight(.medium))
                            .foregroundColor(AppTheme.callGreen)
                    }
                }
                .padding(14)
            }
            .background(cardBackground)
        }
    }

    private func forwardField(title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundColor(.secondary)

            TextField(L("Extension or Number"), text: text)
                .font(.system(size: 14.5).monospacedDigit())
                .keyboardType(.phonePad)
                .focused($isForwardInputFocused)
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(AppTheme.controlFill)
                )
        }
    }

    private var preferencesAndSystemCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel(L("System & Diagnostics"))

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    iconBadge(systemName: "globe", fg: AppTheme.brand, bg: AppTheme.brandSoft)

                    Text(L("Language"))
                        .font(.system(size: 15, weight: .medium))

                    Spacer()

                    Picker(L("Language"), selection: Binding(
                        get: { AppLanguage.shared.code },
                        set: { AppLanguage.shared.set($0) }
                    )) {
                        ForEach(AppLanguage.supported, id: \.self) { code in
                            Text(AppLanguage.names[code] ?? code).tag(code)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(AppTheme.brand)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Divider().padding(.leading, 56)

                Button(action: {
                    AppTheme.lightHaptic()
                    onOpenRoute(.logs)
                }) {
                    HStack(spacing: 12) {
                        iconBadge(systemName: "text.alignleft", fg: .secondary, bg: AppTheme.controlFill)

                        Text(L("System Logs"))
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(.primary)

                        Spacer()

                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.secondary.opacity(0.6))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .background(cardBackground)
        }
    }

    private var signOutCard: some View {
        Button(action: { showLogoutAlert = true }) {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.portrait.and.arrow.right")
                    .font(.system(size: 15, weight: .semibold))
                Text(L("Sign Out"))
                    .font(.system(size: 15, weight: .semibold))
            }
            .foregroundColor(AppTheme.dangerRed)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(cardBackground)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Helpers

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundColor(.secondary)
            .padding(.horizontal, 4)
    }

    private func iconBadge(systemName: String, fg: Color, bg: Color) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(fg)
            .frame(width: 30, height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(bg))
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
            .fill(AppTheme.cardSurface)
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                    .stroke(AppTheme.cardBorder, lineWidth: 0.5)
            )
            .shadow(color: AppTheme.cardShadow, radius: 4, y: 1.5)
    }

    private func loadCurrentFeatures() {
        if let f = appState.features {
            self.dndEnabled = f.dndEnabled
            self.callForwardAlways = f.callForwardNumber ?? ""
            self.callForwardBusy = f.cfBusyNumber ?? ""
            self.callForwardNoAnswer = f.cfNoAnswerNumber ?? ""
            self.noAnswerTimeout = f.cfNoAnswerTimeout ?? 20
        }
    }

    private func saveFeatures() {
        guard var current = appState.features else { return }
        isSavingFeatures = true
        saveStatusText = nil

        current.dndEnabled = dndEnabled
        current.callForwardNumber = callForwardAlways.isEmpty ? nil : callForwardAlways
        current.cfBusyNumber = callForwardBusy.isEmpty ? nil : callForwardBusy
        current.cfNoAnswerNumber = callForwardNoAnswer.isEmpty ? nil : callForwardNoAnswer
        current.cfNoAnswerTimeout = noAnswerTimeout

        Task {
            await appState.updateFeatures(current)
            await MainActor.run {
                self.isSavingFeatures = false
                self.saveStatusText = L("✓ Settings saved")
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                    self.saveStatusText = nil
                }
            }
        }
    }
}
