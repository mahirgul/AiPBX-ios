import SwiftUI

public struct NewExternalChatView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: AppState

    public let onCreated: (String, String) -> Void

    @State private var selectedChannelSlug: String = ""
    @State private var selectedAccountId: String = ""
    @State private var recipient: String = ""
    @State private var messageBody: String = ""

    @State private var templates: [ExternalTemplate] = []
    @State private var selectedTemplateId: String = ""
    @State private var templateParams: [String] = []
    @State private var isLoadingTemplates: Bool = false

    @State private var isSending: Bool = false
    @State private var errorMessage: String? = nil

    public init(onCreated: @escaping (String, String) -> Void) {
        self.onCreated = onCreated
    }

    private var creatableChannels: [ExternalChannelInfo] {
        appState.externalChannels.filter { $0.supports("new_conversation") && !$0.accounts.isEmpty }
    }

    private var activeChannel: ExternalChannelInfo? {
        creatableChannels.first(where: { $0.slug == selectedChannelSlug }) ?? creatableChannels.first
    }

    private var activeAccount: ExternalChannelAccount? {
        guard let ch = activeChannel else { return nil }
        return ch.accounts.first(where: { $0.id == selectedAccountId }) ?? ch.accounts.first
    }

    private var activeTemplate: ExternalTemplate? {
        templates.first(where: { $0.id == selectedTemplateId }) ?? templates.first
    }

    private var usesTemplates: Bool {
        activeChannel?.supports("templates") == true
    }

    private var canSubmit: Bool {
        guard !isSending, activeChannel != nil, activeAccount != nil else { return false }
        let peerOk = !recipient.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !peerOk { return false }
        if usesTemplates {
            return activeTemplate != nil
        }
        return !messageBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var body: some View {
        NavigationView {
            Form {
                if creatableChannels.isEmpty {
                    Text(L("No external channels available"))
                        .foregroundColor(.secondary)
                } else {
                    if creatableChannels.count > 1 {
                        Section(header: Text(L("Channel"))) {
                            Picker(L("Channel"), selection: $selectedChannelSlug) {
                                ForEach(creatableChannels) { ch in
                                    Text(ch.label).tag(ch.slug)
                                }
                            }
                        }
                    }

                    if let ch = activeChannel, ch.accounts.count > 1 {
                        Section(header: Text(L("Account"))) {
                            Picker(L("Account"), selection: $selectedAccountId) {
                                ForEach(ch.accounts) { acc in
                                    Text(acc.label).tag(acc.id)
                                }
                            }
                        }
                    }

                    Section(header: Text(L("Recipient"))) {
                        TextField(L("Phone number (e.g. +905551234567)"), text: $recipient)
                            .keyboardType(.phonePad)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                    }

                    if usesTemplates {
                        Section(header: Text(L("Template"))) {
                            if isLoadingTemplates {
                                HStack {
                                    Spacer()
                                    ProgressView()
                                    Spacer()
                                }
                            } else if templates.isEmpty {
                                Text(L("No templates available"))
                                    .foregroundColor(.secondary)
                            } else {
                                Picker(L("Template"), selection: Binding(
                                    get: { activeTemplate?.id ?? "" },
                                    set: { newId in
                                        selectedTemplateId = newId
                                        syncTemplateParams()
                                    }
                                )) {
                                    ForEach(templates) { tpl in
                                        Text("\(tpl.name) (\(tpl.language))").tag(tpl.id)
                                    }
                                }

                                if let body = activeTemplate?.body, !body.isEmpty {
                                    Text(body)
                                        .font(.footnote)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }

                        if !templateParams.isEmpty {
                            Section(header: Text(L("Parameters"))) {
                                ForEach(0..<templateParams.count, id: \.self) { idx in
                                    TextField(
                                        L("Parameter %@", "\(idx + 1)"),
                                        text: Binding(
                                            get: { idx < templateParams.count ? templateParams[idx] : "" },
                                            set: { if idx < templateParams.count { templateParams[idx] = $0 } }
                                        )
                                    )
                                }
                            }
                        }
                    } else {
                        Section(header: Text(L("Message"))) {
                            TextField(L("Type a message..."), text: $messageBody, axis: .vertical)
                                .lineLimit(3...6)
                        }
                    }

                    if let err = errorMessage {
                        Section {
                            Text(err)
                                .font(.footnote)
                                .foregroundColor(.red)
                        }
                    }
                }
            }
            .navigationBarTitle(L("New External Chat"), displayMode: .inline)
            .navigationBarItems(
                leading: Button(L("Cancel")) { dismiss() },
                trailing: Button(action: submit) {
                    if isSending {
                        ProgressView()
                    } else {
                        Text(L("Send")).bold()
                    }
                }
                .disabled(!canSubmit)
            )
            .onAppear {
                if selectedChannelSlug.isEmpty, let first = creatableChannels.first {
                    selectedChannelSlug = first.slug
                }
                syncAccountAndTemplates()
            }
            .onChange(of: selectedChannelSlug) { _ in
                syncAccountAndTemplates()
            }
            .onChange(of: selectedAccountId) { _ in
                if usesTemplates {
                    loadTemplates()
                }
            }
        }
    }

    private func syncAccountAndTemplates() {
        guard let ch = activeChannel else { return }
        if !ch.accounts.contains(where: { $0.id == selectedAccountId }) {
            selectedAccountId = ch.accounts.first?.id ?? ""
        }
        if ch.supports("templates") {
            loadTemplates()
        } else {
            templates = []
            selectedTemplateId = ""
            templateParams = []
        }
    }

    private func syncTemplateParams() {
        let count = ExternalChannelUi.countTemplatePlaceholders(activeTemplate?.body ?? "")
        if templateParams.count != count {
            templateParams = Array(repeating: "", count: count)
        }
    }

    private func loadTemplates() {
        guard let token = appState.token,
              let ch = activeChannel,
              let acc = activeAccount else { return }
        isLoadingTemplates = true
        errorMessage = nil
        Task {
            do {
                let list = try await ApiClient.shared.getExternalTemplates(
                    baseUrl: appState.baseUrl,
                    token: token,
                    channel: ch.slug,
                    accountId: acc.id
                )
                await MainActor.run {
                    self.templates = list
                    self.selectedTemplateId = list.first?.id ?? ""
                    self.syncTemplateParams()
                    self.isLoadingTemplates = false
                }
            } catch {
                await MainActor.run {
                    self.templates = []
                    self.selectedTemplateId = ""
                    self.templateParams = []
                    self.isLoadingTemplates = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func submit() {
        guard let token = appState.token,
              let ch = activeChannel,
              let acc = activeAccount,
              canSubmit else { return }
        let peer = recipient.trimmingCharacters(in: .whitespacesAndNewlines)
        isSending = true
        errorMessage = nil
        let nonce = ExternalChannelUi.newRequestNonce()

        Task {
            do {
                let res = try await ApiClient.shared.sendExternalMessage(
                    baseUrl: appState.baseUrl,
                    token: token,
                    channel: ch.slug,
                    accountId: acc.id,
                    peerId: peer,
                    body: usesTemplates ? "" : messageBody.trimmingCharacters(in: .whitespacesAndNewlines),
                    templateName: usesTemplates ? activeTemplate?.name : nil,
                    templateLanguage: usesTemplates ? activeTemplate?.language : nil,
                    templateParams: usesTemplates ? templateParams : [],
                    requestNonce: nonce
                )
                await appState.refreshExternalInbox()
                let createdId = res.threadId ?? res.thread?.threadId ?? ""
                await MainActor.run {
                    isSending = false
                    dismiss()
                    if !createdId.isEmpty {
                        onCreated(ch.slug, createdId)
                    }
                }
            } catch {
                await MainActor.run {
                    isSending = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
