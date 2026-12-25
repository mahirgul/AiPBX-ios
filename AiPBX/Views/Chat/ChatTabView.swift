import SwiftUI

public struct ChatTabView: View {
    @EnvironmentObject private var appState: AppState
    @State private var selectedScope: Int = 0 // 0 = Internal, 1 = External
    @State private var selectedFilter: String = "all"
    @State private var externalStatusFilter: String = "all"
    @State private var externalProviderFilter: String = "all"
    @State private var externalSearchText: String = ""
    @State private var showNewGroupSheet: Bool = false
    @State private var showNewExternalSheet: Bool = false
    @State private var openedNewExternalTarget: OpenedExternalTarget? = nil

    private struct OpenedExternalTarget: Identifiable, Hashable {
        var id: String { "\(channel):\(threadId)" }
        let channel: String
        let threadId: String
    }

    private let filters: [(id: String, label: String)] = [
        ("all", L("All")),
        ("direct", L("Direct")),
        ("group", L("Groups"))
    ]

    private let externalStatusFilters: [(id: String, label: String)] = [
        ("all", L("All")),
        ("mine", L("Mine")),
        ("unassigned", L("Queue")),
        ("closed", L("Closed"))
    ]

    public init() {}

    private var hasExternalChannels: Bool {
        !appState.externalChannels.isEmpty
    }

    private var canCreateExternalChat: Bool {
        !appState.externalReadOnly && appState.externalChannels.contains {
            $0.supports("new_conversation") && !$0.accounts.isEmpty
        }
    }

    private var filteredConversations: [ChatConversation] {
        if selectedFilter == "direct" {
            return appState.conversations.filter { !$0.isGroup }
        } else if selectedFilter == "group" {
            return appState.conversations.filter { $0.isGroup }
        }
        return appState.conversations
    }

    private var filteredExternalThreads: [ExternalThread] {
        let myId = appState.userProfile?.id ?? 0
        let query = externalSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return appState.externalThreads.filter { t in
            if externalProviderFilter != "all" && t.channel != externalProviderFilter {
                return false
            }
            switch externalStatusFilter {
            case "mine":
                if t.status != "open" || t.assignedUserId != myId { return false }
            case "unassigned":
                if t.status != "unassigned" { return false }
            case "closed":
                if t.status != "closed" { return false }
            default:
                if t.status == "closed" { return false }
            }
            if !query.isEmpty {
                let hay = [
                    t.peerName ?? "",
                    t.peerId,
                    t.lastPreview ?? "",
                    t.channelLabel ?? "",
                    t.accountLabel ?? ""
                ].joined(separator: " ").lowercased()
                if !hay.contains(query) { return false }
            }
            return true
        }
    }

    public var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                // Only show Internal | External switcher when 1+ external providers are configured & assigned
                if hasExternalChannels {
                    Picker("", selection: $selectedScope) {
                        Text(L("Internal")).tag(0)
                        if appState.externalTotalUnread > 0 {
                            Text("\(L("External")) (\(appState.externalTotalUnread))").tag(1)
                        } else {
                            Text(L("External")).tag(1)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
                    .background(Color(.systemBackground))
                }

                if hasExternalChannels && selectedScope == 1 {
                    externalInboxBody
                } else {
                    internalChatBody
                }
            }
            .navigationBarTitle(L("Chat"), displayMode: .inline)
            .onChange(of: hasExternalChannels) { available in
                if !available {
                    selectedScope = 0
                }
            }
            .onChange(of: selectedScope) { scope in
                if scope == 1 {
                    Task { await appState.refreshExternalInbox() }
                }
            }
            .sheet(isPresented: $showNewGroupSheet) {
                NewGroupChatView()
                    .environmentObject(appState)
            }
            .sheet(isPresented: $showNewExternalSheet) {
                NewExternalChatView { ch, tid in
                    openedNewExternalTarget = OpenedExternalTarget(channel: ch, threadId: tid)
                }
                .environmentObject(appState)
            }
            .background(
                NavigationLink(
                    destination: Group {
                        if let target = openedNewExternalTarget {
                            ExternalThreadView(channelSlug: target.channel, threadId: target.threadId)
                                .environmentObject(appState)
                        }
                    },
                    isActive: Binding(
                        get: { openedNewExternalTarget != nil },
                        set: { if !$0 { openedNewExternalTarget = nil } }
                    )
                ) {
                    EmptyView()
                }
                .hidden()
            )
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    @ViewBuilder
    private var internalChatBody: some View {
        // Header with Filter Chips & New Group Button
        HStack {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(filters, id: \.id) { item in
                        Button(action: {
                            selectedFilter = item.id
                        }) {
                            Text(item.label)
                                .font(.subheadline.weight(selectedFilter == item.id ? .semibold : .regular))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(selectedFilter == item.id ? Color.blue : Color(.systemGray6))
                                .foregroundColor(selectedFilter == item.id ? .white : .primary)
                                .cornerRadius(18)
                        }
                    }
                }
            }

            Spacer()

            Button(action: { showNewGroupSheet = true }) {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                    Text(L("New Group"))
                }
                .font(.footnote.bold())
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.purple.opacity(0.15))
                .foregroundColor(.purple)
                .cornerRadius(18)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(.systemBackground))

        Divider()

        // Conversation List
        if filteredConversations.isEmpty {
            Spacer()
            VStack(spacing: 12) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 48))
                    .foregroundColor(.secondary.opacity(0.6))
                Text(L("No chats found"))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Spacer()
        } else {
            List {
                ForEach(filteredConversations) { conv in
                    NavigationLink(destination: ChatRoomView(conversation: conv)) {
                        ChatConversationRowView(conversation: conv)
                    }
                }
            }
            .listStyle(PlainListStyle())
            .refreshable {
                await appState.refreshAllData()
            }
        }
    }

    @ViewBuilder
    private var externalInboxBody: some View {
        VStack(spacing: 8) {
            SearchBarView(text: $externalSearchText, placeholder: L("Search external chats..."))
                .padding(.horizontal, 16)
                .padding(.top, 6)

            // Status filter chips + optional + New button
            HStack {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(externalStatusFilters, id: \.id) { item in
                            Button(action: { externalStatusFilter = item.id }) {
                                Text(item.label)
                                    .font(.subheadline.weight(externalStatusFilter == item.id ? .semibold : .regular))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(externalStatusFilter == item.id ? Color.blue : Color(.systemGray6))
                                    .foregroundColor(externalStatusFilter == item.id ? .white : .primary)
                                    .cornerRadius(16)
                            }
                        }
                    }
                }

                if canCreateExternalChat {
                    Button(action: { showNewExternalSheet = true }) {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                            Text(L("New"))
                        }
                        .font(.footnote.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.blue.opacity(0.15))
                        .foregroundColor(.blue)
                        .cornerRadius(16)
                    }
                }
            }
            .padding(.horizontal, 16)

            // Provider filter chips — only shown when 2+ external providers are configured
            if appState.externalChannels.count >= 2 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button(action: { externalProviderFilter = "all" }) {
                            Text(L("All"))
                                .font(.caption.weight(externalProviderFilter == "all" ? .semibold : .regular))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(externalProviderFilter == "all" ? Color.primary : Color(.systemGray6))
                                .foregroundColor(externalProviderFilter == "all" ? Color(.systemBackground) : .primary)
                                .cornerRadius(14)
                        }

                        ForEach(appState.externalChannels) { ch in
                            let chColor = ExternalChannelUi.color(hex: ch.color, iconKey: ch.icon)
                            let isSelected = externalProviderFilter == ch.slug
                            Button(action: { externalProviderFilter = ch.slug }) {
                                HStack(spacing: 5) {
                                    Image(systemName: ExternalChannelUi.symbolName(for: ch.icon))
                                        .font(.system(size: 11, weight: .semibold))
                                    Text(ch.label)
                                        .font(.caption.weight(isSelected ? .semibold : .regular))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(isSelected ? chColor : chColor.opacity(0.14))
                                .foregroundColor(isSelected ? .white : chColor)
                                .cornerRadius(14)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
        .padding(.bottom, 8)
        .background(Color(.systemBackground))

        Divider()

        if filteredExternalThreads.isEmpty {
            Spacer()
            VStack(spacing: 12) {
                Image(systemName: "tray")
                    .font(.system(size: 46))
                    .foregroundColor(.secondary.opacity(0.6))
                Text(L("No external conversations"))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Spacer()
        } else {
            List {
                ForEach(filteredExternalThreads) { thread in
                    NavigationLink(
                        destination: ExternalThreadView(
                            channelSlug: thread.channel,
                            threadId: thread.threadId,
                            initialThread: thread
                        )
                        .environmentObject(appState)
                    ) {
                        ExternalThreadRowView(thread: thread)
                    }
                }
            }
            .listStyle(PlainListStyle())
            .refreshable {
                await appState.refreshExternalInbox()
            }
        }
    }
}
