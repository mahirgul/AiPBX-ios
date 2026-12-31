import Foundation
import UIKit
import UserNotifications

/// Chat message notifications posted from the live chat connection. Each one
/// carries a "Reply" text field: the answer is sent over the chat REST API
/// without opening the app (the same as Android's ChatNotifications).
public final class ChatNotifications {
    public static let shared = ChatNotifications()

    public static let categoryId = "CHAT_MESSAGE"
    public static let externalCategoryId = "EXTERNAL_MESSAGE"
    public static let replyActionId = "CHAT_REPLY"

    private static let keyConversationId = "conversation_id"
    private static let keyTitle = "chat_title"
    private static let keyExternalChannel = "external_channel"
    private static let keyExternalThreadId = "external_thread_id"

    public enum NotificationTarget: Equatable {
        case chat(conversationId: Int)
        case externalThread(channel: String, threadId: String)
        case voicemail
    }

    private init() {}

    /// Extracts the deep-link destination from either a remote APNs push or a local notification.
    public static func parseNotificationTarget(from userInfo: [AnyHashable: Any]) -> NotificationTarget? {
        func str(_ key: String) -> String {
            if let s = userInfo[key] as? String {
                return s.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let n = userInfo[key] as? NSNumber {
                return n.stringValue
            }
            return ""
        }
        let action = str("action")
        if action == "voicemail" {
            return .voicemail
        }
        var extChannel = str(keyExternalChannel)
        var extThreadId = str(keyExternalThreadId)
        if action == "external_message" {
            if extChannel.isEmpty { extChannel = str("channel") }
            if extThreadId.isEmpty { extThreadId = str("thread_id") }
        }
        if !extChannel.isEmpty && !extThreadId.isEmpty {
            return .externalThread(channel: extChannel, threadId: extThreadId)
        }
        if let n = userInfo[keyConversationId] as? NSNumber, n.intValue > 0 {
            return .chat(conversationId: n.intValue)
        }
        if let s = userInfo[keyConversationId] as? String, let id = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)), id > 0 {
            return .chat(conversationId: id)
        }
        return nil
    }

    /// Registers notification categories. Called at launch and again when the app language changes.
    @MainActor
    public func registerCategory() {
        let reply = UNTextInputNotificationAction(
            identifier: Self.replyActionId,
            title: L("Reply"),
            options: [.authenticationRequired],
            textInputButtonTitle: L("Reply"),
            textInputPlaceholder: L("Message")
        )
        let chatCategory = UNNotificationCategory(
            identifier: Self.categoryId,
            actions: [reply],
            intentIdentifiers: [],
            options: []
        )
        let externalCategory = UNNotificationCategory(
            identifier: Self.externalCategoryId,
            actions: [],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([chatCategory, externalCategory])
    }

    private func requestId(_ convId: Int) -> String { "chat_\(convId)" }

    @MainActor
    public func show(message: ChatMessage, conversation: ChatConversation?) {
        let isGroup = conversation?.isGroup ?? false
        let title = isGroup ? (conversation?.displayTitle ?? message.senderName) : message.senderName

        var preview = message.message ?? ""
        if message.msgType == "image" {
            preview = "📷"
        } else if message.msgType == "file" {
            preview = "📎 " + (message.fileName ?? "")
        }
        let body = isGroup ? "\(message.senderName): \(preview)" : preview

        post(convId: message.conversationId, title: title, body: body, silent: false, allowReply: !message.isAppNotice)
    }

    @MainActor
    public func showExternal(channel: String, threadId: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = Self.externalCategoryId
        let safeThread = "\(channel)_\(threadId)".replacingOccurrences(of: "[^A-Za-z0-9._:-]", with: "_", options: .regularExpression)
        content.threadIdentifier = "ext_\(safeThread)"
        content.userInfo = [
            "action": "external_message",
            Self.keyExternalChannel: channel,
            Self.keyExternalThreadId: threadId,
            Self.keyTitle: title
        ]

        let reqId = "ext_\(safeThread)_\(UUID().uuidString.prefix(8))"
        let request = UNNotificationRequest(identifier: reqId, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error = error {
                AppLogManager.shared.warn("ChatNotifications", "Could not post external notification: \(error.localizedDescription)")
            }
        }
    }

    @MainActor
    private func post(convId: Int, title: String, body: String, silent: Bool, allowReply: Bool = true) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = silent ? nil : .default
        if allowReply {
            content.categoryIdentifier = Self.categoryId
        }
        content.threadIdentifier = "conv_\(convId)"
        content.userInfo = [Self.keyConversationId: convId, Self.keyTitle: title]

        let request = UNNotificationRequest(identifier: requestId(convId), content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error = error {
                AppLogManager.shared.warn("ChatNotifications", "Could not post notification: \(error.localizedDescription)")
            }
        }
    }

    /// Sends the text typed into a notification's Reply field, then marks the
    /// conversation read. On failure the notification comes back with the reason.
    @MainActor
    public func handleReply(_ response: UNTextInputNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let text = response.userText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let convId = (info[Self.keyConversationId] as? NSNumber)?.intValue, convId > 0, !text.isEmpty else {
            return
        }
        let title = info[Self.keyTitle] as? String ?? response.notification.request.content.title

        let appState = AppState.shared
        // iOS may have launched the app just for this Reply: sign back in first.
        await appState.restoreSessionIfNeeded()
        guard let token = appState.token, !token.isEmpty else {
            post(convId: convId, title: title, body: L("Not sent: %@", L("AiPBX session ended")), silent: true)
            return
        }
        do {
            let msgId = try await ApiClient.shared.sendChatText(baseUrl: appState.baseUrl, token: token, convId: convId, text: text)
            if msgId > 0 {
                try? await ApiClient.shared.markChatRead(baseUrl: appState.baseUrl, token: token, convId: convId, lastMessageId: msgId)
            }
            if let idx = appState.conversations.firstIndex(where: { $0.id == convId }) {
                appState.conversations[idx].unreadCount = 0
            } else {
                await appState.refreshConversations()
            }
            clearDeliveredForConversation(convId)
            appState.syncAppBadge()
        } catch {
            AppLogManager.shared.warn("ChatNotifications", "Notification reply failed for conversation \(convId): \(error.localizedDescription)")
            post(convId: convId, title: title, body: L("Not sent: %@", error.localizedDescription), silent: true)
        }
    }

    /// Removes delivered local and remote notifications belonging to an internal chat conversation.
    @MainActor
    public func clearDeliveredForConversation(_ convId: Int) {
        guard convId > 0 else { return }
        let localId = requestId(convId)
        let threadId = "conv_\(convId)"
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [localId])
        UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
            let matching = delivered.compactMap { notif -> String? in
                if notif.request.content.threadIdentifier == threadId {
                    return notif.request.identifier
                }
                if case .chat(let id) = Self.parseNotificationTarget(from: notif.request.content.userInfo), id == convId {
                    return notif.request.identifier
                }
                return nil
            }
            if !matching.isEmpty {
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: matching)
            }
        }
    }

    /// Removes delivered local and remote notifications belonging to an external inbox thread.
    @MainActor
    public func clearDeliveredForExternalThread(channel: String, threadId: String) {
        let targetKey = AppState.canonicalExternalThreadKey(channel: channel, threadId: threadId)
        let safeThread = "ext_" + "\(channel)_\(threadId)".replacingOccurrences(of: "[^A-Za-z0-9._:-]", with: "_", options: .regularExpression)
        UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
            let matching = delivered.compactMap { notif -> String? in
                if notif.request.content.threadIdentifier == safeThread {
                    return notif.request.identifier
                }
                if case .externalThread(let ch, let tid) = Self.parseNotificationTarget(from: notif.request.content.userInfo),
                   AppState.canonicalExternalThreadKey(channel: ch, threadId: tid) == targetKey {
                    return notif.request.identifier
                }
                return nil
            }
            if !matching.isEmpty {
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: matching)
            }
        }
    }

    /// Removes delivered voicemail notifications once the user opens Voicemail.
    @MainActor
    public func clearDeliveredVoicemail() {
        UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
            let matching = delivered.compactMap { notif -> String? in
                if notif.request.content.threadIdentifier == "voicemail" {
                    return notif.request.identifier
                }
                if Self.parseNotificationTarget(from: notif.request.content.userInfo) == .voicemail {
                    return notif.request.identifier
                }
                return nil
            }
            if !matching.isEmpty {
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: matching)
            }
        }
    }

    /// Keeps the iOS home-screen app badge aligned with actual unread state.
    @MainActor
    public func updateBadgeCount(_ count: Int) {
        let clamped = max(0, count)
        if #available(iOS 17.0, *) {
            UNUserNotificationCenter.current().setBadgeCount(clamped) { _ in }
        } else {
            UIApplication.shared.applicationIconBadgeNumber = clamped
        }
    }
}
