import Foundation
import Combine

public protocol ChatWebSocketDelegate: AnyObject {
    func webSocketDidUpdateConnectionState(_ isConnected: Bool)
    func webSocketDidReceiveNewMessage(_ message: ChatMessage)
    func webSocketDidReceiveMessageDeleted(conversationId: Int, messageId: Int64)
    func webSocketDidReceivePresence(extensionNumber: String, isOnline: Bool)
    func webSocketDidReceiveTyping(conversationId: Int, senderName: String, isTyping: Bool)
    func webSocketDidReceiveVoicemail(newCount: Int)
    func webSocketDidReceiveExternalMessage(channel: String, threadId: String, title: String, text: String)
    func webSocketDidReceiveGroupCreated(_ conversation: ChatConversation)
    func webSocketDidReceiveGroupDeleted(conversationId: Int)
}

public extension ChatWebSocketDelegate {
    func webSocketDidReceiveExternalMessage(channel: String, threadId: String, title: String, text: String) {}
    func webSocketDidReceiveGroupCreated(_ conversation: ChatConversation) {}
    func webSocketDidReceiveGroupDeleted(conversationId: Int) {}
}

public final class ChatWebSocketManager: NSObject, ObservableObject, URLSessionWebSocketDelegate {
    public static let shared = ChatWebSocketManager()

    @Published public private(set) var isConnected: Bool = false
    public weak var delegate: ChatWebSocketDelegate?

    private var webSocketTask: URLSessionWebSocketTask?
    private var session: URLSession?
    private var currentBaseUrl: String = ""
    private var currentToken: String = ""
    private var pingTimer: Timer?
    private var isManuallyClosed: Bool = false
    private var reconnectAttempts: Int = 0
    private var reconnectWork: DispatchWorkItem?
    private var appActive: Bool = true

    private override init() {
        super.init()
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: OperationQueue())
    }

    public func connect(baseUrl: String, token: String) {
        guard !baseUrl.isEmpty, !token.isEmpty else { return }

        if isConnected && currentBaseUrl == baseUrl && currentToken == token {
            return
        }

        self.currentBaseUrl = baseUrl
        self.currentToken = token
        self.isManuallyClosed = false

        disconnect(manual: false)

        guard let httpsUrl = ApiClient.shared.httpsEndpoint(
            baseUrl: baseUrl,
            path: "/chat/ws",
            queryItems: [URLQueryItem(name: "active", value: appActive ? "1" : "0")]
        ),
              var wsComponents = URLComponents(url: httpsUrl, resolvingAgainstBaseURL: false) else {
            AppLogManager.shared.error("ChatWS", "Invalid WS URL")
            return
        }
        wsComponents.scheme = "wss"
        guard let wsUrl = wsComponents.url else {
            AppLogManager.shared.error("ChatWS", "Invalid WS URL")
            return
        }

        var request = URLRequest(url: wsUrl)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        AppLogManager.shared.info("ChatWS", "Connecting to WS: \(wsUrl.absoluteString)")
        webSocketTask = session?.webSocketTask(with: request)
        webSocketTask?.resume()

        if let task = webSocketTask { listenForMessages(task) }
        schedulePing()
    }

    public func updateReconnectToken(baseUrl: String, token: String) {
        DispatchQueue.main.async {
            if self.currentBaseUrl == baseUrl {
                self.currentToken = token
            }
        }
    }

    /// Reconnects immediately on foreground resume if the socket dropped while suspended.
    public func ensureConnected(baseUrl: String, token: String) {
        guard !baseUrl.isEmpty, !token.isEmpty else { return }
        if isConnected && currentBaseUrl == baseUrl && currentToken == token {
            setActive(true)
            return
        }
        reconnectAttempts = 0
        connect(baseUrl: baseUrl, token: token)
    }

    public func setActive(_ active: Bool) {
        appActive = active
        guard isConnected else { return }
        sendJson([
            "action": "set_active",
            "active": active
        ])
    }

    public func disconnect(manual: Bool = true) {
        reconnectWork?.cancel()
        reconnectWork = nil
        if manual { reconnectAttempts = 0 }
        isManuallyClosed = manual
        pingTimer?.invalidate()
        pingTimer = nil
        let previous = webSocketTask
        webSocketTask = nil
        previous?.cancel(with: .normalClosure, reason: nil)
        isConnected = false
        delegate?.webSocketDidUpdateConnectionState(false)
        AppLogManager.shared.info("ChatWS", "WebSocket disconnected")
    }

    public func sendMessage(conversationId: Int, message: String) {
        guard isConnected else { return }
        let payload: [String: Any] = [
            "action": "send_message",
            "conversation_id": conversationId,
            "message": message,
            "msg_type": "text"
        ]
        sendJson(payload)
    }

    public func sendAttachment(
        conversationId: Int,
        msgType: String,
        message: String,
        attachmentUrl: String,
        fileName: String,
        fileSize: Int64,
        mimeType: String
    ) {
        guard isConnected else { return }
        let payload: [String: Any] = [
            "action": "send_message",
            "conversation_id": conversationId,
            "msg_type": msgType,
            "message": message,
            "attachment_url": attachmentUrl,
            "file_name": fileName,
            "file_size": fileSize,
            "mime_type": mimeType
        ]
        sendJson(payload)
    }

    public func sendTyping(conversationId: Int, isTyping: Bool) {
        guard isConnected else { return }
        let payload: [String: Any] = [
            "action": "typing",
            "conversation_id": conversationId,
            "is_typing": isTyping
        ]
        sendJson(payload)
    }

    public func markAsRead(conversationId: Int, lastMessageId: Int64) {
        guard isConnected else { return }
        let payload: [String: Any] = [
            // The server only knows "mark_read" (chat/hub.go); "read" was ignored.
            "action": "mark_read",
            "conversation_id": conversationId,
            "last_message_id": lastMessageId
        ]
        sendJson(payload)
    }

    private func sendJson(_ dict: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let jsonString = String(data: data, encoding: .utf8) else {
            return
        }
        let message = URLSessionWebSocketTask.Message.string(jsonString)
        webSocketTask?.send(message) { error in
            if let error = error {
                AppLogManager.shared.error("ChatWS", "Error sending message: \(error.localizedDescription)")
            }
        }
    }

    private func listenForMessages(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self, weak task] result in
            DispatchQueue.main.async {
                guard let self = self, let task = task, task === self.webSocketTask else { return }
                switch result {
                case .success(let message):
                    self.reconnectAttempts = 0
                    if !self.isConnected {
                        self.isConnected = true
                        self.delegate?.webSocketDidUpdateConnectionState(true)
                    }
                    switch message {
                    case .string(let text):
                        self.handleIncomingText(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) {
                            self.handleIncomingText(text)
                        }
                    @unknown default:
                        break
                    }
                    self.listenForMessages(task)
                case .failure(let error):
                    AppLogManager.shared.warn("ChatWS", "Receive error: \(error.localizedDescription)")
                    self.isConnected = false
                    self.delegate?.webSocketDidUpdateConnectionState(false)
                    let httpStatus = (task.response as? HTTPURLResponse)?.statusCode
                    self.reconnect(task, authFailed: httpStatus == 401 || httpStatus == 403)
                }
            }
        }
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        DispatchQueue.main.async {
            guard webSocketTask === self.webSocketTask else { return }
            self.reconnectAttempts = 0
            self.schedulePing()
            self.isConnected = true
            self.setActive(self.appActive)
            self.delegate?.webSocketDidUpdateConnectionState(true)
        }
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        DispatchQueue.main.async {
            guard webSocketTask === self.webSocketTask else { return }
            self.isConnected = false
            self.delegate?.webSocketDidUpdateConnectionState(false)
            self.reconnect(webSocketTask)
        }
    }

    /// The chat server batches queued JSON events in one WebSocket text frame separated by `\n`.
    public static func splitFrameLines(_ text: String) -> [String] {
        return text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func handleIncomingText(_ text: String) {
        for line in Self.splitFrameLines(text) {
            handleSingleJsonEvent(line)
        }
    }

    private func handleSingleJsonEvent(_ text: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = json["event"] as? String else {
            return
        }

        switch event {
        case "new_message":
            if let msgData = try? JSONSerialization.data(withJSONObject: json["data"] ?? [:]),
               let msg = try? JSONDecoder().decode(ChatMessage.self, from: msgData) {
                DispatchQueue.main.async {
                    self.delegate?.webSocketDidReceiveNewMessage(msg)
                }
            }

        case "group_created":
            if let convData = try? JSONSerialization.data(withJSONObject: json["data"] ?? [:]),
               let conv = try? JSONDecoder().decode(ChatConversation.self, from: convData) {
                DispatchQueue.main.async {
                    self.delegate?.webSocketDidReceiveGroupCreated(conv)
                }
            }

        case "group_deleted", "conversation_deleted":
            let d = (json["data"] as? [String: Any]) ?? json
            if let convId = (d["conversation_id"] as? NSNumber)?.intValue {
                DispatchQueue.main.async {
                    self.delegate?.webSocketDidReceiveGroupDeleted(conversationId: convId)
                }
            }

        case "message_deleted":
            // {"conversation_id", "message_id", "deleted_at"}: the sender
            // deleted a message (on any of their devices).
            if let d = json["data"] as? [String: Any],
               let convId = (d["conversation_id"] as? NSNumber)?.intValue,
               let msgId = (d["message_id"] as? NSNumber)?.int64Value {
                DispatchQueue.main.async {
                    self.delegate?.webSocketDidReceiveMessageDeleted(conversationId: convId, messageId: msgId)
                }
            }

        case "presence":
            if let ext = json["extension"] as? String,
               let online = json["is_online"] as? Bool {
                DispatchQueue.main.async {
                    self.delegate?.webSocketDidReceivePresence(extensionNumber: ext, isOnline: online)
                }
            }

        case "presence_snapshot":
            // On connect the server sends the extensions online at that moment
            // in one list; since it was not handled, people already connected
            // looked offline until they reconnected (the same bug as on Android).
            if let exts = json["extensions"] as? [String] {
                DispatchQueue.main.async {
                    for ext in exts where !ext.isEmpty {
                        self.delegate?.webSocketDidReceivePresence(extensionNumber: ext, isOnline: true)
                    }
                }
            }

        case "typing":
            if let convId = json["conversation_id"] as? Int,
               let name = json["from_name"] as? String,
               let typing = json["is_typing"] as? Bool {
                DispatchQueue.main.async {
                    self.delegate?.webSocketDidReceiveTyping(conversationId: convId, senderName: name, isTyping: typing)
                }
            }

        case "voicemail":
            let d = (json["data"] as? [String: Any]) ?? json
            if let newCount = (d["new_count"] as? NSNumber)?.intValue {
                DispatchQueue.main.async {
                    self.delegate?.webSocketDidReceiveVoicemail(newCount: newCount)
                }
            }

        case "external_message":
            if let d = json["data"] as? [String: Any] {
                let channel = (d["channel"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let threadId = (d["thread_id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let title = (d["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let text = (d["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !channel.isEmpty && !threadId.isEmpty {
                    DispatchQueue.main.async {
                        self.delegate?.webSocketDidReceiveExternalMessage(
                            channel: channel,
                            threadId: threadId,
                            title: title,
                            text: text
                        )
                    }
                }
            }

        default:
            break
        }
    }

    private func schedulePing() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.pingTimer?.invalidate()
            let timer = Timer(timeInterval: 25.0, repeats: true) { [weak self] _ in
                self?.webSocketTask?.sendPing { error in
                    if let error = error {
                        AppLogManager.shared.warn("ChatWS", "Ping failed: \(error.localizedDescription)")
                    }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.pingTimer = timer
        }
    }

    private func reconnect(_ task: URLSessionWebSocketTask, authFailed: Bool = false) {
        guard !isManuallyClosed, reconnectWork == nil else { return }
        reconnectAttempts += 1
        let delay = min(Double(reconnectAttempts * 2), 20.0)
        let work = DispatchWorkItem { [weak self, weak task] in
            guard let self = self, let task = task, task === self.webSocketTask else { return }
            self.reconnectWork = nil
            guard !self.isManuallyClosed else { return }
            if authFailed {
                // Attempt token refresh once instead of spinning forever on an expired JWT.
                let base = self.currentBaseUrl
                let oldTok = self.currentToken
                Task {
                    if let saved = SessionStore.load(), saved.token != oldTok, !saved.token.isEmpty {
                        DispatchQueue.main.async {
                            if !self.isManuallyClosed && self.currentBaseUrl == base {
                                self.connect(baseUrl: base, token: saved.token)
                            }
                        }
                        return
                    }
                    if let res = try? await ApiClient.shared.refreshSession(baseUrl: base, token: oldTok),
                       let fresh = res.token, !fresh.isEmpty {
                        if let saved = SessionStore.load(), saved.token == oldTok {
                            _ = SessionStore.replaceToken(fresh, ifCurrent: saved)
                        }
                        ApiClient.shared.onTokenRefreshed?(base, oldTok, res)
                        DispatchQueue.main.async {
                            if !self.isManuallyClosed && self.currentBaseUrl == base {
                                self.connect(baseUrl: base, token: fresh)
                            }
                        }
                    } else {
                        ApiClient.shared.onSessionRejected?(base, oldTok)
                    }
                }
                return
            }
            self.connect(baseUrl: self.currentBaseUrl, token: self.currentToken)
        }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}
