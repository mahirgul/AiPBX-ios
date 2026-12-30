import SwiftUI

public struct NewGroupChatView: View {
    @Environment(\.presentationMode) private var presentationMode
    @EnvironmentObject private var appState: AppState

    @State private var groupTitle: String = ""
    @State private var selectedExtensions: Set<String> = []
    @State private var isCreating: Bool = false
    @State private var errorMessage: String? = nil

    public var onCreated: ((ChatConversation) -> Void)?

    public init(onCreated: ((ChatConversation) -> Void)? = nil) {
        self.onCreated = onCreated
    }

    public var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                // Group Title Input Card
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("Group Title"))
                        .font(.caption.weight(.medium))
                        .foregroundColor(.secondary)

                    TextField(L("e.g. Sales and Marketing"), text: $groupTitle)
                        .font(.system(size: 14.5))
                        .padding(.horizontal, 12)
                        .frame(height: 42)
                        .background(AppTheme.controlFill)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .padding(16)
                .background(AppTheme.chromeSurface)

                Rectangle()
                    .fill(AppTheme.divider)
                    .frame(height: 0.5)

                if let err = errorMessage {
                    Text(err)
                        .font(.footnote)
                        .foregroundColor(AppTheme.dangerRed)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                }

                // Participant Header
                HStack {
                    Text(L("Participants (%@)", "\(selectedExtensions.count)"))
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 4)

                // Contact Selection List
                List {
                    Section {
                        ForEach(appState.contacts) { contact in
                            HStack(spacing: 12) {
                                AvatarView(name: contact.name, size: 38)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(contact.name)
                                        .font(.system(size: 15, weight: .semibold))
                                    Text(L("Extension: %@", "\(contact.extensionNumber)"))
                                        .font(.caption.monospacedDigit())
                                        .foregroundColor(.secondary)
                                }

                                Spacer()

                                Image(systemName: selectedExtensions.contains(contact.extensionNumber) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundColor(selectedExtensions.contains(contact.extensionNumber) ? AppTheme.brand : .secondary.opacity(0.45))
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                AppTheme.lightHaptic()
                                if selectedExtensions.contains(contact.extensionNumber) {
                                    selectedExtensions.remove(contact.extensionNumber)
                                } else {
                                    selectedExtensions.insert(contact.extensionNumber)
                                }
                            }
                            .listRowInsets(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14))
                            .listRowBackground(AppTheme.cardSurface)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .background(AppTheme.groupedCanvas)
            }
            .background(AppTheme.groupedCanvas)
            .navigationBarTitle(L("New Group"), displayMode: .inline)
            .navigationBarItems(
                leading: Button(L("Cancel")) {
                    presentationMode.wrappedValue.dismiss()
                },
                trailing: Button(L("Create")) {
                    createGroup()
                }
                .disabled(groupTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedExtensions.isEmpty || isCreating)
            )
        }
    }

    private func createGroup() {
        guard let token = appState.token else { return }
        isCreating = true
        errorMessage = nil

        let title = groupTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let members = Array(selectedExtensions)

        Task {
            do {
                let conv = try await ApiClient.shared.createGroupChat(
                    baseUrl: appState.baseUrl,
                    token: token,
                    title: title,
                    members: members
                )
                await MainActor.run {
                    self.isCreating = false
                    if !appState.conversations.contains(where: { $0.id == conv.id }) {
                        appState.conversations.insert(conv, at: 0)
                    }
                    presentationMode.wrappedValue.dismiss()
                    onCreated?(conv)
                }
            } catch {
                await MainActor.run {
                    self.isCreating = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }
}
