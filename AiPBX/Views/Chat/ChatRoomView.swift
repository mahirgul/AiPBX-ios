import SwiftUI
import PhotosUI
import AVFoundation

public struct ChatRoomView: View {
    @EnvironmentObject private var appState: AppState
    public let conversation: ChatConversation
    public let onOpenRoute: ((AppRoute) -> Void)?

    @State private var messages: [ChatMessage] = []
    @State private var inputText: String = ""
    @State private var isLoadingMessages: Bool = false
    @State private var typingUser: String? = nil
    @State private var showGroupDetails: Bool = false
    @State private var messageToDelete: ChatMessage? = nil
    @State private var deleteError: String? = nil
    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    @State private var showFileImporter: Bool = false
    @State private var isUploading: Bool = false
    @State private var previewImageUrl: URL? = nil
    @State private var isStartingGroupCall: Bool = false
    @StateObject private var voiceRecorder = VoiceNoteRecorder()
    @State private var playingAudioMsgId: Int64? = nil
    @State private var loadingAudioMsgId: Int64? = nil
    @State private var audioPlayer: AVAudioPlayer? = nil
    @State private var audioPlaybackDelegate: AudioPlaybackDelegate? = nil

    public init(conversation: ChatConversation, onOpenRoute: ((AppRoute) -> Void)? = nil) {
        self.conversation = conversation
        self.onOpenRoute = onOpenRoute
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Messages Scroll View
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(messages) { msg in
                            ChatMessageBubbleView(
                                message: msg,
                                isGroup: conversation.isGroup,
                                onDelete: canDelete(msg) ? { messageToDelete = msg } : nil,
                                onImageTap: { url in
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        previewImageUrl = url
                                    }
                                },
                                onJoinCall: (conversation.isGroup && appState.isChatCallsEnabled) ? { callId, isVideo in
                                    startOrJoinGroupCall(video: isVideo && appState.isVideoCallsEnabled, joinCallId: callId)
                                } : nil,
                                isCallEnded: msg.systemCallId.map { endedCallIds.contains($0) } ?? false,
                                onOpenExternal: externalOpenHandler(for: msg),
                                isPlayingAudio: playingAudioMsgId == msg.id,
                                isLoadingAudio: loadingAudioMsgId == msg.id,
                                onToggleAudio: { toggleAudioPlayback(msg) }
                            )
                            .id(msg.id)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
                .scrollDismissesKeyboard(.interactively)
                .background(AppTheme.groupedCanvas)
                .onChange(of: messages.count) { _ in
                    if let last = messages.last {
                        withAnimation {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
            }

            if isUploading {
                HStack(spacing: 8) {
                    ProgressView()
                        .scaleEffect(0.8)
                    Text(L("Preparing and uploading the file..."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(AppTheme.chromeSurface)
            }

            // Typing Indicator Banner
            if let typing = typingUser {
                HStack(spacing: 6) {
                    Text(L("%@ is typing...", "\(typing)"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .italic()
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .background(AppTheme.chromeSurface)
            }

            Rectangle()
                .fill(AppTheme.divider)
                .frame(height: 0.5)

            // Input Bar (hidden for read-only app notice conversations)
            if conversation.isAppNotice {
                HStack(spacing: 8) {
                    Image(systemName: "bell.fill")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(L("This conversation only receives app notifications."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(AppTheme.chromeSurface)
            } else if voiceRecorder.isRecording {
                ChatVoiceRecordingBar(
                    elapsedSeconds: voiceRecorder.elapsedSeconds,
                    accentColor: AppTheme.brand,
                    onCancel: { voiceRecorder.cancel() },
                    onSend: finishAndSendVoiceNote
                )
            } else {
                let hasText = !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let canSend = hasText && !isUploading
                ChatComposerBar(
                    inputText: $inputText,
                    selectedPhotoItem: $selectedPhotoItem,
                    showFileImporter: $showFileImporter,
                    accentColor: AppTheme.brand,
                    accentSoftFill: AppTheme.brandSoft,
                    accentBorderOpacity: 0.18,
                    spacing: 10,
                    showsVoiceButton: !hasText,
                    isBusy: isUploading,
                    showsSendSpinner: isUploading,
                    canSend: canSend,
                    onInputChanged: { newVal in
                        ChatWebSocketManager.shared.sendTyping(conversationId: conversation.id, isTyping: !newVal.isEmpty)
                    },
                    onStartVoiceRecording: {
                        voiceRecorder.requestAndStart(
                            beforeStart: stopAudioPlayback,
                            onPermissionDenied: { appState.showMicrophonePermissionAlert = true },
                            onError: { deleteError = $0 }
                        )
                    },
                    onCameraCaptured: { loaded in
                        Task {
                            await uploadAndSend(fileData: loaded.data, fileName: loaded.fileName, mimeType: loaded.mimeType)
                        }
                    },
                    onCameraPermissionDenied: {
                        appState.showCameraPermissionAlert = true
                    },
                    onAttachmentError: { err in
                        deleteError = err
                    },
                    onSend: sendCurrentMessage
                )
            }
        }
        .background(AppTheme.groupedCanvas)
        .navigationBarTitle(conversation.displayTitle, displayMode: .inline)
        .navigationBarItems(trailing: groupDetailsButton)
        .onAppear {
            appState.activeConversationId = conversation.id
            ChatNotifications.shared.clearDeliveredForConversation(conversation.id)
            loadMessages()
        }
        .onDisappear {
            appState.activeConversationId = nil
            stopAudioPlayback()
            voiceRecorder.cancel()
        }
        .sheet(isPresented: $showGroupDetails) {
            NavigationView {
                GroupDetailsView(conversation: conversation)
                    .environmentObject(appState)
            }
        }
        .onChange(of: selectedPhotoItem) { newItem in
            guard let item = newItem else { return }
            selectedPhotoItem = nil
            Task {
                if let loaded = await ChatAttachmentLoader.loadPhoto(item) {
                    await uploadAndSend(fileData: loaded.data, fileName: loaded.fileName, mimeType: loaded.mimeType)
                } else {
                    await MainActor.run {
                        deleteError = L("Could not read the file.")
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
                    if let loaded = await ChatAttachmentLoader.loadSecurityScopedFile(url) {
                        await uploadAndSend(fileData: loaded.data, fileName: loaded.fileName, mimeType: loaded.mimeType)
                    } else {
                        await MainActor.run {
                            deleteError = L("Could not read the file.")
                        }
                    }
                }
            case .failure(let error):
                deleteError = L("Upload error: %@", error.localizedDescription)
            }
        }
        .onReceive(appState.chatMessageReceived) { msg in
            receive(msg)
        }
        .onReceive(appState.chatMessageDeleted) { event in
            guard event.conversationId == conversation.id else { return }
            markDeleted(event.messageId)
        }
        .onReceive(appState.chatShouldReload) { _ in
            loadMessages(silent: true)
        }
        .alert(L("Delete message"), isPresented: Binding(
            get: { messageToDelete != nil },
            set: { if !$0 { messageToDelete = nil } }
        ), presenting: messageToDelete) { msg in
            Button(L("Delete"), role: .destructive) { deleteMessage(msg) }
            Button(L("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(L("Delete this message for everyone in the chat?"))
        }
        .alert(L("Error"), isPresented: Binding(
            get: { deleteError != nil },
            set: { if !$0 { deleteError = nil } }
        )) {
            Button(L("OK"), role: .cancel) {}
        } message: {
            Text(deleteError ?? "")
        }
        .overlay {
            if let url = previewImageUrl {
                ImageViewerOverlay(imageUrl: url, onDismiss: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        previewImageUrl = nil
                    }
                })
            }
        }
    }

    /// Only the sender can delete a message, and only one the server has stored.
    private func canDelete(_ msg: ChatMessage) -> Bool {
        return (msg.isMe ?? false) && !msg.isSystem && !(msg.isDeleted ?? false) && !msg.isLocal
    }

    private func deleteMessage(_ msg: ChatMessage) {
        guard let token = appState.token else { return }
        let baseUrl = appState.baseUrl
        Task { @MainActor in
            do {
                try await ApiClient.shared.deleteChatMessage(baseUrl: baseUrl, token: token, messageId: msg.id)
                // The "message_deleted" event follows; do not wait for it.
                markDeleted(msg.id)
            } catch {
                deleteError = error.localizedDescription
            }
        }
    }

    private func markDeleted(_ messageId: Int64) {
        if let idx = messages.firstIndex(where: { $0.id == messageId }) {
            messages[idx] = messages[idx].markedDeleted()
        }
    }

    /// A live message: the server's copy of one just sent here replaces the
    /// local one (it carries the real id, so it can be deleted).
    private func receive(_ msg: ChatMessage) {
        guard msg.conversationId == conversation.id,
              !messages.contains(where: { $0.id == msg.id }) else { return }
        if (msg.isMe ?? false),
           let idx = messages.firstIndex(where: {
               $0.isLocal && (
                   ($0.attachmentUrl != nil && $0.attachmentUrl == msg.attachmentUrl) ||
                   ($0.attachmentUrl == nil && $0.message == msg.message)
               )
           }) {
            messages[idx] = msg
            return
        }
        messages.append(msg)
        if !(msg.isMe ?? false) {
            ChatWebSocketManager.shared.markAsRead(conversationId: conversation.id, lastMessageId: msg.id)
        }
    }

    private var endedCallIds: Set<Int64> {
        var ids = Set<Int64>()
        for m in messages where m.isSystem && m.systemEvent == "call_ended" {
            if let cid = m.systemCallId {
                ids.insert(cid)
            }
        }
        return ids
    }

    private var isInCall: Bool {
        appState.callStatus != .idle && appState.callStatus != .ended
    }

    @ViewBuilder
    private var groupDetailsButton: some View {
        if conversation.isGroup {
            HStack(spacing: 14) {
                if appState.isChatCallsEnabled {
                    Button(action: { startOrJoinGroupCall(video: false, joinCallId: nil) }) {
                        Image(systemName: "phone.fill")
                    }
                    .disabled(isStartingGroupCall || isInCall)
                    .accessibilityLabel(L("Start group voice call"))
                    if appState.isVideoCallsEnabled {
                        Button(action: { startOrJoinGroupCall(video: true, joinCallId: nil) }) {
                            Image(systemName: "video.fill")
                        }
                        .disabled(isStartingGroupCall || isInCall)
                        .accessibilityLabel(L("Start group video call"))
                    }
                }
                Button(action: { showGroupDetails = true }) {
                    Image(systemName: "info.circle")
                }
            }
        }
    }

    private func startOrJoinGroupCall(video: Bool, joinCallId: Int64?) {
        guard appState.isChatCallsEnabled,
              !isStartingGroupCall,
              !isInCall,
              let token = appState.token else { return }
        let wantVideo = video && appState.isVideoCallsEnabled
        let baseUrl = appState.baseUrl
        isStartingGroupCall = true
        Task { @MainActor in
            defer { isStartingGroupCall = false }
            do {
                let res = try await ApiClient.shared.startOrJoinChatCall(
                    baseUrl: baseUrl,
                    token: token,
                    conversationId: conversation.id,
                    video: wantVideo,
                    joinCallId: joinCallId
                )
                if let call = res.call, let dial = call.dial, !dial.isEmpty {
                    appState.makeCall(to: dial, withVideo: call.video && appState.isVideoCallsEnabled)
                }
            } catch {
                deleteError = error.localizedDescription
            }
        }
    }

    private func externalOpenHandler(for msg: ChatMessage) -> (() -> Void)? {
        guard let onOpenRoute,
              let slug = msg.appNoticeSlug,
              let focus = msg.appNoticeFocus,
              (msg.isMobileInboxNotice || appState.externalChannels.contains(where: { $0.slug == slug })) else {
            return nil
        }
        return {
            let match = appState.externalThreads.first(where: {
                AppState.canonicalExternalThreadKey(channel: $0.channel, threadId: $0.threadId)
                    == AppState.canonicalExternalThreadKey(channel: slug, threadId: focus)
            })
            onOpenRoute(.externalThread(channel: slug, threadId: focus, initialThread: match))
        }
    }

    private func loadMessages(silent: Bool = false) {
        guard let token = appState.token else { return }
        if !silent {
            isLoadingMessages = true
        }

        Task {
            do {
                let msgs = try await ApiClient.shared.getChatMessages(baseUrl: appState.baseUrl, token: token, convId: conversation.id)
                await MainActor.run {
                    self.messages = msgs
                    self.isLoadingMessages = false
                    self.markRead()
                }
            } catch {
                await MainActor.run {
                    self.isLoadingMessages = false
                }
            }
        }
    }

    private func uploadAndSend(fileData: Data, fileName: String, mimeType: String, includeInputCaption: Bool = true) async {
        guard let token = appState.token else { return }
        await MainActor.run { isUploading = true }
        let captionText = includeInputCaption ? inputText.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        do {
            let uploaded = try await ApiClient.shared.uploadChatFile(
                baseUrl: appState.baseUrl,
                token: token,
                fileData: fileData,
                fileName: fileName,
                mimeType: mimeType
            )
            let fallbackType = mimeType.hasPrefix("image/") ? "image" : (mimeType.hasPrefix("audio/") ? "audio" : "file")
            let msgType = uploaded.msgType ?? fallbackType
            let url = uploaded.attachmentUrl ?? ""
            let name = uploaded.fileName ?? fileName
            let size = uploaded.fileSize ?? Int64(fileData.count)
            let mime = uploaded.mimeType ?? mimeType

            let serverId = try await ApiClient.shared.sendChatAttachment(
                baseUrl: appState.baseUrl,
                token: token,
                convId: conversation.id,
                msgType: msgType,
                message: captionText,
                attachmentUrl: url,
                fileName: name,
                fileSize: size,
                mimeType: mime
            )

            await MainActor.run {
                self.isUploading = false
                if includeInputCaption {
                    self.inputText = ""
                }

                if serverId > 0 && !self.messages.contains(where: { $0.id == serverId }) {
                    let myExt = appState.userProfile?.extensionNumber ?? ""
                    let myName = appState.userProfile?.displayName ?? L("You")
                    let df = DateFormatter()
                    df.dateFormat = "yyyy-MM-dd HH:mm:ss"
                    let nowStr = df.string(from: Date())

                    let savedMsg = ChatMessage(
                        id: serverId,
                        conversationId: conversation.id,
                        senderExt: myExt,
                        senderName: myName,
                        msgType: msgType,
                        message: captionText.isEmpty ? nil : captionText,
                        attachmentUrl: url,
                        fileName: name,
                        fileSize: size,
                        mimeType: mime,
                        createdAt: nowStr,
                        isMe: true,
                        systemEvent: nil,
                        systemMeta: nil,
                        isLocal: false
                    )
                    self.messages.append(savedMsg)
                }
            }
        } catch {
            await MainActor.run {
                self.isUploading = false
                self.deleteError = L("Upload error: %@", error.localizedDescription)
            }
        }
    }

    private func sendCurrentMessage() {
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let token = appState.token, !appState.baseUrl.isEmpty else { return }

        inputText = ""

        // Optimistic local append with negative temporary id
        let localId = -Int64(Date().timeIntervalSince1970 * 1000)
        let myExt = appState.userProfile?.extensionNumber ?? ""
        let myName = appState.userProfile?.displayName ?? L("You")
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let nowStr = df.string(from: Date())

        let optimisticMsg = ChatMessage(
            id: localId,
            conversationId: conversation.id,
            senderExt: myExt,
            senderName: myName,
            msgType: "text",
            message: text,
            attachmentUrl: nil,
            fileName: nil,
            fileSize: nil,
            mimeType: nil,
            createdAt: nowStr,
            isMe: true,
            systemEvent: nil,
            systemMeta: nil,
            isLocal: true
        )
        messages.append(optimisticMsg)

        let baseUrl = appState.baseUrl
        let convId = conversation.id
        Task { @MainActor in
            do {
                let serverId = try await ApiClient.shared.sendChatText(
                    baseUrl: baseUrl,
                    token: token,
                    convId: convId,
                    text: text
                )
                if serverId > 0 {
                    if self.messages.contains(where: { $0.id == serverId }) {
                        self.messages.removeAll { $0.id == localId }
                    } else if let idx = self.messages.firstIndex(where: { $0.id == localId }) {
                        self.messages[idx] = ChatMessage(
                            id: serverId,
                            conversationId: convId,
                            senderExt: myExt,
                            senderName: myName,
                            msgType: "text",
                            message: text,
                            attachmentUrl: nil,
                            fileName: nil,
                            fileSize: nil,
                            mimeType: nil,
                            createdAt: nowStr,
                            isMe: true,
                            systemEvent: nil,
                            systemMeta: nil,
                            isLocal: false
                        )
                    }
                }
            } catch {
                self.messages.removeAll { $0.id == localId }
                if self.inputText.isEmpty {
                    self.inputText = text
                }
                self.deleteError = error.localizedDescription
            }
        }
    }

    private func finishAndSendVoiceNote() {
        guard let recorded = voiceRecorder.finish() else {
            return
        }
        Task {
            await uploadAndSend(
                fileData: recorded.data,
                fileName: recorded.fileName,
                mimeType: recorded.mimeType,
                includeInputCaption: false
            )
        }
    }

    private func stopAudioPlayback() {
        audioPlayer?.stop()
        audioPlayer = nil
        audioPlaybackDelegate = nil
        if playingAudioMsgId != nil {
            playingAudioMsgId = nil
            AudioSessionManager.shared.endVoicemailPlayback()
        }
    }

    private func toggleAudioPlayback(_ msg: ChatMessage) {
        if playingAudioMsgId == msg.id {
            stopAudioPlayback()
            return
        }
        stopAudioPlayback()
        guard let rawUrl = msg.attachmentUrl,
              let fullUrl = ApiClient.shared.pinnedMediaUrl(from: rawUrl, baseUrl: appState.baseUrl),
              let token = appState.token else {
            return
        }
        loadingAudioMsgId = msg.id
        Task {
            do {
                let data = try await ApiClient.shared.fetchMediaData(
                    from: fullUrl.absoluteString,
                    baseUrl: appState.baseUrl,
                    token: token
                )
                await MainActor.run {
                    loadingAudioMsgId = nil
                    guard AudioSessionManager.shared.beginVoicemailPlayback() else {
                        deleteError = L("The message could not be played")
                        return
                    }
                    do {
                        let player = try AVAudioPlayer(data: data)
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
                        playingAudioMsgId = msg.id
                    } catch {
                        AudioSessionManager.shared.endVoicemailPlayback()
                        deleteError = L("The message could not be played")
                    }
                }
            } catch {
                await MainActor.run {
                    loadingAudioMsgId = nil
                    deleteError = error.localizedDescription
                }
            }
        }
    }

    private func markRead() {
        if let lastId = messages.last(where: { $0.id > 0 })?.id {
            if ChatWebSocketManager.shared.isConnected {
                ChatWebSocketManager.shared.markAsRead(conversationId: conversation.id, lastMessageId: lastId)
            } else if let token = appState.token, !token.isEmpty, !appState.baseUrl.isEmpty {
                let baseUrl = appState.baseUrl
                let convId = conversation.id
                Task {
                    try? await ApiClient.shared.markChatRead(
                        baseUrl: baseUrl,
                        token: token,
                        convId: convId,
                        lastMessageId: lastId
                    )
                }
            }
        }
        if let idx = appState.conversations.firstIndex(where: { $0.id == conversation.id }) {
            appState.conversations[idx].unreadCount = 0
        }
        appState.syncAppBadge()
    }
}
