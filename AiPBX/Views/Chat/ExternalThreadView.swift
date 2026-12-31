import SwiftUI
import PhotosUI
import UIKit
import AVFoundation

public struct ExternalThreadView: View {
    @EnvironmentObject private var appState: AppState

    public let channelSlug: String
    public let threadId: String
    public let initialThread: ExternalThread?

    private enum TimelineEntry: Identifiable {
        case message(ExternalMessage)
        case event(ExternalEvent)

        var id: String {
            switch self {
            case .message(let m): return "m:\(m.id)"
            case .event(let e): return "e:\(e.id)"
            }
        }

        var createdAt: String {
            switch self {
            case .message(let m): return m.createdAt
            case .event(let e): return e.createdAt
            }
        }

        var tieBreaker: String {
            switch self {
            case .event(let e): return "0:\(String(repeating: "0", count: max(0, 12 - e.id.count)))\(e.id)"
            case .message(let m): return "1:\(String(repeating: "0", count: max(0, 12 - m.id.count)))\(m.id)"
            }
        }
    }

    @State private var channelInfo: ExternalChannelInfo? = nil
    @State private var thread: ExternalThread? = nil
    @State private var messages: [ExternalMessage] = []
    @State private var events: [ExternalEvent] = []
    @State private var isLoading: Bool = true
    @State private var isSending: Bool = false
    @State private var inputText: String = ""
    @State private var sendNonce: String = ExternalChannelUi.newRequestNonce()

    @State private var pendingFileData: Data? = nil
    @State private var pendingFileName: String? = nil
    @State private var pendingFileMime: String? = nil
    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    @State private var showFileImporter: Bool = false

    @State private var showTransferDialog: Bool = false
    @State private var pendingTransferAgent: ExternalAgent? = nil
    @State private var transferNoteText: String = ""
    @State private var showTemplateSheet: Bool = false
    @State private var templates: [ExternalTemplate] = []
    @State private var isLoadingTemplates: Bool = false

    @State private var downloadingMessageId: String? = nil
    @State private var previewImage: UIImage? = nil
    @State private var shareFileUrl: URL? = nil
    @State private var errorMessage: String? = nil

    // Inline image cache + audio playback + live voice note recorder
    @State private var inlineImages: [String: UIImage] = [:]
    @State private var loadingImageIds: Set<String> = []
    @State private var failedImageIds: Set<String> = []
    @State private var playingAudioId: String? = nil
    @State private var audioPlayer: AVAudioPlayer? = nil
    @State private var audioPlaybackDelegate: AudioPlaybackDelegate? = nil
    @StateObject private var voiceRecorder = VoiceNoteRecorder()

    public init(channelSlug: String, threadId: String, initialThread: ExternalThread? = nil) {
        self.channelSlug = channelSlug
        self.threadId = threadId
        self.initialThread = initialThread
    }

    private var activeThread: ExternalThread? {
        thread ?? initialThread
    }

    private var readOnly: Bool {
        appState.isExternalReadOnly
    }

    private var agents: [ExternalAgent] {
        activeThread?.agents ?? []
    }

    private var transferableAgents: [ExternalAgent] {
        let myUid = appState.userProfile?.id ?? 0
        return agents.filter { myUid <= 0 || $0.id != myUid }
    }

    private var supportsQueue: Bool {
        guard let ch = channelInfo else { return false }
        return ch.supports("claim") || ch.supports("transfer") || ch.supports("release") || ch.supports("close")
    }

    private var isMine: Bool {
        guard let t = activeThread else { return !supportsQueue }
        let myUid = appState.userProfile?.id ?? 0
        return !supportsQueue || (t.status == "assigned" && (myUid <= 0 || t.assignedUserId == myUid))
    }

    private var isUnassigned: Bool {
        guard let t = activeThread else { return false }
        return supportsQueue && t.status == "unassigned"
    }

    private var isClosed: Bool {
        guard let t = activeThread else { return false }
        return supportsQueue && t.status == "closed"
    }

    private var canWrite: Bool {
        guard !readOnly, let t = activeThread else { return !readOnly }
        return isMine && !isClosed && t.windowOpen
    }

    private var channelColor: Color {
        ExternalChannelUi.color(
            hex: channelInfo?.color ?? activeThread?.channelColor,
            iconKey: channelInfo?.icon ?? activeThread?.channelIcon
        )
    }

    private var channelIcon: String {
        ExternalChannelUi.symbolName(for: channelInfo?.icon ?? activeThread?.channelIcon)
    }

    private var timeline: [TimelineEntry] {
        var combined: [TimelineEntry] = []
        combined.reserveCapacity(messages.count + events.count)
        for m in messages { combined.append(.message(m)) }
        for e in events { combined.append(.event(e)) }
        return combined.sorted {
            if $0.createdAt != $1.createdAt {
                return $0.createdAt < $1.createdAt
            }
            return $0.tieBreaker < $1.tieBreaker
        }
    }

    private var canSendNow: Bool {
        let hasBody = !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return !isSending && (hasBody || pendingFileData != nil)
    }

    public var body: some View {
        VStack(spacing: 0) {
            threadStatusBanner

            if let t = activeThread, !readOnly {
                if isUnassigned && channelInfo?.supports("claim") == true {
                    queueClaimBanner
                } else if isClosed {
                    closedThreadBanner
                } else if supportsQueue && !isMine {
                    assignedOtherBanner
                } else if !t.windowOpen {
                    windowClosedBanner
                }
            }

            Rectangle()
                .fill(AppTheme.divider)
                .frame(height: 0.5)

            // Timeline
            ScrollViewReader { proxy in
                ScrollView {
                    if isLoading && timeline.isEmpty {
                        ProgressView()
                            .padding(.top, 40)
                    } else if timeline.isEmpty {
                        EmptyStateView(
                            icon: "bubble.left.and.bubble.right",
                            title: L("No messages yet")
                        )
                        .padding(.top, 48)
                    } else {
                        LazyVStack(spacing: 8) {
                            ForEach(timeline) { entry in
                                switch entry {
                                case .message(let msg):
                                    messageBubble(msg)
                                        .id(entry.id)
                                case .event(let evt):
                                    eventPill(evt)
                                        .id(entry.id)
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .background(AppTheme.groupedCanvas)
                .onChange(of: timeline.count) { _ in
                    if let last = timeline.last {
                        withAnimation {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
            }

            // Pending attachment preview
            if let fileName = pendingFileName {
                HStack(spacing: 8) {
                    Image(systemName: "paperclip")
                        .foregroundColor(channelColor)
                    Text(fileName)
                        .font(.caption)
                        .lineLimit(1)
                    Spacer()
                    Button(action: clearPendingAttachment) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(AppTheme.chromeSurface)
            }

            if !readOnly && canWrite {
                Rectangle()
                    .fill(AppTheme.divider)
                    .frame(height: 0.5)
                if voiceRecorder.isRecording {
                    ChatVoiceRecordingBar(
                        elapsedSeconds: voiceRecorder.elapsedSeconds,
                        accentColor: channelColor,
                        onCancel: { voiceRecorder.cancel() },
                        onSend: finishAndSendVoiceRecording
                    )
                } else {
                    composerBar
                }
            }
        }
        .background(AppTheme.groupedCanvas)
        .navigationBarTitle(activeThread?.displayPeerName ?? threadId, displayMode: .inline)
        .navigationBarItems(trailing: toolbarMenu)
        .task {
            await loadThread(silent: false)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if Task.isCancelled { break }
                await loadThread(silent: true)
            }
        }
        .onAppear {
            appState.activeExternalThreadKey = AppState.canonicalExternalThreadKey(channel: channelSlug, threadId: threadId)
            ChatNotifications.shared.clearDeliveredForExternalThread(channel: channelSlug, threadId: threadId)
        }
        .onReceive(appState.chatShouldReload) { _ in
            Task { await loadThread(silent: true) }
        }
        .onDisappear {
            let myKey = AppState.canonicalExternalThreadKey(channel: channelSlug, threadId: threadId)
            if appState.activeExternalThreadKey == myKey {
                appState.activeExternalThreadKey = nil
            }
            stopAudioPlayback()
            voiceRecorder.cancel()
            Task { await appState.refreshExternalInbox() }
        }
        .onChange(of: selectedPhotoItem) { newItem in
            guard let item = newItem else { return }
            selectedPhotoItem = nil
            Task {
                if let loaded = await ChatAttachmentLoader.loadPhoto(item) {
                    await MainActor.run {
                        pendingFileData = loaded.data
                        pendingFileName = loaded.fileName
                        pendingFileMime = loaded.mimeType
                    }
                } else {
                    await MainActor.run {
                        errorMessage = L("Could not read the file.")
                    }
                }
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task {
                    let loaded = await ChatAttachmentLoader.loadSecurityScopedFile(url)
                    await MainActor.run {
                        if let loaded {
                            pendingFileData = loaded.data
                            pendingFileName = loaded.fileName
                            pendingFileMime = loaded.mimeType
                        } else {
                            errorMessage = L("Could not read the file.")
                        }
                    }
                }
            case .failure(let error):
                errorMessage = L("Upload error: %@", error.localizedDescription)
            }
        }
        .confirmationDialog(L("Transfer Conversation"), isPresented: $showTransferDialog, titleVisibility: .visible) {
            ForEach(transferableAgents) { agent in
                Button(agent.name) {
                    transferNoteText = ""
                    pendingTransferAgent = agent
                }
            }
            Button(L("Cancel"), role: .cancel) {}
        }
        .alert(L("Transfer Conversation"), isPresented: Binding(
            get: { pendingTransferAgent != nil },
            set: { if !$0 { pendingTransferAgent = nil } }
        ), presenting: pendingTransferAgent) { agent in
            TextField(L("Note (optional)"), text: $transferNoteText)
            Button(L("Transfer")) {
                let note = transferNoteText.trimmingCharacters(in: .whitespacesAndNewlines)
                pendingTransferAgent = nil
                runAction(op: "transfer", targetUserId: agent.id, note: note.isEmpty ? nil : note)
            }
            Button(L("Cancel"), role: .cancel) {
                pendingTransferAgent = nil
            }
        } message: { agent in
            Text(agent.name)
        }
        .sheet(isPresented: $showTemplateSheet) {
            ExternalTemplatePickerSheet(
                templates: templates,
                isLoading: isLoadingTemplates,
                channelColor: channelColor,
                onSend: { template, params in
                    showTemplateSheet = false
                    sendTemplate(template, params: params)
                }
            )
        }
        .sheet(isPresented: Binding(
            get: { shareFileUrl != nil },
            set: { if !$0 { shareFileUrl = nil } }
        )) {
            if let url = shareFileUrl {
                ActivityViewController(activityItems: [url])
            }
        }
        .alert(L("Error"), isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button(L("OK"), role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .overlay {
            if let img = previewImage {
                ImageViewerOverlay(image: img, onDismiss: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        previewImage = nil
                    }
                })
            }
        }
    }

    private var threadStatusBanner: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(channelColor)
                    .frame(width: 24, height: 24)
                Image(systemName: channelIcon)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.white)
            }

            VStack(alignment: .leading, spacing: 1) {
                let chName = channelInfo?.label ?? (activeThread?.channelLabel.isEmpty == false ? activeThread!.channelLabel : channelSlug)
                let accLabel = activeThread?.accountLabel ?? ""
                Text(accLabel.isEmpty ? chName : "\(chName) · \(accLabel)")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)

                Text(statusSummaryText)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if !readOnly,
               activeThread?.status == "unassigned",
               channelInfo?.supports("claim") == true {
                Button(action: { runAction(op: "claim") }) {
                    Text(L("Claim"))
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(channelColor)
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(AppTheme.chromeSurface)
    }

    private var statusSummaryText: String {
        guard let t = activeThread else { return "" }
        if t.status == "unassigned" {
            return L("Waiting in queue")
        }
        if t.status == "closed" {
            return L("Closed")
        }
        if let assigned = t.assignedAgentName, !assigned.isEmpty {
            return L("Assigned to %@", assigned)
        }
        return L("Open")
    }

    private var windowClosedBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.badge.exclamationmark")
                .foregroundColor(.orange)
            Text(L("24-hour reply window is closed. Send a template to re-open."))
                .font(.caption)
                .foregroundColor(.primary)
            Spacer()
            if channelInfo?.supports("templates") == true {
                Button(action: openTemplateSheet) {
                    Text(L("Template"))
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.orange)
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }

    private var queueClaimBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "tray.full.fill")
                .foregroundColor(channelColor)
            Text(L("In queue — claim to reply."))
                .font(.caption)
                .foregroundColor(.primary)
            Spacer()
            Button(action: { runAction(op: "claim") }) {
                Text(L("Claim"))
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(channelColor)
                    .foregroundColor(.white)
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(channelColor.opacity(0.12))
    }

    private var closedThreadBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(.secondary)
            Text(L("Closed"))
                .font(.caption)
                .foregroundColor(.primary)
            Spacer()
            if channelInfo?.supports("templates") == true, activeThread?.accountId.isEmpty == false {
                Button(action: openTemplateSheet) {
                    Text(L("Template"))
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(channelColor)
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(AppTheme.controlFill)
    }

    private var assignedOtherBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "person.fill")
                .foregroundColor(.secondary)
            Text(L("Assigned to another agent"))
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(AppTheme.controlFill)
    }

    @ViewBuilder
    private var toolbarMenu: some View {
        Menu {
            if !readOnly, let ch = channelInfo {
                if ch.supports("claim"), !isMine {
                    Button(action: { runAction(op: "claim") }) {
                        Label(L("Claim"), systemImage: "hand.raised")
                    }
                }
                if ch.supports("transfer"), isMine, !transferableAgents.isEmpty {
                    Button(action: { showTransferDialog = true }) {
                        Label(L("Transfer"), systemImage: "arrow.right.arrow.left")
                    }
                }
                if ch.supports("release"), isMine, activeThread?.status == "assigned" {
                    Button(action: { runAction(op: "release") }) {
                        Label(L("Release to Queue"), systemImage: "tray.and.arrow.up")
                    }
                }
                if ch.supports("close"), isMine, !isClosed {
                    Button(role: .destructive, action: { runAction(op: "close") }) {
                        Label(L("Close Conversation"), systemImage: "checkmark.circle")
                    }
                }
                if ch.supports("templates"), (isMine || isClosed), activeThread?.accountId.isEmpty == false {
                    Button(action: openTemplateSheet) {
                        Label(L("Send Template"), systemImage: "doc.text")
                    }
                }
            }
            Button(action: { Task { await loadThread(silent: false) } }) {
                Label(L("Refresh"), systemImage: "arrow.clockwise")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }

    private var composerBar: some View {
        let supportsAttachments = channelInfo?.supports("attachments") == true
        let supportsTemplates = channelInfo?.supports("templates") == true && activeThread?.accountId.isEmpty == false
        return ChatComposerBar(
            inputText: $inputText,
            selectedPhotoItem: $selectedPhotoItem,
            showFileImporter: $showFileImporter,
            accentColor: channelColor,
            spacing: 8,
            showsAttachments: supportsAttachments,
            showsTemplateButton: supportsTemplates,
            showsVoiceButton: supportsAttachments && !canSendNow,
            isBusy: isSending,
            showsSendSpinner: isSending,
            canSend: canSendNow,
            onOpenTemplates: openTemplateSheet,
            onStartVoiceRecording: {
                voiceRecorder.requestAndStart(
                    beforeStart: stopAudioPlayback,
                    onPermissionDenied: { appState.showMicrophonePermissionAlert = true },
                    onError: { errorMessage = $0 }
                )
            },
            onCameraCaptured: { loaded in
                pendingFileData = loaded.data
                pendingFileName = loaded.fileName
                pendingFileMime = loaded.mimeType
            },
            onCameraPermissionDenied: {
                appState.showCameraPermissionAlert = true
            },
            onAttachmentError: { err in
                errorMessage = err
            },
            onSend: sendMessage
        )
    }

    @ViewBuilder
    private func messageBubble(_ msg: ExternalMessage) -> some View {
        HStack {
            if msg.isOutgoing { Spacer(minLength: 48) }

            VStack(alignment: msg.isOutgoing ? .trailing : .leading, spacing: 4) {
                if msg.isOutgoing, !msg.sender.isEmpty {
                    Text(msg.sender)
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.secondary)
                }

                VStack(alignment: .leading, spacing: 6) {
                    if msg.hasMedia {
                        let mediaKey = msg.mediaId.isEmpty ? msg.id : msg.mediaId
                        if ExternalChannelUi.isImageMedia(msgType: msg.msgType, filename: msg.filename) {
                            if let img = inlineImages[mediaKey] {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxWidth: 220, maxHeight: 220)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .onTapGesture {
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            previewImage = img
                                        }
                                    }
                            } else {
                                Button(action: { openAttachment(msg) }) {
                                    HStack(spacing: 8) {
                                        if loadingImageIds.contains(mediaKey) {
                                            ProgressView()
                                                .scaleEffect(0.8)
                                        } else {
                                            Image(systemName: "photo")
                                                .font(.system(size: 16))
                                        }
                                        Text(attachmentDisplayName(msg))
                                            .font(.footnote.weight(.medium))
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(msg.isOutgoing ? Color.white.opacity(0.2) : AppTheme.controlFill)
                                    .foregroundColor(msg.isOutgoing ? .white : .primary)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .task(id: mediaKey) {
                                    await loadInlineImage(msg)
                                }
                            }
                        } else if ExternalChannelUi.isAudioMedia(msgType: msg.msgType, filename: msg.filename) {
                            let isPlaying = playingAudioId == mediaKey
                            Button(action: { toggleAudioPlayback(msg) }) {
                                HStack(spacing: 10) {
                                    if downloadingMessageId == msg.id {
                                        ProgressView()
                                            .scaleEffect(0.8)
                                            .frame(width: 28, height: 28)
                                    } else {
                                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                            .font(.system(size: 13, weight: .bold))
                                            .foregroundColor(msg.isOutgoing ? channelColor : .white)
                                            .frame(width: 28, height: 28)
                                            .background(Circle().fill(msg.isOutgoing ? Color.white : channelColor))
                                    }
                                    Text(attachmentDisplayName(msg))
                                        .font(.footnote.weight(.medium))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(msg.isOutgoing ? Color.white.opacity(0.2) : AppTheme.controlFill)
                                .foregroundColor(msg.isOutgoing ? .white : .primary)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button(action: { openAttachment(msg) }) {
                                HStack(spacing: 8) {
                                    if downloadingMessageId == msg.id {
                                        ProgressView()
                                            .scaleEffect(0.8)
                                    } else {
                                        Image(systemName: mediaIconName(msg))
                                            .font(.system(size: 16))
                                    }
                                    Text(attachmentDisplayName(msg))
                                        .font(.footnote.weight(.medium))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(msg.isOutgoing ? Color.white.opacity(0.2) : AppTheme.controlFill)
                                .foregroundColor(msg.isOutgoing ? .white : .primary)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .disabled(downloadingMessageId != nil)
                        }
                    }

                    if !msg.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(msg.body)
                            .font(.body)
                            .foregroundColor(msg.isOutgoing ? .white : .primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if !msg.errorDetail.isEmpty {
                        Text(msg.errorDetail)
                            .font(.caption2)
                            .foregroundColor(msg.isOutgoing ? Color.yellow : Color.red)
                    }

                    HStack(spacing: 4) {
                        Text(ExternalChannelUi.shortTimestamp(msg.createdAt))
                            .font(.caption2)
                            .foregroundColor(msg.isOutgoing ? Color.white.opacity(0.8) : .secondary)

                        if msg.isOutgoing, !msg.status.isEmpty {
                            Text(statusSymbol(msg.status))
                                .font(.caption2)
                                .foregroundColor(msg.status.lowercased() == "failed" ? Color.yellow : Color.white.opacity(0.85))
                        }
                    }
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .background(msg.isOutgoing ? channelColor : AppTheme.cardSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(msg.isOutgoing ? Color.clear : AppTheme.cardBorder, lineWidth: 0.5)
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }

            if !msg.isOutgoing { Spacer(minLength: 48) }
        }
    }

    private func eventPill(_ evt: ExternalEvent) -> some View {
        let label = formatEventText(evt)
        let note = evt.note.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(spacing: 5) {
            HStack {
                Spacer()
                Text(label)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color(.systemGray6))
                    .clipShape(Capsule())
                Spacer()
            }
            if !note.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "note.text")
                        .font(.caption2)
                        .foregroundColor(.orange)
                        .padding(.top, 1)
                    Text(note)
                        .font(.caption)
                        .foregroundColor(.primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.orange.opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.orange.opacity(0.35), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .frame(maxWidth: 300)
            }
        }
        .padding(.vertical, 2)
    }

    private func formatEventText(_ evt: ExternalEvent) -> String {
        var parts: [String] = []
        if !evt.actor.isEmpty { parts.append(evt.actor) }
        if !evt.eventType.isEmpty { parts.append(evt.eventType.replacingOccurrences(of: "_", with: " ")) }
        if !evt.target.isEmpty { parts.append("→ \(evt.target)") }
        let ts = ExternalChannelUi.shortTimestamp(evt.createdAt)
        if !ts.isEmpty { parts.append(ts) }
        return parts.joined(separator: " · ")
    }

    private func mediaIconName(_ msg: ExternalMessage) -> String {
        let kind = msg.msgType.lowercased()
        let lowerName = msg.filename.lowercased()
        if kind == "image" || lowerName.hasSuffix(".jpg") || lowerName.hasSuffix(".jpeg") || lowerName.hasSuffix(".png") || lowerName.hasSuffix(".webp") {
            return "photo"
        }
        if kind == "audio" || kind == "voice" { return "waveform" }
        if kind == "video" { return "video" }
        return "doc.fill"
    }

    private func attachmentDisplayName(_ msg: ExternalMessage) -> String {
        let trimmed = msg.filename.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        switch msg.msgType.lowercased() {
        case "image": return L("Image")
        case "audio", "voice": return L("Audio")
        case "video": return L("Video")
        default: return L("Attachment")
        }
    }

    private func statusSymbol(_ status: String) -> String {
        switch status.lowercased() {
        case "read": return "✓✓"
        case "delivered": return "✓✓"
        case "sent": return "✓"
        case "failed": return "!"
        default: return "·"
        }
    }

    private func clearPendingAttachment() {
        pendingFileData = nil
        pendingFileName = nil
        pendingFileMime = nil
    }

    @MainActor
    private func loadThread(silent: Bool) async {
        guard let token = appState.token, !appState.baseUrl.isEmpty else { return }
        if !silent { isLoading = true }
        do {
            let res = try await ApiClient.shared.getExternalThread(
                baseUrl: appState.baseUrl,
                token: token,
                channel: channelSlug,
                threadId: threadId
            )
            self.channelInfo = res.channel ?? self.channelInfo
            self.thread = res.thread ?? self.thread
            self.messages = res.messages ?? []
            self.events = res.events ?? []
            self.isLoading = false
        } catch {
            self.isLoading = false
            if !silent {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func sendMessage() {
        guard let token = appState.token, !appState.baseUrl.isEmpty, canSendNow else { return }
        let rawText = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        let isAudioUpload = (pendingFileMime ?? "").lowercased().hasPrefix("audio/")
        let bodyText = isAudioUpload ? "" : rawText
        let fileData = pendingFileData
        let fileName = pendingFileName
        let mimeType = pendingFileMime
        let nonce = sendNonce

        isSending = true
        Task {
            do {
                _ = try await ApiClient.shared.sendExternalMessage(
                    baseUrl: appState.baseUrl,
                    token: token,
                    channel: channelSlug,
                    threadId: threadId,
                    requestId: nonce,
                    text: bodyText,
                    accountId: activeThread?.accountId,
                    peer: activeThread?.peerId,
                    fileData: fileData,
                    fileName: fileName,
                    mimeType: mimeType
                )
                await MainActor.run {
                    inputText = ""
                    clearPendingAttachment()
                    sendNonce = ExternalChannelUi.newRequestNonce()
                    isSending = false
                }
                await loadThread(silent: true)
            } catch {
                await MainActor.run {
                    isSending = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func sendTemplate(_ template: ExternalTemplate, params: [String]) {
        guard let token = appState.token, !appState.baseUrl.isEmpty else { return }
        isSending = true
        let nonce = ExternalChannelUi.newRequestNonce()
        Task {
            do {
                _ = try await ApiClient.shared.sendExternalMessage(
                    baseUrl: appState.baseUrl,
                    token: token,
                    channel: channelSlug,
                    threadId: threadId,
                    requestId: nonce,
                    accountId: activeThread?.accountId,
                    peer: activeThread?.peerId,
                    template: template.name,
                    language: template.language,
                    variables: params
                )
                await MainActor.run { isSending = false }
                await loadThread(silent: true)
            } catch {
                await MainActor.run {
                    isSending = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func openTemplateSheet() {
        guard let token = appState.token,
              let accountId = activeThread?.accountId, !accountId.isEmpty else { return }
        showTemplateSheet = true
        isLoadingTemplates = true
        Task {
            do {
                let list = try await ApiClient.shared.getExternalTemplates(
                    baseUrl: appState.baseUrl,
                    token: token,
                    channel: channelSlug,
                    accountId: accountId
                )
                await MainActor.run {
                    self.templates = list
                    self.isLoadingTemplates = false
                }
            } catch {
                await MainActor.run {
                    self.templates = []
                    self.isLoadingTemplates = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func runAction(op: String, targetUserId: Int? = nil, note: String? = nil) {
        guard let token = appState.token, !appState.baseUrl.isEmpty else { return }
        Task {
            do {
                _ = try await ApiClient.shared.externalThreadAction(
                    baseUrl: appState.baseUrl,
                    token: token,
                    channel: channelSlug,
                    threadId: threadId,
                    action: op,
                    targetUserId: targetUserId ?? 0,
                    note: note ?? ""
                )
                await loadThread(silent: true)
                await appState.refreshExternalInbox()
            } catch {
                await MainActor.run {
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    @MainActor
    private func loadInlineImage(_ msg: ExternalMessage) async {
        let mid = msg.mediaId.isEmpty ? msg.id : msg.mediaId
        guard inlineImages[mid] == nil,
              !loadingImageIds.contains(mid),
              !failedImageIds.contains(mid),
              let token = appState.token,
              !appState.baseUrl.isEmpty else { return }
        loadingImageIds.insert(mid)
        defer { loadingImageIds.remove(mid) }
        do {
            let file = try await ApiClient.shared.downloadExternalAttachment(
                baseUrl: appState.baseUrl,
                token: token,
                channel: channelSlug,
                mediaId: mid
            )
            if let img = Self.downsampledImage(from: file.data, maxDimension: 1200) {
                if inlineImages.count >= 24, let oldestKey = inlineImages.keys.first {
                    inlineImages.removeValue(forKey: oldestKey)
                }
                inlineImages[mid] = img
            } else {
                failedImageIds.insert(mid)
            }
        } catch is CancellationError {
            return
        } catch {
            failedImageIds.insert(mid)
        }
    }

    private static func downsampledImage(from data: Data, maxDimension: CGFloat) -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxDimension, longest > 0 else { return image }
        let scale = maxDimension / longest
        let target = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    private func stopAudioPlayback() {
        audioPlayer?.stop()
        audioPlayer = nil
        audioPlaybackDelegate = nil
        if playingAudioId != nil {
            playingAudioId = nil
            AudioSessionManager.shared.endVoicemailPlayback()
        }
    }

    private func toggleAudioPlayback(_ msg: ExternalMessage) {
        let mid = msg.mediaId.isEmpty ? msg.id : msg.mediaId
        if playingAudioId == mid {
            stopAudioPlayback()
            return
        }
        stopAudioPlayback()
        guard let token = appState.token, !appState.baseUrl.isEmpty else { return }
        downloadingMessageId = msg.id

        Task {
            do {
                let file = try await ApiClient.shared.downloadExternalAttachment(
                    baseUrl: appState.baseUrl,
                    token: token,
                    channel: channelSlug,
                    mediaId: mid
                )
                await MainActor.run {
                    downloadingMessageId = nil
                    guard AudioSessionManager.shared.beginVoicemailPlayback() else {
                        errorMessage = L("The message could not be played")
                        return
                    }
                    do {
                        let player = try AVAudioPlayer(data: file.data)
                        let delegate = AudioPlaybackDelegate {
                            DispatchQueue.main.async {
                                self.stopAudioPlayback()
                            }
                        }
                        player.delegate = delegate
                        audioPlaybackDelegate = delegate
                        player.prepareToPlay()
                        player.play()
                        audioPlayer = player
                        playingAudioId = mid
                    } catch {
                        AudioSessionManager.shared.endVoicemailPlayback()
                        errorMessage = L("The message could not be played")
                    }
                }
            } catch {
                await MainActor.run {
                    downloadingMessageId = nil
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func finishAndSendVoiceRecording() {
        guard let recorded = voiceRecorder.finish(),
              let token = appState.token,
              !appState.baseUrl.isEmpty else {
            return
        }

        isSending = true
        let nonce = ExternalChannelUi.newRequestNonce()
        Task {
            do {
                _ = try await ApiClient.shared.sendExternalMessage(
                    baseUrl: appState.baseUrl,
                    token: token,
                    channel: channelSlug,
                    threadId: threadId,
                    requestId: nonce,
                    text: "",
                    accountId: activeThread?.accountId,
                    peer: activeThread?.peerId,
                    fileData: recorded.data,
                    fileName: recorded.fileName,
                    mimeType: recorded.mimeType
                )
                await MainActor.run { isSending = false }
                await loadThread(silent: true)
            } catch {
                await MainActor.run {
                    isSending = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func openAttachment(_ msg: ExternalMessage) {
        guard let token = appState.token, !appState.baseUrl.isEmpty else { return }
        let mid = msg.mediaId.isEmpty ? msg.id : msg.mediaId
        if let cached = inlineImages[mid] {
            withAnimation(.easeInOut(duration: 0.2)) {
                previewImage = cached
            }
            return
        }
        downloadingMessageId = msg.id
        Task {
            do {
                let file = try await ApiClient.shared.downloadExternalAttachment(
                    baseUrl: appState.baseUrl,
                    token: token,
                    channel: channelSlug,
                    mediaId: mid
                )
                if file.mimeType.lowercased().hasPrefix("image/"), let img = UIImage(data: file.data) {
                    await MainActor.run {
                        downloadingMessageId = nil
                        withAnimation(.easeInOut(duration: 0.2)) {
                            previewImage = img
                        }
                    }
                    return
                }
                let dir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("aipbx-attachments", isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let cleanName = ApiClient.sanitizeMultipartFileName(file.fileName).replacingOccurrences(of: "/", with: "_")
                let dest = dir.appendingPathComponent("\(msg.id)_\(cleanName)")
                try file.data.write(to: dest, options: .atomic)
                await MainActor.run {
                    downloadingMessageId = nil
                    shareFileUrl = dest
                }
            } catch {
                await MainActor.run {
                    downloadingMessageId = nil
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}

/// Reusable template picker sheet for WhatsApp / template-capable channels.
private struct ExternalTemplatePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let templates: [ExternalTemplate]
    let isLoading: Bool
    let channelColor: Color
    let onSend: (ExternalTemplate, [String]) -> Void

    @State private var selectedId: String = ""
    @State private var paramValues: [String] = []

    private var selectedTemplate: ExternalTemplate? {
        templates.first(where: { $0.id == selectedId }) ?? templates.first
    }

    var body: some View {
        NavigationView {
            Form {
                if isLoading {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                } else if templates.isEmpty {
                    Text(L("No templates available"))
                        .foregroundColor(.secondary)
                } else {
                    Section(header: Text(L("Template"))) {
                        Picker(L("Template"), selection: Binding(
                            get: { selectedTemplate?.id ?? "" },
                            set: { newId in
                                selectedId = newId
                                syncParamFields()
                            }
                        )) {
                            ForEach(templates) { tpl in
                                Text("\(tpl.name) (\(tpl.language))").tag(tpl.id)
                            }
                        }

                        if let body = selectedTemplate?.body, !body.isEmpty {
                            Text(body)
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    }

                    if !paramValues.isEmpty {
                        Section(header: Text(L("Parameters"))) {
                            ForEach(0..<paramValues.count, id: \.self) { idx in
                                TextField(
                                    L("Parameter %@", "\(idx + 1)"),
                                    text: Binding(
                                        get: { idx < paramValues.count ? paramValues[idx] : "" },
                                        set: { if idx < paramValues.count { paramValues[idx] = $0 } }
                                    )
                                )
                            }
                        }
                    }
                }
            }
            .navigationBarTitle(L("Send Template"), displayMode: .inline)
            .navigationBarItems(
                leading: Button(L("Cancel")) { dismiss() },
                trailing: Button(L("Send")) {
                    if let tpl = selectedTemplate {
                        onSend(tpl, paramValues)
                    }
                }
                .disabled(selectedTemplate == nil)
                .foregroundColor(selectedTemplate == nil ? .secondary : channelColor)
            )
            .onAppear {
                if selectedId.isEmpty, let first = templates.first {
                    selectedId = first.id
                }
                syncParamFields()
            }
            .onChange(of: templates.count) { _ in
                if selectedId.isEmpty, let first = templates.first {
                    selectedId = first.id
                }
                syncParamFields()
            }
        }
    }

    private func syncParamFields() {
        let count = ExternalChannelUi.countTemplatePlaceholders(selectedTemplate?.body ?? "")
        if paramValues.count != count {
            paramValues = Array(repeating: "", count: count)
        }
    }
}
