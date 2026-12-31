import Foundation

/// Native `URLSessionWebSocketTask` transport hosted in the Main App process so SIP signaling
/// (`wss://.../ws`) stays awake during background PushKit VoIP launches instead of stalling in
/// WebKit's out-of-process `com.apple.WebKit.Networking` daemon.
///
/// Architectural layer (L1): owns only WebSocket task lifecycle and frame I/O. Zero knowledge of
/// JsSIP, JavaScriptCore, WebRTC, CallKit, or SwiftUI AppState.
public final class NativeWebSocketBridge: NSObject, URLSessionWebSocketDelegate {
    public static let shared = NativeWebSocketBridge()

    /// Emits JS-bound WebSocket events (`open`, `message`, `error`, `close`).
    public var onEvent: (([String: Any]) -> Void)?

    private let stateQueue = DispatchQueue(label: "com.mhrgl.aipbx.nativews")
    private let delegateQueue: OperationQueue
    private var session: URLSession!

    private final class SocketEntry {
        let socketId: String
        let task: URLSessionWebSocketTask
        var isOpen = false
        var isClosed = false

        init(socketId: String, task: URLSessionWebSocketTask) {
            self.socketId = socketId
            self.task = task
        }
    }

    private var entriesById: [String: SocketEntry] = [:]
    private var idsByTaskId: [Int: String] = [:]

    private override init() {
        let opQueue = OperationQueue()
        opQueue.name = "com.mhrgl.aipbx.nativews.delegate"
        opQueue.maxConcurrentOperationCount = 1
        self.delegateQueue = opQueue
        super.init()

        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 15
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: opQueue)
    }

    internal static func validateWssUrl(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let comps = URLComponents(string: trimmed),
              comps.scheme?.lowercased() == "wss",
              let host = comps.host, !host.isEmpty,
              comps.user == nil, comps.password == nil,
              let url = comps.url else {
            return nil
        }
        return url
    }

    public func handleBridgeMessage(action: String, body: [String: Any]) {
        switch action {
        case "ws_open":
            let socketId = (body["socketId"] as? String) ?? ""
            let rawUrl = (body["url"] as? String) ?? ""
            let protocols = (body["protocols"] as? [String]) ?? []
            openSocket(socketId: socketId, rawUrl: rawUrl, protocols: protocols)

        case "ws_send":
            let socketId = (body["socketId"] as? String) ?? ""
            let data = (body["data"] as? String) ?? ""
            sendText(socketId: socketId, text: data)

        case "ws_close":
            let socketId = (body["socketId"] as? String) ?? ""
            let code = (body["code"] as? NSNumber)?.intValue ?? 1000
            let reason = (body["reason"] as? String) ?? ""
            closeSocket(socketId: socketId, code: code, reason: reason)

        default:
            break
        }
    }

    public func closeAll() {
        stateQueue.async { [weak self] in
            guard let self = self else { return }
            let active = Array(self.entriesById.values)
            self.entriesById.removeAll()
            self.idsByTaskId.removeAll()
            for entry in active where !entry.isClosed {
                entry.isClosed = true
                entry.task.cancel(with: .normalClosure, reason: nil)
                self.emit([
                    "socketId": entry.socketId,
                    "event": "close",
                    "code": URLSessionWebSocketTask.CloseCode.normalClosure.rawValue,
                    "reason": "",
                    "wasClean": true,
                ])
            }
        }
    }

    private func openSocket(socketId: String, rawUrl: String, protocols: [String]) {
        guard !socketId.isEmpty else { return }
        guard let url = Self.validateWssUrl(rawUrl) else {
            AppLogManager.shared.error("NativeWS", "Rejected invalid WebSocket URL for \(socketId)")
            emit([
                "socketId": socketId,
                "event": "error",
                "message": "Invalid wss:// URL",
            ])
            emit([
                "socketId": socketId,
                "event": "close",
                "code": 1006,
                "reason": "Invalid URL",
                "wasClean": false,
            ])
            return
        }

        let cleanProtocols = protocols
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        stateQueue.async { [weak self] in
            guard let self = self else { return }
            if let existing = self.entriesById.removeValue(forKey: socketId) {
                self.idsByTaskId.removeValue(forKey: existing.task.taskIdentifier)
                existing.isClosed = true
                existing.task.cancel(with: .goingAway, reason: nil)
            }

            let task: URLSessionWebSocketTask = cleanProtocols.isEmpty
                ? self.session.webSocketTask(with: url)
                : self.session.webSocketTask(with: url, protocols: cleanProtocols)
            let entry = SocketEntry(socketId: socketId, task: task)
            self.entriesById[socketId] = entry
            self.idsByTaskId[task.taskIdentifier] = socketId
            task.resume()
        }
    }

    private func sendText(socketId: String, text: String) {
        stateQueue.async { [weak self] in
            guard let self = self,
                  let entry = self.entriesById[socketId],
                  entry.isOpen, !entry.isClosed else { return }
            let task = entry.task
            task.send(.string(text)) { [weak self] error in
                guard let self = self, let error = error else { return }
                self.failAndClose(socketId: socketId, taskId: task.taskIdentifier, error: error)
            }
        }
    }

    private func closeSocket(socketId: String, code: Int, reason: String) {
        stateQueue.async { [weak self] in
            guard let self = self, let entry = self.entriesById.removeValue(forKey: socketId) else { return }
            self.idsByTaskId.removeValue(forKey: entry.task.taskIdentifier)
            guard !entry.isClosed else { return }
            entry.isClosed = true
            let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure
            let reasonData = reason.isEmpty ? nil : reason.data(using: .utf8)
            entry.task.cancel(with: closeCode, reason: reasonData)
            self.emit([
                "socketId": socketId,
                "event": "close",
                "code": code,
                "reason": reason,
                "wasClean": true,
            ])
        }
    }

    private func receiveLoop(socketId: String, task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let msg):
                self.stateQueue.async {
                    guard let entry = self.entriesById[socketId],
                          entry.task.taskIdentifier == task.taskIdentifier,
                          !entry.isClosed else { return }
                    switch msg {
                    case .string(let text):
                        self.emit([
                            "socketId": socketId,
                            "event": "message",
                            "data": text,
                        ])
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) {
                            self.emit([
                                "socketId": socketId,
                                "event": "message",
                                "data": text,
                            ])
                        }
                    @unknown default:
                        break
                    }
                    self.receiveLoop(socketId: socketId, task: task)
                }

            case .failure(let error):
                self.failAndClose(socketId: socketId, taskId: task.taskIdentifier, error: error)
            }
        }
    }

    private func failAndClose(socketId: String, taskId: Int, error: Error) {
        stateQueue.async { [weak self] in
            guard let self = self,
                  let entry = self.entriesById[socketId],
                  entry.task.taskIdentifier == taskId,
                  !entry.isClosed else { return }
            entry.isClosed = true
            self.entriesById.removeValue(forKey: socketId)
            self.idsByTaskId.removeValue(forKey: taskId)
            let desc = error.localizedDescription
            self.emit([
                "socketId": socketId,
                "event": "error",
                "message": desc,
            ])
            self.emit([
                "socketId": socketId,
                "event": "close",
                "code": 1006,
                "reason": desc,
                "wasClean": false,
            ])
        }
    }

    private func emit(_ payload: [String: Any]) {
        onEvent?(payload)
    }

    // MARK: - URLSessionWebSocketDelegate

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    public func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocolName: String?
    ) {
        let taskId = webSocketTask.taskIdentifier
        stateQueue.async { [weak self] in
            guard let self = self,
                  let socketId = self.idsByTaskId[taskId],
                  let entry = self.entriesById[socketId],
                  entry.task.taskIdentifier == taskId,
                  !entry.isClosed else { return }
            entry.isOpen = true
            self.emit([
                "socketId": socketId,
                "event": "open",
                "protocol": protocolName ?? "",
            ])
            self.receiveLoop(socketId: socketId, task: webSocketTask)
        }
    }

    public func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let taskId = webSocketTask.taskIdentifier
        let reasonStr = reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        stateQueue.async { [weak self] in
            guard let self = self,
                  let socketId = self.idsByTaskId.removeValue(forKey: taskId),
                  let entry = self.entriesById[socketId],
                  entry.task.taskIdentifier == taskId else { return }
            self.entriesById.removeValue(forKey: socketId)
            guard !entry.isClosed else { return }
            entry.isClosed = true
            self.emit([
                "socketId": socketId,
                "event": "close",
                "code": closeCode.rawValue,
                "reason": reasonStr,
                "wasClean": closeCode == .normalClosure,
            ])
        }
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        let taskId = task.taskIdentifier
        stateQueue.async { [weak self] in
            guard let self = self,
                  let socketId = self.idsByTaskId.removeValue(forKey: taskId),
                  let entry = self.entriesById[socketId],
                  entry.task.taskIdentifier == taskId else { return }
            self.entriesById.removeValue(forKey: socketId)
            guard !entry.isClosed else { return }
            entry.isClosed = true
            if let error = error {
                let desc = error.localizedDescription
                self.emit([
                    "socketId": socketId,
                    "event": "error",
                    "message": desc,
                ])
                self.emit([
                    "socketId": socketId,
                    "event": "close",
                    "code": 1006,
                    "reason": desc,
                    "wasClean": false,
                ])
            } else {
                self.emit([
                    "socketId": socketId,
                    "event": "close",
                    "code": 1000,
                    "reason": "",
                    "wasClean": true,
                ])
            }
        }
    }
}
