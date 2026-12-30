import SwiftUI
import Contacts

public struct ContactsTabView: View {
    @EnvironmentObject private var appState: AppState
    @State private var searchText: String = ""
    @State private var selectedSource: String = "company" // company | phone
    @State private var deviceContacts: [ContactItem] = []
    @State private var isLoadingDeviceContacts: Bool = false

    public let onOpenRoute: (AppRoute) -> Void
    public let onStatusTap: () -> Void

    public init(
        onOpenRoute: @escaping (AppRoute) -> Void = { _ in },
        onStatusTap: @escaping () -> Void = {}
    ) {
        self.onOpenRoute = onOpenRoute
        self.onStatusTap = onStatusTap
    }

    private var sourceOptions: [SegmentedOption] {
        [
            SegmentedOption(id: "company", title: L("Company Extensions")),
            SegmentedOption(id: "phone", title: L("Phone Contacts"))
        ]
    }

    private var activeList: [ContactItem] {
        selectedSource == "company" ? appState.contacts : deviceContacts
    }

    private var filteredContacts: [ContactItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return activeList }
        return activeList.filter {
            $0.name.lowercased().contains(q) || $0.extensionNumber.lowercased().contains(q)
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            AppTopBar(title: L("Contacts"), onStatusTap: onStatusTap) {
                TopBarIconButton(
                    systemName: "arrow.clockwise",
                    tint: .primary,
                    background: AppTheme.controlFill,
                    accessibilityText: L("Refresh")
                ) {
                    if selectedSource == "company" {
                        Task { await appState.refreshAllData() }
                    } else {
                        loadDeviceContacts()
                    }
                }
            }

            // Pinned Directory Toggle & Search Subheader
            AppSubheaderBar {
                SegmentedPillBar(options: sourceOptions, selection: $selectedSource)
                    .onChange(of: selectedSource) { newValue in
                        if newValue == "phone" && deviceContacts.isEmpty {
                            loadDeviceContacts()
                        }
                    }

                SearchBarView(text: $searchText, placeholder: L("Search name or extension..."))
            }

            if selectedSource == "phone" && isLoadingDeviceContacts {
                VStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.groupedCanvas)
            } else if filteredContacts.isEmpty {
                EmptyStateView(
                    icon: "person.2",
                    title: L("No contacts found"),
                    subtitle: (selectedSource == "phone" && deviceContacts.isEmpty)
                        ? L("No phone contacts found, or contacts permission was not granted.")
                        : nil
                )
                .background(AppTheme.groupedCanvas)
            } else {
                List {
                    Section {
                        ForEach(filteredContacts) { contact in
                            ContactRowView(
                                contact: contact,
                                onCall: {
                                    appState.makeCall(to: contact.extensionNumber, withVideo: false)
                                },
                                onVideoCall: appState.isVideoCallsEnabled ? {
                                    appState.makeCall(to: contact.extensionNumber, withVideo: true)
                                } : nil,
                                onChat: {
                                    openChatWith(contact: contact)
                                }
                            )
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
                    if selectedSource == "company" {
                        await appState.refreshAllData()
                    } else {
                        loadDeviceContacts()
                    }
                }
            }
        }
        .background(AppTheme.groupedCanvas)
    }

    private func loadDeviceContacts() {
        isLoadingDeviceContacts = true
        let store = CNContactStore()
        store.requestAccess(for: .contacts) { granted, _ in
            guard granted else {
                DispatchQueue.main.async {
                    self.deviceContacts = []
                    self.isLoadingDeviceContacts = false
                }
                return
            }

            DispatchQueue.global(qos: .userInitiated).async {
                let keys: [CNKeyDescriptor] = [
                    CNContactGivenNameKey as CNKeyDescriptor,
                    CNContactFamilyNameKey as CNKeyDescriptor,
                    CNContactPhoneNumbersKey as CNKeyDescriptor
                ]
                let request = CNContactFetchRequest(keysToFetch: keys)
                var items: [ContactItem] = []
                var seenNumbers = Set<String>()

                try? store.enumerateContacts(with: request) { cnContact, _ in
                    let fullName = [cnContact.givenName, cnContact.familyName]
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .joined(separator: " ")
                    let displayName = fullName.isEmpty ? L("Unnamed") : fullName

                    for phone in cnContact.phoneNumbers {
                        let raw = phone.value.stringValue
                        let cleaned = raw.replacingOccurrences(of: "[^0-9+*#]", with: "", options: .regularExpression)
                        guard !cleaned.isEmpty, !seenNumbers.contains(cleaned) else { continue }
                        seenNumbers.insert(cleaned)
                        items.append(
                            ContactItem(
                                extensionNumber: cleaned,
                                name: displayName,
                                role: "device",
                                roleName: L("Phone Contact"),
                                status: "offline"
                            )
                        )
                    }
                }

                items.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                DispatchQueue.main.async {
                    self.deviceContacts = items
                    self.isLoadingDeviceContacts = false
                }
            }
        }
    }

    private func openChatWith(contact: ContactItem) {
        guard contact.role != "device" else { return }
        if let existing = appState.conversations.first(where: {
            !$0.isGroup && ($0.targetExt == contact.extensionNumber || $0.directKey?.contains(contact.extensionNumber) == true)
        }) {
            onOpenRoute(.chatRoom(existing))
            return
        }

        Task {
            guard let token = appState.token else { return }
            do {
                let conv = try await ApiClient.shared.createDirectChat(
                    baseUrl: appState.baseUrl,
                    token: token,
                    targetExt: contact.extensionNumber
                )
                await MainActor.run {
                    if !appState.conversations.contains(where: { $0.id == conv.id }) {
                        appState.conversations.insert(conv, at: 0)
                    }
                    onOpenRoute(.chatRoom(conv))
                }
            } catch {
                AppLogManager.shared.error("Contacts", "Failed to start direct chat: \(error.localizedDescription)")
            }
        }
    }
}
