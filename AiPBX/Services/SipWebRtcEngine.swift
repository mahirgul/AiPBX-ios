import Foundation
import UIKit
import WebKit
import Combine
import Network

public protocol SipWebRtcEngineDelegate: AnyObject {
    func engineDidUpdateConnectionStatus(_ status: ConnectionStatus)
    func engineDidUpdateCallStatus(_ status: CallStatus)
    func engineDidReceiveIncomingCall(callerName: String, callerNumber: String)
    func engineDidDenyMicrophonePermission()
}

public extension SipWebRtcEngineDelegate {
    func engineDidDenyMicrophonePermission() {}
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

private final class EngineSchemeHandler: NSObject, WKURLSchemeHandler {
    private static let allowedResources: [String: (name: String, ext: String, mime: String)] = [
        "phone_engine.html": ("phone_engine", "html", "text/html; charset=utf-8"),
        "jssip.min.js": ("jssip.min", "js", "application/javascript; charset=utf-8"),
        "ios-bridge-shim.js": ("ios-bridge-shim", "js", "application/javascript; charset=utf-8"),
        "aipbx-sip-core.js": ("aipbx-sip-core", "js", "application/javascript; charset=utf-8"),
    ]

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              url.host?.lowercased() == "local" else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }

        let cleanName = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let spec = Self.allowedResources[cleanName],
              let fileUrl = Bundle.main.url(forResource: spec.name, withExtension: spec.ext),
              let data = try? Data(contentsOf: fileUrl) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }

        let headers = [
            "Content-Type": spec.mime,
            "Content-Length": "\(data.count)",
            "Cache-Control": "no-store",
            "Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'unsafe-inline'; connect-src wss:; media-src mediastream: blob:;",
            "X-Content-Type-Options": "nosniff",
        ]
        if let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) {
            urlSchemeTask.didReceive(response)
        }
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}

public final class SipWebRtcEngine: NSObject, ObservableObject, WKScriptMessageHandler, WKUIDelegate, WKNavigationDelegate {
    public static let shared = SipWebRtcEngine()
    private static let engineScheme = "aipbx-engine"

    @Published public private(set) var connectionStatus: ConnectionStatus = .disconnected
    @Published public private(set) var callStatus: CallStatus = .idle
    @Published public private(set) var activeCallerName: String = ""
    @Published public private(set) var activeCallerNumber: String = ""
    @Published public private(set) var isMuted: Bool = false
    @Published public private(set) var isHeld: Bool = false
    @Published public private(set) var isReady: Bool = false
    @Published public private(set) var incomingHasVideo: Bool = false
    @Published public private(set) var isVideoActive: Bool = false
    @Published public private(set) var isCameraEnabled: Bool = true
    @Published public private(set) var localRingbackAllowed: Bool = false

    public weak var delegate: SipWebRtcEngineDelegate?

    public private(set) var webView: WKWebView?
    private let schemeHandler = EngineSchemeHandler()
    private weak var hostContainer: UIView?
    private weak var videoContainer: UIView?
    private var pendingRegistration: (() -> Void)?
    private var lastSipCredentials: SipCredentials?
    private var lastDisplayName: String?

    private var pendingOutgoingAction: (() -> Void)?
    private var pendingOutgoingFallback: DispatchWorkItem?
    private var pendingIncomingAnswerAction: (() -> Void)?
    private var pendingIncomingAnswerFallback: DispatchWorkItem?

    private let pathMonitor = NWPathMonitor()
    private let pathQueue = DispatchQueue(label: "com.mhrgl.aipbx.netpath")
    private var lastNetworkSignature: String?
    private var webContentCrashCount = 0

    private override init() {
        super.init()
        setupWebView()
        startNetworkAndLifecycleObservers()
    }

    deinit {
        pathMonitor.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    private func startNetworkAndLifecycleObservers() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let iface = path.availableInterfaces.map { "\($0.type)" }.sorted().joined(separator: ",")
            let sig = "\(path.status == .satisfied ? "up" : "down"):\(iface)"
            DispatchQueue.main.async {
                guard let self = self else { return }
                let prev = self.lastNetworkSignature
                self.lastNetworkSignature = sig
                guard prev != nil && prev != sig, path.status == .satisfied else { return }
                AppLogManager.shared.info("SipEngine", "Network path changed (\(sig)); notifying SIP core")
                if self.isReady {
                    self.evaluateJs("if (typeof onNetworkChanged === 'function') onNetworkChanged();")
                    if self.callStatus == .idle || self.callStatus == .ended {
                        self.reRegister(force: true)
                    }
                }
            }
        }
        pathMonitor.start(queue: pathQueue)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
    }

    @objc private func handleWillEnterForeground() {
        handleAppWillEnterForeground()
    }

    public func handleAppWillEnterForeground() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.ensureWebViewAttached()
            guard self.lastSipCredentials != nil else { return }
            if !self.isReady {
                self.loadHtml()
            } else if self.callStatus == .idle || self.callStatus == .ended {
                self.reRegister(force: true)
            }
        }
    }

    /// Eagerly ensures WKWebView is initialized during cold background VoIP push launch.
    public func prepareForVoipWake() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.webView == nil {
                self.setupWebView()
            } else {
                self.ensureWebViewAttached()
                if !self.isReady {
                    self.loadHtml()
                }
            }
        }
    }

    internal static func isValidWssUrl(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let comps = URLComponents(string: trimmed),
              comps.scheme?.lowercased() == "wss",
              let host = comps.host, !host.isEmpty,
              comps.user == nil, comps.password == nil else {
            return false
        }
        return true
    }

    private func setupWebView() {
        let work = { [weak self] in
            guard let self = self else { return }
            let config = WKWebViewConfiguration()
            config.allowsInlineMediaPlayback = true
            config.mediaTypesRequiringUserActionForPlayback = []
            config.setURLSchemeHandler(self.schemeHandler, forURLScheme: Self.engineScheme)

            let contentController = WKUserContentController()
            contentController.add(WeakScriptMessageHandler(self), name: "iosBridge")
            config.userContentController = contentController

            let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
            wv.isOpaque = false
            wv.backgroundColor = .clear
            wv.scrollView.isScrollEnabled = false
            wv.uiDelegate = self
            wv.navigationDelegate = self
            self.webView = wv

            CallKitManager.shared.onAudioSessionActivated = { [weak self] in
                self?.flushPendingOutgoingCall()
                self?.flushPendingIncomingAnswer()
            }

            self.ensureWebViewAttached()
            self.loadHtml()
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    private func loadHtml() {
        guard let schemeUrl = URL(string: "\(Self.engineScheme)://local/phone_engine.html") else {
            AppLogManager.shared.error("SipEngine", "Could not build \(Self.engineScheme) URL")
            return
        }
        webView?.load(URLRequest(url: schemeUrl))
        AppLogManager.shared.info("SipEngine", "Loading phone_engine.html via \(Self.engineScheme)://local/...")
    }

    // MARK: - Window Attachment & Video Container

    public func attachHostContainer(_ container: UIView) {
        let apply = { [weak self, weak container] in
            guard let self = self, let container = container else { return }
            self.hostContainer = container
            guard self.videoContainer == nil, let wv = self.webView else { return }
            self.mountWebViewAsHiddenHost(wv, in: container)
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    public func attachVideoContainer(_ container: UIView) {
        let apply = { [weak self, weak container] in
            guard let self = self, let container = container, let wv = self.webView else { return }
            self.videoContainer = container
            if wv.superview !== container {
                wv.removeFromSuperview()
                wv.translatesAutoresizingMaskIntoConstraints = false
                wv.alpha = 1.0
                wv.isUserInteractionEnabled = false
                wv.isAccessibilityElement = false
                container.addSubview(wv)
                NSLayoutConstraint.activate([
                    wv.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                    wv.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                    wv.topAnchor.constraint(equalTo: container.topAnchor),
                    wv.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                ])
            }
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    public func detachVideoContainer(_ container: UIView) {
        let apply = { [weak self, weak container] in
            guard let self = self, let container = container, self.videoContainer === container else { return }
            self.videoContainer = nil
            self.ensureWebViewAttached()
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    private func mountWebViewAsHiddenHost(_ wv: WKWebView, in container: UIView) {
        if wv.superview !== container || wv.alpha != 0.01 {
            if wv.superview !== container {
                wv.removeFromSuperview()
                container.insertSubview(wv, at: 0)
            }
            wv.translatesAutoresizingMaskIntoConstraints = true
            wv.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
            wv.alpha = 0.01
            wv.isUserInteractionEnabled = false
            wv.isAccessibilityElement = false
        }
    }

    private func activeKeyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return activeScene?.windows.first { $0.isKeyWindow } ?? activeScene?.windows.first
    }

    private func ensureWebViewAttached() {
        let apply = { [weak self] in
            guard let self = self, let wv = self.webView else { return }
            if let vc = self.videoContainer {
                if wv.superview !== vc {
                    self.attachVideoContainer(vc)
                }
                return
            }
            if let host = self.hostContainer, host.window != nil {
                self.mountWebViewAsHiddenHost(wv, in: host)
                return
            }
            if wv.window == nil, let keyWin = self.activeKeyWindow() {
                self.mountWebViewAsHiddenHost(wv, in: keyWin)
            }
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    // MARK: - Structured JS Invocation

    private func callJsFunction(_ body: String, arguments: [String: Any] = [:]) {
        DispatchQueue.main.async { [weak self] in
            guard let wv = self?.webView else { return }
            wv.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
                if case .failure(let error) = result {
                    AppLogManager.shared.error("SipEngine", "JS call error: \(error.localizedDescription)")
                }
            }
        }
    }

    private func evaluateJs(_ script: String) {
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(script) { _, error in
                if let error = error {
                    AppLogManager.shared.error("SipEngine", "JS eval error: \(error.localizedDescription)")
                }
            }
        }
    }

    private func videoArgDict(_ video: VideoSettings?) -> Any {
        guard let video = video, video.enabled else { return NSNull() }
        let parts = (video.resolution ?? "1280x720").split(separator: "x")
        let w = parts.count == 2 ? (Int(parts[0]) ?? 1280) : 1280
        let h = parts.count == 2 ? (Int(parts[1]) ?? 720) : 720
        let fps = video.fps ?? 24
        return ["w": w, "h": h, "fps": fps]
    }

    // MARK: - Public Controls

    public func register(sip: SipCredentials, displayName: String) {
        guard Self.isValidWssUrl(sip.wsUrl) else {
            AppLogManager.shared.error("SipEngine", "Rejected non-WSS SIP WebSocket URL")
            DispatchQueue.main.async {
                self.connectionStatus = .disconnected
                self.delegate?.engineDidUpdateConnectionStatus(.disconnected)
            }
            return
        }
        self.lastSipCredentials = sip
        self.lastDisplayName = displayName

        let action = { [weak self] in
            guard let self = self else { return }
            let cleanTurnUrls = (sip.turn?.urls ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let args: [String: Any] = [
                "wsUrl": sip.wsUrl,
                "sipUsername": sip.sipUsername,
                "sipPassword": sip.sipPassword,
                "domain": sip.domain,
                "displayName": displayName,
                "turnUrls": cleanTurnUrls,
                "turnUser": sip.turn?.username ?? "",
                "turnPass": sip.turn?.credential ?? "",
            ]
            self.ensureWebViewAttached()
            self.callJsFunction(
                "initUA(wsUrl, sipUsername, sipPassword, domain, displayName, turnUrls, turnUser, turnPass);",
                arguments: args
            )
            AppLogManager.shared.info("SipEngine", "Register called for user")
        }

        if isReady {
            action()
        } else {
            pendingRegistration = action
        }
    }

    public func reRegister(force: Bool = false) {
        guard isReady else { return }
        callJsFunction("if (typeof reRegister === 'function') reRegister(force);", arguments: ["force": force])
    }

    public func checkEngineStatus() {
        guard isReady else { return }
        evaluateJs("if (typeof checkEngineStatus === 'function') checkEngineStatus();")
    }

    private func cancelPendingCalls() {
        pendingOutgoingFallback?.cancel()
        pendingOutgoingFallback = nil
        pendingOutgoingAction = nil
        pendingIncomingAnswerFallback?.cancel()
        pendingIncomingAnswerFallback = nil
        pendingIncomingAnswerAction = nil
    }

    private func flushPendingOutgoingCall() {
        pendingOutgoingFallback?.cancel()
        pendingOutgoingFallback = nil
        guard let act = pendingOutgoingAction else { return }
        pendingOutgoingAction = nil
        ensureWebViewAttached()
        AppLogManager.shared.info("SipEngine", "Executing WebRTC makeCall after audio session readiness")
        act()
    }

    private func flushPendingIncomingAnswer() {
        pendingIncomingAnswerFallback?.cancel()
        pendingIncomingAnswerFallback = nil
        guard let act = pendingIncomingAnswerAction else { return }
        pendingIncomingAnswerAction = nil
        ensureWebViewAttached()
        AppLogManager.shared.info("SipEngine", "Executing WebRTC answerCall after CallKit audio activation")
        act()
    }

    public func makeCall(target: String, video: VideoSettings? = nil) {
        guard let sip = lastSipCredentials else {
            AppLogManager.shared.warn("SipEngine", "Cannot make call: no active SIP credentials")
            return
        }

        AudioSessionManager.shared.requestMicrophonePermission { [weak self] granted in
            guard let self = self else { return }
            guard granted else {
                AppLogManager.shared.warn("SipEngine", "Outgoing call aborted: microphone permission denied")
                self.cancelPendingCalls()
                self.callStatus = .idle
                self.delegate?.engineDidDenyMicrophonePermission()
                self.delegate?.engineDidUpdateCallStatus(.idle)
                return
            }

            self.ensureWebViewAttached()
            AudioSessionManager.shared.configureAudioSessionForCall()

            let cleanTurnUrls = (sip.turn?.urls ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let args: [String: Any] = [
                "target": target,
                "domain": sip.domain,
                "turnUrls": cleanTurnUrls,
                "turnUser": sip.turn?.username ?? "",
                "turnPass": sip.turn?.credential ?? "",
                "video": self.videoArgDict(video),
            ]

            self.cancelPendingCalls()
            self.pendingOutgoingAction = { [weak self] in
                self?.callJsFunction("makeCall(target, domain, turnUrls, turnUser, turnPass, video);", arguments: args)
            }

            let fallback = DispatchWorkItem { [weak self] in
                self?.flushPendingOutgoingCall()
            }
            self.pendingOutgoingFallback = fallback
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: fallback)

            self.activeCallerName = target
            self.activeCallerNumber = target
            self.isCameraEnabled = true
            self.localRingbackAllowed = false
            self.callStatus = .connecting
            self.delegate?.engineDidUpdateCallStatus(.connecting)

            let callUUID = UUID()
            CallKitManager.shared.startOutgoingCall(uuid: callUUID, handle: target, isVideo: video?.enabled == true) { [weak self] in
                self?.cancelPendingCalls()
                self?.terminateCall()
            }
            AppLogManager.shared.info("SipEngine", "Initiating outgoing call")
        }
    }

    public func answerCall(video: VideoSettings? = nil) {
        AudioSessionManager.shared.requestMicrophonePermission { [weak self] granted in
            guard let self = self else { return }
            guard granted else {
                AppLogManager.shared.warn("SipEngine", "Cannot answer call: microphone permission denied")
                self.evaluateJs("rejectCall();")
                CallKitManager.shared.endCall()
                AudioSessionManager.shared.resetForCallEnded()
                self.callStatus = .idle
                self.delegate?.engineDidDenyMicrophonePermission()
                self.delegate?.engineDidUpdateCallStatus(.idle)
                return
            }

            self.ensureWebViewAttached()
            let args: [String: Any] = ["video": self.videoArgDict(video)]
            self.isCameraEnabled = true

            // Avoid racing CallKit's AVAudioSession activation (prevents one-way/silent audio).
            if AudioSessionManager.shared.isCallKitAudioActive {
                self.callJsFunction("answerCall(video);", arguments: args)
            } else {
                self.pendingIncomingAnswerFallback?.cancel()
                self.pendingIncomingAnswerAction = { [weak self] in
                    self?.callJsFunction("answerCall(video);", arguments: args)
                }
                let fallback = DispatchWorkItem { [weak self] in
                    self?.flushPendingIncomingAnswer()
                }
                self.pendingIncomingAnswerFallback = fallback
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: fallback)
            }
            AppLogManager.shared.info("SipEngine", "Answering incoming call")
        }
    }

    public func transferCall(target: String) {
        let domain = lastSipCredentials?.domain ?? ""
        callJsFunction("transferCall(target, domain);", arguments: ["target": target, "domain": domain])
        AppLogManager.shared.info("SipEngine", "Transferring call")
    }

    public func toggleCamera() {
        let next = !isCameraEnabled
        callJsFunction("toggleCamera(enabled);", arguments: ["enabled": next])
        DispatchQueue.main.async {
            self.isCameraEnabled = next
        }
    }

    public func switchCamera() {
        evaluateJs("switchCamera();")
    }

    public func terminateCall() {
        cancelPendingCalls()
        evaluateJs("hangupCall();")
        CallKitManager.shared.endCall()
        AudioSessionManager.shared.resetForCallEnded()

        DispatchQueue.main.async {
            self.resetCallState(endDelay: 1.0)
        }
        AppLogManager.shared.info("SipEngine", "Call terminated")
    }

    private func resetCallState(endDelay: TimeInterval) {
        self.localRingbackAllowed = false
        self.callStatus = .ended
        self.isMuted = false
        self.isHeld = false
        self.incomingHasVideo = false
        self.isVideoActive = false
        self.isCameraEnabled = true
        self.delegate?.engineDidUpdateCallStatus(.ended)
        DispatchQueue.main.asyncAfter(deadline: .now() + endDelay) {
            if self.callStatus == .ended {
                self.callStatus = .idle
                self.delegate?.engineDidUpdateCallStatus(.idle)
            }
        }
    }

    public func setMute(_ muted: Bool) {
        callJsFunction("toggleMute(muted);", arguments: ["muted": muted])
        DispatchQueue.main.async {
            self.isMuted = muted
            AudioSessionManager.shared.setMuted(enabled: muted)
        }
    }

    public func toggleMute() {
        setMute(!isMuted)
    }

    public func setHold(_ held: Bool) {
        guard callStatus == .active || callStatus == .onHold else { return }
        callJsFunction("toggleHold(held);", arguments: ["held": held])
        DispatchQueue.main.async {
            guard self.callStatus == .active || self.callStatus == .onHold else { return }
            self.isHeld = held
            self.callStatus = held ? .onHold : .active
            self.delegate?.engineDidUpdateCallStatus(self.callStatus)
        }
    }

    public func toggleHold() {
        setHold(!isHeld)
    }

    public func sendDTMF(_ tone: String) {
        callJsFunction("sendDtmf(tone);", arguments: ["tone": tone])
        AppLogManager.shared.debug("SipEngine", "DTMF sent")
    }

    public func unregister() {
        cancelPendingCalls()
        let hadCall = callStatus != .idle && callStatus != .ended
        pendingRegistration = nil
        lastSipCredentials = nil
        lastDisplayName = nil
        evaluateJs("destroyUA();")
        if hadCall || CallKitManager.shared.hasActiveCallUUID {
            CallKitManager.shared.reportCallEndedExternally(reason: .failed)
            AudioSessionManager.shared.resetForCallEnded()
        }
        DispatchQueue.main.async {
            self.connectionStatus = .disconnected
            self.delegate?.engineDidUpdateConnectionStatus(.disconnected)
            if hadCall {
                self.localRingbackAllowed = false
                self.callStatus = .idle
                self.isMuted = false
                self.isHeld = false
                self.incomingHasVideo = false
                self.isVideoActive = false
                self.isCameraEnabled = true
                self.delegate?.engineDidUpdateCallStatus(.idle)
            }
        }
    }

    // MARK: - WKScriptMessageHandler

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let origin = message.frameInfo.securityOrigin
        guard message.name == "iosBridge",
              message.frameInfo.isMainFrame,
              origin.protocol.lowercased() == Self.engineScheme,
              origin.host.lowercased() == "local",
              let body = message.body as? [String: Any],
              let action = body["action"] as? String else {
            return
        }

        switch action {
        case "log":
            if let msg = body["message"] as? String {
                AppLogManager.shared.debug("WebRTC-JS", msg)
            }

        case "onEngineReady":
            AppLogManager.shared.info("SipEngine", "WebRTC engine is ready in WKWebView")
            DispatchQueue.main.async {
                self.webContentCrashCount = 0
                self.isReady = true
                if let pending = self.pendingRegistration {
                    self.pendingRegistration = nil
                    pending()
                }
            }

        case "onStatusChanged":
            if let statusStr = body["status"] as? String {
                let status = ConnectionStatus(rawValue: statusStr) ?? .disconnected
                DispatchQueue.main.async {
                    self.connectionStatus = status
                    self.delegate?.engineDidUpdateConnectionStatus(status)
                }
                AppLogManager.shared.info("SipEngine", "SIP status: \(statusStr)")
            }

        case "onStatusQueryResponse":
            let isReg = body["isRegistered"] as? Bool ?? false
            let isConn = body["isConnected"] as? Bool ?? false
            DispatchQueue.main.async {
                let next: ConnectionStatus = isReg ? .connected : (isConn ? .connecting : .disconnected)
                if self.connectionStatus != next {
                    self.connectionStatus = next
                    self.delegate?.engineDidUpdateConnectionStatus(next)
                }
            }

        case "onAuthFailed":
            let code = body["code"] as? Int ?? 0
            AppLogManager.shared.warn("SipEngine", "SIP auth rejected (code=\(code))")
            DispatchQueue.main.async {
                self.connectionStatus = .disconnected
                self.delegate?.engineDidUpdateConnectionStatus(.disconnected)
            }

        case "onProgressWithRingback":
            let localTone = body["localTone"] as? Bool ?? true
            DispatchQueue.main.async {
                if self.callStatus == .connecting || self.callStatus == .ringingOutgoing {
                    self.localRingbackAllowed = localTone
                    self.callStatus = .ringingOutgoing
                    self.delegate?.engineDidUpdateCallStatus(.ringingOutgoing)
                }
            }

        case "onCallProgress":
            DispatchQueue.main.async {
                if self.callStatus == .connecting || self.callStatus == .ringingOutgoing {
                    self.localRingbackAllowed = true
                    self.callStatus = .ringingOutgoing
                    self.delegate?.engineDidUpdateCallStatus(.ringingOutgoing)
                }
            }

        case "onCallConfirmed":
            CallKitManager.shared.reportCallConnected()
            DispatchQueue.main.async {
                self.localRingbackAllowed = false
                self.callStatus = .active
                self.delegate?.engineDidUpdateCallStatus(.active)
            }

        case "onHoldStateChanged":
            let held = body["held"] as? Bool ?? false
            DispatchQueue.main.async {
                if self.callStatus == .active || self.callStatus == .onHold {
                    self.isHeld = held
                    self.callStatus = held ? .onHold : .active
                    self.delegate?.engineDidUpdateCallStatus(self.callStatus)
                }
            }

        case "onTransferState", "onConsultStateChanged":
            let state = body["state"] as? String ?? ""
            AppLogManager.shared.info("SipEngine", "\(action): \(state)")

        case "onCallEnded":
            let cause = body["cause"] as? String ?? "Ended"
            cancelPendingCalls()
            CallKitManager.shared.reportCallEndedExternally()
            AudioSessionManager.shared.resetForCallEnded()
            DispatchQueue.main.async {
                self.resetCallState(endDelay: 1.0)
            }
            AppLogManager.shared.info("SipEngine", "Call ended: \(cause)")

        case "setIncomingVideo":
            let hasVideo = body["hasVideo"] as? Bool ?? false
            DispatchQueue.main.async {
                self.incomingHasVideo = hasVideo
            }

        case "onVideoActive":
            let active = body["active"] as? Bool ?? false
            DispatchQueue.main.async {
                self.isVideoActive = active
                if active {
                    AudioSessionManager.shared.setSpeaker(enabled: true)
                }
            }

        case "onCameraUnavailable":
            AppLogManager.shared.warn("SipEngine", L("Camera not available: the call continues with audio only."))

        case "onIncomingCall":
            let number = body["number"] as? String ?? ""
            let rawName = (body["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = !rawName.isEmpty ? rawName : (!number.isEmpty ? number : L("Unknown Number"))
            let hasVideo = incomingHasVideo
            let decision = CallKitManager.shared.handleIncomingInvite(callerName: name, callerNumber: number, hasVideo: hasVideo)
            if case .reject = decision {
                evaluateJs("rejectCall();")
                break
            }
            DispatchQueue.main.async {
                self.activeCallerName = name
                self.activeCallerNumber = number
                self.callStatus = .ringingIncoming
                self.delegate?.engineDidReceiveIncomingCall(callerName: name, callerNumber: number)
                self.delegate?.engineDidUpdateCallStatus(.ringingIncoming)
            }
            AppLogManager.shared.info("SipEngine", "Incoming call received (video=\(hasVideo))")
            switch decision {
            case .ring:
                break
            case .answer:
                // Answered on the CallKit screen while the INVITE was on its way.
                answerCall()
            case .reject:
                break
            }

        case "onRemoteAudioPlaying":
            AppLogManager.shared.info("SipEngine", "Remote audio playback confirmed active")

        default:
            break
        }
    }

    // MARK: - WKUIDelegate (WebRTC Permission)

    @available(iOS 15.0, *)
    public func webView(_ webView: WKWebView,
                        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                        initiatedByFrame frame: WKFrameInfo,
                        type: WKMediaCaptureType,
                        decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let proto = origin.protocol.lowercased()
        let host = origin.host.lowercased()
        if frame.isMainFrame && proto == Self.engineScheme && host == "local" {
            AppLogManager.shared.info("SipEngine", "Granting media capture permission for bundled WebRTC engine (\(proto)://\(host))")
            decisionHandler(.grant)
        } else {
            AppLogManager.shared.warn("SipEngine", "Denied media capture permission for external origin: \(origin.host)")
            decisionHandler(.deny)
        }
    }

    // MARK: - WKNavigationDelegate (incl. WebContent Crash Recovery)

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        AppLogManager.shared.error("SipEngine", "WKWebView WebContent process terminated! Recovering SIP engine...")
        cancelPendingCalls()
        let hadCall = callStatus != .idle && callStatus != .ended
        isReady = false
        connectionStatus = .disconnected
        delegate?.engineDidUpdateConnectionStatus(.disconnected)

        if hadCall || CallKitManager.shared.hasActiveCallUUID {
            CallKitManager.shared.reportCallEndedExternally(reason: .failed)
            AudioSessionManager.shared.resetForCallEnded()
            resetCallState(endDelay: 0.5)
        }

        // Re-queue last known SIP credentials so registration resumes once phone_engine.html reloads.
        if let creds = lastSipCredentials, let name = lastDisplayName {
            pendingRegistration = { [weak self] in
                self?.register(sip: creds, displayName: name)
            }
        }

        webContentCrashCount += 1
        let delay = min(Double(webContentCrashCount) * 1.0, 10.0)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self else { return }
            self.ensureWebViewAttached()
            self.loadHtml()
        }
    }

    public func webView(_ webView: WKWebView,
                        decidePolicyFor navigationAction: WKNavigationAction,
                        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = navigationAction.request.url,
           url.scheme?.lowercased() == Self.engineScheme,
           url.host?.lowercased() == "local" {
            decisionHandler(.allow)
        } else {
            AppLogManager.shared.warn("SipEngine", "Blocked unexpected navigation in engine WebView")
            decisionHandler(.cancel)
        }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        AppLogManager.shared.debug("SipEngine", "WKWebView finished loading navigation")
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        AppLogManager.shared.error("SipEngine", "WKWebView failed loading: \(error.localizedDescription)")
    }
}
