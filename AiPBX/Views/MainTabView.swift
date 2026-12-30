import SwiftUI
import UIKit

public struct MainTabView: View {
    @EnvironmentObject private var appState: AppState
    @State private var selectedTab: AppTab = .keypad
    @State private var navPath: [AppRoute] = []
    @State private var canShowAgentTab: Bool = false
    @State private var showQuickStatusSheet: Bool = false
    @State private var isKeyboardVisible: Bool = false

    public init() {}

    private var totalUnreadMessages: Int {
        appState.conversations.reduce(0) { $0 + $1.unreadCount } + appState.externalTotalUnread
    }

    public var body: some View {
        NavigationStack(path: $navPath) {
            VStack(spacing: 0) {
                ZStack {
                    DialerTabView(
                        onOpenRoute: { push($0) },
                        onStatusTap: { showQuickStatusSheet = true }
                    )
                    .opacity(selectedTab == .keypad ? 1 : 0)
                    .allowsHitTesting(selectedTab == .keypad)
                    .accessibilityHidden(selectedTab != .keypad)

                    CallHistoryTabView(
                        onStatusTap: { showQuickStatusSheet = true }
                    )
                    .opacity(selectedTab == .history ? 1 : 0)
                    .allowsHitTesting(selectedTab == .history)
                    .accessibilityHidden(selectedTab != .history)

                    ContactsTabView(
                        onOpenRoute: { push($0) },
                        onStatusTap: { showQuickStatusSheet = true }
                    )
                    .opacity(selectedTab == .contacts ? 1 : 0)
                    .allowsHitTesting(selectedTab == .contacts)
                    .accessibilityHidden(selectedTab != .contacts)

                    ChatTabView(
                        onOpenRoute: { push($0) },
                        onStatusTap: { showQuickStatusSheet = true }
                    )
                    .opacity(selectedTab == .chat ? 1 : 0)
                    .allowsHitTesting(selectedTab == .chat)
                    .accessibilityHidden(selectedTab != .chat)

                    SettingsTabView(
                        canShowAgentSection: canShowAgentTab,
                        onOpenRoute: { push($0) },
                        onStatusTap: { showQuickStatusSheet = true }
                    )
                    .opacity(selectedTab == .pbx ? 1 : 0)
                    .allowsHitTesting(selectedTab == .pbx)
                    .accessibilityHidden(selectedTab != .pbx)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !isKeyboardVisible {
                    AppBottomTabBar(
                        selectedTab: $selectedTab,
                        unreadChatCount: totalUnreadMessages
                    )
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: AppRoute.self) { route in
                switch route {
                case .voicemail:
                    VoicemailView()
                        .toolbar(.visible, for: .navigationBar)
                case .chatRoom(let conversation):
                    ChatRoomView(conversation: conversation, onOpenRoute: { push($0) })
                        .id(conversation.id)
                        .toolbar(.visible, for: .navigationBar)
                case .externalThread(let channel, let threadId, let initialThread):
                    ExternalThreadView(channelSlug: channel, threadId: threadId, initialThread: initialThread)
                        .id("\(channel):\(threadId)")
                        .toolbar(.visible, for: .navigationBar)
                case .agent:
                    AgentTabView(embedded: true)
                        .toolbar(.visible, for: .navigationBar)
                case .logs:
                    LogViewerView()
                        .toolbar(.visible, for: .navigationBar)
                }
            }
        }
        .tint(AppTheme.brand)
        .onChange(of: selectedTab) { _ in
            dismissKeyboard()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            if !isKeyboardVisible {
                isKeyboardVisible = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            if isKeyboardVisible {
                isKeyboardVisible = false
            }
        }
        .onAppear {
            if let pending = appState.pendingNotificationTarget {
                consumeNotificationTarget(pending)
            }
            guard let token = appState.token, !appState.baseUrl.isEmpty else { return }
            Task {
                if let res = try? await ApiClient.shared.getAgentStatus(baseUrl: appState.baseUrl, token: token) {
                    let allowed = res.canOperate || res.queues.contains(where: { $0.assigned || $0.inQueue })
                    await MainActor.run {
                        self.canShowAgentTab = allowed
                    }
                }
            }
        }
        .onChange(of: appState.pendingNotificationTarget) { target in
            if let target {
                consumeNotificationTarget(target)
            }
        }
        .onChange(of: totalUnreadMessages + appState.newVoicemailCount) { total in
            ChatNotifications.shared.updateBadgeCount(total)
        }
        .sheet(isPresented: $showQuickStatusSheet) {
            QuickStatusSheet(
                onOpenPbxTab: {
                    selectedTab = .pbx
                },
                onOpenVoicemail: {
                    push(.voicemail)
                }
            )
            .environmentObject(appState)
        }
        .fullScreenCover(isPresented: $appState.isCallSheetPresented) {
            ActiveCallView()
                .environmentObject(appState)
        }
    }

    private func push(_ route: AppRoute) {
        dismissKeyboard()
        navPath.append(route)
    }

    private func consumeNotificationTarget(_ target: ChatNotifications.NotificationTarget) {
        appState.pendingNotificationTarget = nil
        dismissKeyboard()
        switch target {
        case .voicemail:
            selectedTab = .keypad
            navPath = [.voicemail]
        case .externalThread(let channel, let threadId):
            selectedTab = .chat
            let match = appState.externalThreads.first(where: {
                AppState.canonicalExternalThreadKey(channel: $0.channel, threadId: $0.threadId)
                    == AppState.canonicalExternalThreadKey(channel: channel, threadId: threadId)
            })
            navPath = [.externalThread(channel: channel, threadId: threadId, initialThread: match)]
        case .chat(let convId):
            selectedTab = .chat
            if let conv = appState.conversations.first(where: { $0.id == convId }) {
                navPath = [.chatRoom(conv)]
            } else {
                Task { @MainActor in
                    await appState.refreshConversations()
                    if let conv = appState.conversations.first(where: { $0.id == convId }) {
                        navPath = [.chatRoom(conv)]
                    }
                }
            }
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

public struct AgentTabView: View {
    @EnvironmentObject private var appState: AppState

    @State private var agentStatus: AgentStatusResponse? = nil
    @State private var isLoading: Bool = false
    @State private var isUpdating: Bool = false
    @State private var showBreakPicker: Bool = false
    @State private var statusMessage: String? = nil

    public let embedded: Bool

    public init(embedded: Bool = false) {
        self.embedded = embedded
    }

    public var body: some View {
        if embedded {
            agentForm
        } else {
            NavigationStack {
                agentForm
            }
        }
    }

    private var agentForm: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let agent = agentStatus {
                    let visibleQueues = agent.queues.filter { $0.assigned || $0.inQueue }

                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Call Center Agent"))
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 4)

                        AppCardSurface {
                            VStack(spacing: 14) {
                                HStack {
                                    Text(L("Status"))
                                        .font(.system(size: 15, weight: .medium))
                                    Spacer()
                                    if agent.isPaused {
                                        Text(L("Paused (%@)", agent.pauseReason ?? "Break"))
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(AppTheme.warningAmber)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 4)
                                            .background(Capsule().fill(AppTheme.warningAmberSoft))
                                    } else if agent.isLoggedIn {
                                        Text(L("Ready"))
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(AppTheme.callGreen)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 4)
                                            .background(Capsule().fill(AppTheme.callGreenSoft))
                                    } else {
                                        Text(L("Logged out"))
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(.secondary)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 4)
                                            .background(Capsule().fill(AppTheme.controlFill))
                                    }
                                }

                                if agent.canOperate {
                                    HStack(spacing: 10) {
                                        Button(action: { runAction(agent.isLoggedIn ? "logout" : "login") }) {
                                            Text(agent.isLoggedIn ? L("Logout Queues") : L("Login Queues"))
                                                .font(.system(size: 14, weight: .semibold))
                                                .frame(maxWidth: .infinity)
                                                .frame(height: 42)
                                                .background(AppTheme.controlFill)
                                                .foregroundColor(.primary)
                                                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                                        .stroke(AppTheme.cardBorder, lineWidth: 0.5)
                                                )
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(isUpdating)

                                        Button(action: {
                                            if agent.isPaused {
                                                runAction("unpause")
                                            } else {
                                                showBreakPicker = true
                                            }
                                        }) {
                                            Text(agent.isPaused ? L("Resume") : L("Take Break"))
                                                .font(.system(size: 14, weight: .semibold))
                                                .frame(maxWidth: .infinity)
                                                .frame(height: 42)
                                                .background(AppTheme.brand)
                                                .foregroundColor(.white)
                                                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(isUpdating || (!agent.isLoggedIn && !agent.isPaused))
                                        .opacity((!agent.isLoggedIn && !agent.isPaused) ? 0.5 : 1.0)
                                    }
                                }

                                if let msg = statusMessage {
                                    Text(msg)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Queues"))
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 4)

                        AppCardSurface(padding: 0) {
                            if visibleQueues.isEmpty {
                                Text(L("No call center queues assigned to this extension."))
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(14)
                            } else {
                                VStack(spacing: 0) {
                                    ForEach(Array(visibleQueues.enumerated()), id: \.element.id) { idx, q in
                                        if idx > 0 {
                                            Divider().padding(.leading, 14)
                                        }
                                        Toggle(isOn: Binding(
                                            get: { q.inQueue },
                                            set: { newVal in
                                                runAction("toggle_queue", queueName: q.queueName, login: newVal)
                                            }
                                        )) {
                                            HStack(spacing: 6) {
                                                Text(q.title)
                                                    .font(.system(size: 15, weight: .medium))
                                                if q.isStatic {
                                                    Text(L("Static"))
                                                        .font(.caption2.weight(.semibold))
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 2)
                                                        .background(AppTheme.controlFill)
                                                        .foregroundColor(.secondary)
                                                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                                }
                                            }
                                        }
                                        .tint(AppTheme.brand)
                                        .disabled(!agent.canOperate || q.isStatic || isUpdating)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 12)
                                    }
                                }
                            }
                        }
                    }
                } else if isLoading {
                    ProgressView()
                        .padding(.top, 48)
                } else {
                    EmptyStateView(
                        icon: "headphones",
                        title: L("No call center queues assigned to this extension.")
                    )
                    .padding(.top, 48)
                }
            }
            .padding(.horizontal, AppTheme.horizontalPadding)
            .padding(.vertical, 16)
        }
        .background(AppTheme.groupedCanvas.ignoresSafeArea())
        .navigationTitle(L("Agent"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: loadStatus)
        .confirmationDialog(L("Select Break Reason"), isPresented: $showBreakPicker, titleVisibility: .visible) {
            let reasons = (agentStatus?.reasons.isEmpty ?? true) ? ["Break"] : (agentStatus?.reasons ?? ["Break"])
            ForEach(reasons, id: \.self) { r in
                let icon = agentStatus?.reasonIcons?[r] ?? ""
                Button(icon.isEmpty ? r : "\(icon) \(r)") {
                    runAction("pause", reason: r)
                }
            }
            Button(L("Cancel"), role: .cancel) {}
        }
    }

    private func loadStatus() {
        guard let token = appState.token, !appState.baseUrl.isEmpty else { return }
        isLoading = true
        Task {
            let res = try? await ApiClient.shared.getAgentStatus(baseUrl: appState.baseUrl, token: token)
            await MainActor.run {
                self.agentStatus = res
                self.isLoading = false
            }
        }
    }

    private func runAction(_ action: String, reason: String? = nil, queueName: String? = nil, login: Bool? = nil) {
        guard let token = appState.token, !appState.baseUrl.isEmpty else { return }
        isUpdating = true
        statusMessage = nil
        Task {
            do {
                let res = try await ApiClient.shared.postAgentAction(
                    baseUrl: appState.baseUrl,
                    token: token,
                    action: action,
                    reason: reason,
                    queueName: queueName,
                    login: login
                )
                await MainActor.run {
                    self.agentStatus = res
                    self.statusMessage = res.message
                    self.isUpdating = false
                }
            } catch {
                await MainActor.run {
                    self.statusMessage = error.localizedDescription
                    self.isUpdating = false
                }
            }
        }
    }
}
