import SwiftUI
import UIKit

public struct ChatMessageBubbleView: View {
    @EnvironmentObject private var appState: AppState
    public let message: ChatMessage
    public let isGroup: Bool
    /// Set for the user's own messages that can be deleted.
    public let onDelete: (() -> Void)?
    /// Set when an image in the bubble is tapped.
    public let onImageTap: ((URL) -> Void)?
    /// Set when a group call card's Join button is tapped (callId, isVideo).
    public let onJoinCall: ((Int64, Bool) -> Void)?
    /// True when the call referenced by this call_started system event has already ended.
    public let isCallEnded: Bool
    /// Optional deep-link action for `app_notice` bubbles pointing to an External Inbox thread.
    public let onOpenExternal: (() -> Void)?
    /// Inline audio playback state for `audio` chat messages.
    public let isPlayingAudio: Bool
    public let isLoadingAudio: Bool
    public let onToggleAudio: (() -> Void)?

    @State private var thumbnailImage: UIImage? = nil
    @State private var loadedThumbnailUrl: URL? = nil
    @State private var thumbnailFailed: Bool = false
    @State private var isDownloadingFile: Bool = false
    @State private var sharedAttachmentItem: SharedAttachmentItem? = nil
    @State private var activeAttachmentDir: URL? = nil
    @State private var downloadError: String? = nil
    @State private var fallbackPreviewItem: PreviewUrlItem? = nil

    private struct SharedAttachmentItem: Identifiable {
        let id = UUID()
        let url: URL
    }

    private struct PreviewUrlItem: Identifiable {
        let id = UUID()
        let url: URL
    }

    public init(
        message: ChatMessage,
        isGroup: Bool = false,
        onDelete: (() -> Void)? = nil,
        onImageTap: ((URL) -> Void)? = nil,
        onJoinCall: ((Int64, Bool) -> Void)? = nil,
        isCallEnded: Bool = false,
        onOpenExternal: (() -> Void)? = nil,
        isPlayingAudio: Bool = false,
        isLoadingAudio: Bool = false,
        onToggleAudio: (() -> Void)? = nil
    ) {
        self.message = message
        self.isGroup = isGroup
        self.onDelete = onDelete
        self.onImageTap = onImageTap
        self.onJoinCall = onJoinCall
        self.isCallEnded = isCallEnded
        self.onOpenExternal = onOpenExternal
        self.isPlayingAudio = isPlayingAudio
        self.isLoadingAudio = isLoadingAudio
        self.onToggleAudio = onToggleAudio
    }

    private var isDeleted: Bool {
        return message.isDeleted ?? false
    }

    private var isMe: Bool {
        return message.isMe ?? false
    }

    private var senderColor: Color {
        let colors: [Color] = [
            AppTheme.brand,
            Color(red: 0.08, green: 0.62, blue: 0.58),
            Color(red: 0.36, green: 0.42, blue: 0.84),
            AppTheme.callGreen,
            AppTheme.warningAmber,
            Color(red: 0.78, green: 0.31, blue: 0.39)
        ]
        var hash: UInt64 = 5381
        for byte in message.senderName.lowercased().utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return colors[Int(hash % UInt64(colors.count))]
    }

    private var attachmentFullUrl: URL? {
        guard let raw = message.attachmentUrl, !raw.isEmpty else { return nil }
        return ApiClient.shared.pinnedMediaUrl(from: raw, baseUrl: appState.baseUrl)
    }

    public var body: some View {
        if message.isSystem {
            if message.systemEvent == "call_started", let callId = message.systemCallId {
                let isVideo = message.systemCallIsVideo
                HStack {
                    Spacer()
                    HStack(spacing: 10) {
                        Image(systemName: isVideo ? "video.fill" : "phone.fill")
                            .foregroundColor(isCallEnded ? .secondary : .green)
                        Text(message.message ?? (isVideo ? L("Group video call started") : L("Group voice call started")))
                            .font(.caption.weight(.medium))
                            .foregroundColor(.primary)
                        if !isCallEnded, let onJoin = onJoinCall {
                            Button(L("Join")) {
                                onJoin(callId, isVideo)
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.green)
                            .foregroundColor(.white)
                            .cornerRadius(10)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(.systemGray5))
                    .cornerRadius(14)
                    Spacer()
                }
                .padding(.vertical, 4)
            } else {
                // System Notification Bubble
                HStack {
                    Spacer()
                    VStack(spacing: 6) {
                        Text(message.displaySystemText)
                            .font(.caption)
                            .foregroundColor(message.isAppNotice ? .primary : .secondary)
                            .multilineTextAlignment(.center)
                        if message.isAppNotice, let openExternal = onOpenExternal {
                            Button(L("Open")) {
                                openExternal()
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(AppTheme.brand)
                            .foregroundColor(.white)
                            .clipShape(Capsule())
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, message.isAppNotice ? 8 : 4)
                    .background(Color(.systemGray5))
                    .cornerRadius(12)
                    Spacer()
                }
                .padding(.vertical, 4)
            }
        } else {
            // Normal Chat Message Bubble
            HStack {
                if isMe { Spacer(minLength: 50) }

                VStack(alignment: isMe ? .trailing : .leading, spacing: 3) {
                    // Sender Name (in groups, if not me)
                    if isGroup && !isMe {
                        Text(message.senderName)
                            .font(.caption2.bold())
                            .foregroundColor(senderColor)
                            .padding(.horizontal, 4)
                    }

                    // Message Content Container
                    VStack(alignment: .leading, spacing: 4) {
                        if isDeleted {
                            Text(L("🚫 This message was deleted"))
                                .font(.system(size: 14))
                                .italic()
                                .foregroundColor(.secondary)
                        } else {
                            if message.msgType == "image" {
                                if let url = attachmentFullUrl {
                                    Group {
                                        if let uiImage = thumbnailImage {
                                            Image(uiImage: uiImage)
                                                .resizable()
                                                .scaledToFit()
                                                .frame(maxWidth: 220, maxHeight: 220)
                                                .cornerRadius(10)
                                                .onTapGesture {
                                                    if let onImageTap = onImageTap {
                                                        onImageTap(url)
                                                    } else {
                                                        fallbackPreviewItem = PreviewUrlItem(url: url)
                                                    }
                                                }
                                        } else if thumbnailFailed {
                                            Text(L("Could not load the photo"))
                                                .font(.caption)
                                                .foregroundColor(isMe ? .white.opacity(0.8) : .secondary)
                                        } else {
                                            ProgressView()
                                                .frame(width: 120, height: 80)
                                        }
                                    }
                                    .task(id: url) {
                                        await loadThumbnail(url: url)
                                    }
                                } else {
                                    Text(L("Could not load the photo"))
                                        .font(.caption)
                                        .foregroundColor(isMe ? .white.opacity(0.8) : .secondary)
                                }
                            }

                            if let text = message.message, !text.isEmpty {
                                Text(text)
                                    .font(.system(size: 15))
                                    .foregroundColor(isMe ? .white : .primary)
                            }
                        }

                        // Inline audio / file attachment preview if present
                        let isAudioAttachment = !isDeleted && attachmentFullUrl != nil &&
                            ExternalChannelUi.isAudioMedia(msgType: message.msgType, filename: message.fileName ?? "")
                        if isAudioAttachment, let onToggleAudio {
                            Button(action: onToggleAudio) {
                                HStack(spacing: 10) {
                                    if isLoadingAudio {
                                        ProgressView()
                                            .scaleEffect(0.8)
                                            .frame(width: 28, height: 28)
                                    } else {
                                        Image(systemName: isPlayingAudio ? "pause.fill" : "play.fill")
                                            .font(.system(size: 13, weight: .bold))
                                            .foregroundColor(isMe ? AppTheme.brand : .white)
                                            .frame(width: 28, height: 28)
                                            .background(Circle().fill(isMe ? Color.white : AppTheme.brand))
                                    }
                                    Text((message.fileName?.isEmpty == false) ? message.fileName! : L("Audio"))
                                        .font(.footnote.weight(.medium))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(isMe ? Color.white.opacity(0.2) : AppTheme.controlFill)
                                .foregroundColor(isMe ? .white : .primary)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        } else if !isDeleted, let fileName = message.fileName, message.msgType != "image" {
                            Button(action: {
                                Task {
                                    await downloadAndShareAttachment(fileName: fileName)
                                }
                            }) {
                                HStack(spacing: 6) {
                                    if isDownloadingFile {
                                        ProgressView()
                                            .scaleEffect(0.7)
                                    } else {
                                        Image(systemName: isAudioAttachment ? "waveform" : "doc.fill")
                                    }
                                    Text(fileName)
                                        .font(.caption)
                                        .lineLimit(1)
                                }
                                .foregroundColor(isMe ? .white.opacity(0.9) : .blue)
                                .padding(.top, 2)
                            }
                            .buttonStyle(PlainButtonStyle())
                            .disabled(isDownloadingFile || attachmentFullUrl == nil)
                        }
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .background(isDeleted ? AppTheme.controlFill : (isMe ? AppTheme.brand : AppTheme.cardSurface))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(isMe || isDeleted ? Color.clear : AppTheme.cardBorder, lineWidth: 0.5)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .modifier(DeleteMessageMenu(onDelete: isDeleted ? nil : onDelete))

                    // Timestamp
                    Text(formatTime(message.createdAt))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 4)
                }

                if !isMe { Spacer(minLength: 50) }
            }
            .padding(.vertical, 2)
            .sheet(item: $sharedAttachmentItem, onDismiss: {
                if let dir = activeAttachmentDir {
                    activeAttachmentDir = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                        try? FileManager.default.removeItem(at: dir)
                    }
                }
            }) { item in
                ShareSheet(activityItems: [item.url])
            }
            .fullScreenCover(item: $fallbackPreviewItem) { item in
                ImageViewerOverlay(imageUrl: item.url, onDismiss: {
                    fallbackPreviewItem = nil
                })
            }
            .alert(L("Error"), isPresented: Binding(
                get: { downloadError != nil },
                set: { if !$0 { downloadError = nil } }
            )) {
                Button(L("OK"), role: .cancel) {}
            } message: {
                Text(downloadError ?? "")
            }
        }
    }

    @MainActor
    private func loadThumbnail(url: URL) async {
        guard loadedThumbnailUrl != url else { return }
        thumbnailImage = nil
        thumbnailFailed = false
        do {
            let data = try await ApiClient.shared.fetchMediaData(
                from: url.absoluteString,
                baseUrl: appState.baseUrl,
                token: appState.token
            )
            if let uiImage = UIImage(data: data) {
                thumbnailImage = uiImage
                loadedThumbnailUrl = url
            } else {
                thumbnailFailed = true
            }
        } catch is CancellationError {
            // Keep loading state when SwiftUI cancels an off-screen cell task.
        } catch {
            thumbnailFailed = true
        }
    }

    @MainActor
    private func downloadAndShareAttachment(fileName: String) async {
        guard !isDownloadingFile, let url = attachmentFullUrl else { return }
        isDownloadingFile = true
        defer { isDownloadingFile = false }

        do {
            let data = try await ApiClient.shared.fetchMediaData(
                from: url.absoluteString,
                baseUrl: appState.baseUrl,
                token: appState.token
            )
            let safeName = sanitizedAttachmentFileName(fileName)
            let baseDir = FileManager.default.temporaryDirectory.appendingPathComponent("aipbx-attachments", isDirectory: true)
            let itemDir = baseDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: itemDir, withIntermediateDirectories: true)
            let destUrl = itemDir.appendingPathComponent(safeName)
            guard destUrl.standardizedFileURL.path.hasPrefix(itemDir.standardizedFileURL.path + "/") else {
                throw ApiError.custom(L("Could not read the file."))
            }
            try data.write(to: destUrl, options: .atomic)
            activeAttachmentDir = itemDir
            sharedAttachmentItem = SharedAttachmentItem(url: destUrl)
        } catch is CancellationError {
            return
        } catch {
            downloadError = error.localizedDescription
        }
    }

    private func sanitizedAttachmentFileName(_ rawName: String) -> String {
        let leaf = (rawName as NSString).lastPathComponent
        let forbidden = CharacterSet(charactersIn: "/\\:\0")
        let cleaned = leaf.components(separatedBy: forbidden)
            .joined(separator: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\r\n"))
        return (cleaned.isEmpty || cleaned == "." || cleaned == "..") ? "attachment" : cleaned
    }

    private func formatTime(_ rawDate: String) -> String {
        // Formats "2026-09-15 14:30:00" to "14:30"
        let parts = rawDate.split(separator: " ")
        if parts.count >= 2 {
            let timeParts = parts[1].split(separator: ":")
            if timeParts.count >= 2 {
                return "\(timeParts[0]):\(timeParts[1])"
            }
        }
        return rawDate
    }
}

/// Long press on an own message: "Delete message". No menu otherwise.
private struct DeleteMessageMenu: ViewModifier {
    let onDelete: (() -> Void)?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let onDelete = onDelete {
            content.contextMenu {
                Button(role: .destructive, action: onDelete) {
                    Label(L("Delete message"), systemImage: "trash")
                }
            }
        } else {
            content
        }
    }
}
