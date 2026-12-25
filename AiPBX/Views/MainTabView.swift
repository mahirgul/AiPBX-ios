import SwiftUI

public struct MainTabView: View {
    @EnvironmentObject private var appState: AppState
    @State private var selectedTab: Int = 0
    @State private var canShowAgentTab: Bool = false

    public init() {}

    private var totalUnreadMessages: Int {
        return appState.conversations.reduce(0) { $0 + $1.unreadCount } + appState.externalTotalUnread
    }

    public var body: some View {
        TabView(selection: $selectedTab) {
            // Tab 1: keypad
            DialerTabView()
                .tabItem {
                    Image(systemName: "circle.grid.3x3.fill")
                    Text(L("Keypad"))
                }
                .tag(0)

            // Tab 2: history
            CallHistoryTabView()
                .tabItem {
                    Image(systemName: "clock.fill")
                    Text(L("History"))
                }
                .tag(1)

            // Tab 3: Contacts
            ContactsTabView()
                .tabItem {
                    Image(systemName: "person.2.fill")
                    Text(L("Contacts"))
                }
                .tag(2)

            // Tab 4: Chat
            ChatTabView()
                .tabItem {
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                    Text(L("Chat"))
                }
                .badge(totalUnreadMessages > 0 ? "\(totalUnreadMessages)" : nil)
                .tag(3)

            // Tab 5: Call Center Agent (only for authorized agents)
            if canShowAgentTab {
                AgentTabView()
                    .tabItem {
                        Image(systemName: "headphones")
                        Text(L("Agent"))
                    }
                    .tag(4)
            }

            // Tab 6: PBX
            SettingsTabView()
                .tabItem {
                    Image(systemName: "slider.horizontal.3")
                    Text(L("PBX"))
                }
                .tag(5)
        }
        .accentColor(.blue)
        .onAppear {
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
        .fullScreenCover(isPresented: $appState.isCallSheetPresented) {
            ActiveCallView()
                .environmentObject(appState)
        }
    }
}

public struct AgentTabView: View {
    @EnvironmentObject private var appState: AppState

    @State private var agentStatus: AgentStatusResponse? = nil
    @State private var isLoading: Bool = false
    @State private var isUpdating: Bool = false
    @State private var showBreakPicker: Bool = false
    @State private var statusMessage: String? = nil

    public init() {}

    public var body: some View {
        NavigationView {
            Form {
                if let agent = agentStatus {
                    let visibleQueues = agent.queues.filter { $0.assigned || $0.inQueue }
                    Section(header: Text(L("Call Center Agent"))) {
                        HStack {
                            Text(L("Status"))
                            Spacer()
                            if agent.isPaused {
                                Text(L("Paused (%@)", agent.pauseReason ?? "Break"))
                                    .foregroundColor(.orange)
                                    .fontWeight(.semibold)
                            } else if agent.isLoggedIn {
                                Text(L("Ready"))
                                    .foregroundColor(.green)
                                    .fontWeight(.semibold)
                            } else {
                                Text(L("Logged out"))
                                    .foregroundColor(.secondary)
                            }
                        }

                        if agent.canOperate {
                            HStack(spacing: 12) {
                                Button(action: { runAction(agent.isLoggedIn ? "logout" : "login") }) {
                                    Text(agent.isLoggedIn ? L("Logout Queues") : L("Login Queues"))
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .disabled(isUpdating)

                                Button(action: {
                                    if agent.isPaused {
                                        runAction("unpause")
                                    } else {
                                        showBreakPicker = true
                                    }
                                }) {
                                    Text(agent.isPaused ? L("Resume") : L("Take Break"))
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(isUpdating || (!agent.isLoggedIn && !agent.isPaused))
                            }
                        }

                        if let msg = statusMessage {
                            Text(msg)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    Section(header: Text(L("Queues"))) {
                        if visibleQueues.isEmpty {
                            Text(L("No call center queues assigned to this extension."))
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(visibleQueues) { q in
                                Toggle(isOn: Binding(
                                    get: { q.inQueue },
                                    set: { newVal in
                                        runAction("toggle_queue", queueName: q.queueName, login: newVal)
                                    }
                                )) {
                                    HStack {
                                        Text(q.title)
                                        if q.isStatic {
                                            Text(L("Static"))
                                                .font(.caption2)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.secondary.opacity(0.15))
                                                .cornerRadius(4)
                                        }
                                    }
                                }
                                .disabled(!agent.canOperate || q.isStatic || isUpdating)
                            }
                        }
                    }
                } else if isLoading {
                    Section {
                        HStack {
                            Spacer()
                            ProgressView()
                            Spacer()
                        }
                    }
                } else {
                    Section {
                        Text(L("No call center queues assigned to this extension."))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .navigationBarTitle(L("Agent"), displayMode: .inline)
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
        .navigationViewStyle(StackNavigationViewStyle())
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
