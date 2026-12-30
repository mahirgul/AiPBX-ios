import SwiftUI

public struct ChatTabView: View {
    @EnvironmentObject private var appState: AppState
    @State private var selectedFilter: String = "all" // all | direct | group | external
    @State private var externalStatusFilter: String = "all"
    @State private var externalProviderFilter: String = "all"
    @State private var searchText: String = ""
    @State private var showNewGroupSheet: Bool = false
    @State private var showNewExternalSheet: Bool = false

    public let onOpenRoute: (AppRoute) -> Void
    public let onStatusTap: () -> Void

    private enum UnifiedChatEntry: Identifiable {
        case internalChat(ChatConversation)
        case externalThread(ExternalThread)

        var id: String {
            switch self {
            case .internalChat(let c): return "int:\(c.id)"
            case .externalThread(let t): return "ext:\(t.id)"
            }
        }

        var sortKey: String {
            switch self {
            case .internalChat(let c):
                return (c.lastMessageAt ?? "").replacingOccurrences(of: "T", with: " ")
            case .externalThread(let t):
                return t.lastMessageAt.replacingOccurrences(of: "T", with: " ")
            }
        }
    }

    private let externalStatusFilters: [(id: String, label: String)] = [
        ("all", L("All")),
        ("mine", L("Mine")),
        ("unassigned", L("Queue")),
        ("closed", L("Closed"))
    ]

    public init(
        onOpenRoute: @escaping (AppRoute) -> Void = { _ in },
        onStatusTap: @escaping () -> Void = {}
    ) {
        self.onOpenRoute = onOpenRoute
        self.onStatusTap = onStatusTap
    }

    private var hasExternalChannels: Bool {
        !appState.externalChannels.isEmpty
    }

    private var filterOptions: [SegmentedOption] {
        var list: [SegmentedOption] = [
            SegmentedOption(id: "all", title: L("All")),
            SegmentedOption(id: "direct", title: L("Direct")),
            SegmentedOption(id: "group", title: L("Groups"))
        ]
        if hasExternalChannels {
            list.append(SegmentedOption(id: "external", title: L("External"), badge: appState.externalTotalUnread))
        }
        return list
    }

    private var canCreateExternalChat: Bool {
        !appState.isExternalReadOnly && appState.externalChannels.contains {
            $0.supports("new_conversation") && !$0.accounts.isEmpty
        }
    }

    private var unifiedEntries: [UnifiedChatEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let baseConvs: [ChatConversation]
        if selectedFilter == "direct" {
            baseConvs = appState.conversations.filter { !$0.isGroup }
        } else if selectedFilter == "group" {
            baseConvs = appState.conversations.filter { $0.isGroup }
        } else {
            baseConvs = appState.conversations
        }

        var entries: [UnifiedChatEntry] = baseConvs
            .filter { conv in
                guard !query.isEmpty else { return true }
                let hay = [
                    conv.displayTitle,
                    conv.targetExt ?? "",
                    conv.lastMessageText ?? ""
                ].joined(separator: " ").lowercased()
                return hay.contains(query)
            }
            .map { .internalChat($0) }

        if selectedFilter == "all" && hasExternalChannels {
            let extEntries: [UnifiedChatEntry] = appState.externalThreads
                .filter { t in
                    guard t.status != "closed" else { return false }
                    guard !query.isEmpty else { return true }
                    let hay = [
                        t.peerName,
                        t.peerId,
                        t.lastPreview,
                        t.channelLabel,
                        t.accountLabel
                    ].joined(separator: " ").lowercased()
                    return hay.contains(query)
                }
                .map { .externalThread($0) }
            entries.append(contentsOf: extEntries)
            entries.sort { $0.sortKey > $1.sortKey }
        }

        return entries
    }

    private var filteredExternalThreads: [ExternalThread] {
        let myId = appState.userProfile?.id ?? 0
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return appState.externalThreads.filter { t in
            if externalProviderFilter != "all" && t.channel != externalProviderFilter {
                return false
            }
            switch externalStatusFilter {
            case "mine":
                if t.status != "assigned" || (myId > 0 && t.assignedUserId != myId) { return false }
            case "unassigned":
                if t.status != "unassigned" { return false }
            case "closed":
                if t.status != "closed" { return false }
            default:
                if t.status == "closed" { return false }
            }
            if !query.isEmpty {
                let hay = [
                    t.peerName,
                    t.peerId,
                    t.lastPreview,
                    t.channelLabel,
                    t.accountLabel
                ].joined(separator: " ").lowercased()
                if !hay.contains(query) { return false }
            }
            return true
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Pinned Top Bar with Unified Brand-Blue Compose Button
            AppTopBar(title: L("Chat"), onStatusTap: onStatusTap) {
                composeActionView
            }

            // Pinned Filter Track & Search Field
            AppSubheaderBar {
                SegmentedPillBar(options: filterOptions, selection: $selectedFilter)

                SearchBarView(
                    text: $searchText,
                    placeholder: selectedFilter == "external" ? L("Search external chats...") : L("Search...")
                )

                if selectedFilter == "external" && hasExternalChannels {
                    externalSubfilters
                }
            }

            if selectedFilter == "external" && hasExternalChannels {
                externalListBody
            } else {
                unifiedListBody
            }
        }
        .background(AppTheme.groupedCanvas)
        .onChange(of: hasExternalChannels) { available in
            if !available && selectedFilter == "external" {
                selectedFilter = "all"
            }
        }
        .onChange(of: selectedFilter) { filter in
            if filter == "external" {
                Task { await appState.refreshExternalInbox() }
            }
        }
        .onAppear {
            if hasExternalChannels && appState.externalThreads.isEmpty {
                Task { await appState.refreshExternalInbox() }
            }
        }
        .sheet(isPresented: $showNewGroupSheet) {
            NewGroupChatView { conv in
                onOpenRoute(.chatRoom(conv))
            }
            .environmentObject(appState)
        }
        .sheet(isPresented: $showNewExternalSheet) {
            NewExternalChatView { ch, tid in
                onOpenRoute(.externalThread(channel: ch, threadId: tid, initialThread: nil))
            }
            .environmentObject(appState)
        }
    }

    @ViewBuilder
    private var composeActionView: some View {
        if canCreateExternalChat {
            Menu {
                Button(action: { showNewGroupSheet = true }) {
                    Label(L("New Group"), systemImage: "person.3.fill")
                }
                Button(action: { showNewExternalSheet = true }) {
                    Label(L("New External Chat"), systemImage: "bubble.left.and.text.bubble.right")
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(AppTheme.brand)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(AppTheme.brandSoft))
                    .overlay(Circle().stroke(AppTheme.brand.opacity(0.18), lineWidth: 0.5))
            }
            .accessibilityLabel(L("New"))
        } else {
            TopBarIconButton(
                systemName: "plus",
                tint: AppTheme.brand,
                background: AppTheme.brandSoft,
                accessibilityText: L("New Group")
            ) {
                showNewGroupSheet = true
            }
        }
    }

    @ViewBuilder
    private var externalSubfilters: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(externalStatusFilters, id: \.id) { item in
                        let isSelected = externalStatusFilter == item.id
                        Button(action: { externalStatusFilter = item.id }) {
                            Text(item.label)
                                .font(.caption.weight(isSelected ? .semibold : .medium))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(isSelected ? AppTheme.brand : AppTheme.controlFill)
                                .foregroundColor(isSelected ? .white : .primary)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if appState.externalChannels.count >= 2 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Button(action: { externalProviderFilter = "all" }) {
                            Text(L("All"))
                                .font(.caption2.weight(externalProviderFilter == "all" ? .semibold : .medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(externalProviderFilter == "all" ? Color.primary : AppTheme.controlFill)
                                .foregroundColor(externalProviderFilter == "all" ? Color(.systemBackground) : .primary)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        ForEach(appState.externalChannels) { ch in
                            let chColor = ExternalChannelUi.color(hex: ch.color, iconKey: ch.icon)
                            let isSelected = externalProviderFilter == ch.slug
                            Button(action: { externalProviderFilter = ch.slug }) {
                                HStack(spacing: 4) {
                                    Image(systemName: ExternalChannelUi.symbolName(for: ch.icon))
                                        .font(.system(size: 10, weight: .semibold))
                                    Text(ch.label)
                                        .font(.caption2.weight(isSelected ? .semibold : .medium))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(isSelected ? chColor : chColor.opacity(0.14))
                                .foregroundColor(isSelected ? .white : chColor)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var unifiedListBody: some View {
        if unifiedEntries.isEmpty {
            EmptyStateView(
                icon: "bubble.left.and.bubble.right",
                title: L("No chats found")
            )
            .background(AppTheme.groupedCanvas)
        } else {
            List {
                Section {
                    ForEach(unifiedEntries) { entry in
                        Group {
                            switch entry {
                            case .internalChat(let conv):
                                Button(action: {
                                    onOpenRoute(.chatRoom(conv))
                                }) {
                                    ChatConversationRowView(conversation: conv)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            case .externalThread(let thread):
                                Button(action: {
                                    onOpenRoute(.externalThread(channel: thread.channel, threadId: thread.threadId, initialThread: thread))
                                }) {
                                    ExternalThreadRowView(thread: thread, compactMode: true)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14))
                        .listRowBackground(AppTheme.cardSurface)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(AppTheme.groupedCanvas)
            .refreshable {
                await appState.refreshAllData()
                if hasExternalChannels {
                    await appState.refreshExternalInbox()
                }
            }
        }
    }

    @ViewBuilder
    private var externalListBody: some View {
        if filteredExternalThreads.isEmpty {
            EmptyStateView(
                icon: "tray",
                title: L("No external conversations")
            )
            .background(AppTheme.groupedCanvas)
        } else {
            List {
                Section {
                    ForEach(filteredExternalThreads) { thread in
                        Button(action: {
                            onOpenRoute(.externalThread(channel: thread.channel, threadId: thread.threadId, initialThread: thread))
                        }) {
                            ExternalThreadRowView(thread: thread)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14))
                        .listRowBackground(AppTheme.cardSurface)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(AppTheme.groupedCanvas)
            .refreshable {
                await appState.refreshExternalInbox()
            }
        }
    }
}
