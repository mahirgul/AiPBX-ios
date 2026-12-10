import Foundation
import UIKit
import WebKit
import Combine

public protocol SipWebRtcEngineDelegate: AnyObject {
    func engineDidUpdateConnectionStatus(_ status: ConnectionStatus)
    func engineDidUpdateCallStatus(_ status: CallStatus)
    func engineDidReceiveIncomingCall(callerName: String, callerNumber: String)
    func engineDidDenyMicrophonePermission()
}

public extension SipWebRtcEngineDelegate {
    func engineDidDenyMicrophonePermission() {}
}

private final class EngineSchemeHandler: NSObject, WKURLSchemeHandler {
    private static let allowedResources: [String: (name: String, ext: String, mime: String)] = [
        "phone_engine.html": ("phone_engine", "html", "text/html; charset=utf-8"),
        "jssip.min.js": ("jssip.min", "js", "application/javascript; charset=utf-8"),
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

    public weak var delegate: SipWebRtcEngineDelegate?

    public private(set) var webView: WKWebView?
    private let schemeHandler = EngineSchemeHandler()
    private weak var hostContainer: UIView?
    private weak var videoContainer: UIView?
    private var pendingRegistration: (() -> Void)?
    private var lastSipCredentials: SipCredentials?
    private var lastDisplayName: String?
    private var pendingOutgoingJs: String?
    private var pendingOutgoingFallback: DispatchWorkItem?

    private override init() {
        super.init()
        setupWebView()
    }

    private func setupWebView() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let config = WKWebViewConfiguration()
            config.allowsInlineMediaPlayback = true
            config.mediaTypesRequiringUserActionForPlayback = []
            config.setURLSchemeHandler(self.schemeHandler, forURLScheme: Self.engineScheme)

            let contentController = WKUserContentController()
            contentController.add(self, name: "iosBridge")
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
            }

            self.ensureWebViewAttached()
            self.loadHtml()
        }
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

    // MARK: - Public Controls

    private func turnUrlsJsArg(_ urls: [String]?) -> String {
        let clean = (urls ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !clean.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: clean, options: []),
              let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }

    public func register(sip: SipCredentials, displayName: String) {
        self.lastSipCredentials = sip
        self.lastDisplayName = displayName

        let action = { [weak self] in
            guard let self = self else { return }
            let turnUrlsArg = self.turnUrlsJsArg(sip.turn?.urls)
            let turnUser = sip.turn?.username ?? ""
            let turnPass = sip.turn?.credential ?? ""

            let js = """
            initUA(
                '\(self.escapeForJs(sip.wsUrl))',
                '\(self.escapeForJs(sip.sipUsername))',
                '\(self.escapeForJs(sip.sipPassword))',
                '\(self.escapeForJs(sip.domain))',
                '\(self.escapeForJs(displayName))',
                \(turnUrlsArg),
                '\(self.escapeForJs(turnUser))',
                '\(self.escapeForJs(turnPass))'
            );
            """
            self.ensureWebViewAttached()
            self.evaluateJs(js)
            AppLogManager.shared.info("SipEngine", "Register called for user: \(sip.sipUsername)")
        }

        if isReady {
            action()
        } else {
            pendingRegistration = action
        }
    }

    private func videoJsArg(_ video: VideoSettings?) -> String {
        guard let video = video, video.enabled else { return "null" }
        let parts = (video.resolution ?? "1280x720").split(separator: "x")
        let w = parts.count == 2 ? (Int(parts[0]) ?? 1280) : 1280
        let h = parts.count == 2 ? (Int(parts[1]) ?? 720) : 720
        let fps = video.fps ?? 24
        return "{w:\(w),h:\(h),fps:\(fps)}"
    }

    private func cancelPendingOutgoingCall() {
        pendingOutgoingFallback?.cancel()
        pendingOutgoingFallback = nil
        pendingOutgoingJs = nil
    }

    private func flushPendingOutgoingCall() {
        pendingOutgoingFallback?.cancel()
        pendingOutgoingFallback = nil
        guard let js = pendingOutgoingJs else { return }
        pendingOutgoingJs = nil
        ensureWebViewAttached()
        AppLogManager.shared.info("SipEngine", "Executing WebRTC makeCall after audio session readiness")
        evaluateJs(js)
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
                self.cancelPendingOutgoingCall()
                self.callStatus = .idle
                self.delegate?.engineDidDenyMicrophonePermission()
                self.delegate?.engineDidUpdateCallStatus(.idle)
                return
            }

            self.ensureWebViewAttached()
            AudioSessionManager.shared.configureAudioSessionForCall()

            let turnUrlsArg = self.turnUrlsJsArg(sip.turn?.urls)
            let turnUser = sip.turn?.username ?? ""
            let turnPass = sip.turn?.credential ?? ""
            let vArg = self.videoJsArg(video)
            let js = "makeCall('\(self.escapeForJs(target))', '\(self.escapeForJs(sip.domain))', \(turnUrlsArg), '\(self.escapeForJs(turnUser))', '\(self.escapeForJs(turnPass))', \(vArg));"

            self.cancelPendingOutgoingCall()
            self.pendingOutgoingJs = js

            let fallback = DispatchWorkItem { [weak self] in
                self?.flushPendingOutgoingCall()
            }
            self.pendingOutgoingFallback = fallback
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: fallback)

            self.activeCallerName = target
            self.activeCallerNumber = target
            self.isCameraEnabled = true
            self.callStatus = .connecting
            self.delegate?.engineDidUpdateCallStatus(.connecting)

            let callUUID = UUID()
            CallKitManager.shared.startOutgoingCall(uuid: callUUID, handle: target) { [weak self] in
                self?.cancelPendingOutgoingCall()
                self?.terminateCall()
            }
            AppLogManager.shared.info("SipEngine", "Calling target: \(target)")
        }
    }

    public func answerCall(video: VideoSettings? = nil) {
        AudioSessionManager.shared.requestMicrophonePermission { [weak self] granted in
            guard let self = self else { return }
            guard granted else {
                AppLogManager.shared.warn("SipEngine", "Cannot answer call: microphone permission denied")
                self.evaluateJs("rejectCall();")
                CallKitManager.shared.endCall()
                AudioSessionManager.shared.endAudioSession()
                self.callStatus = .idle
                self.delegate?.engineDidDenyMicrophonePermission()
                self.delegate?.engineDidUpdateCallStatus(.idle)
                return
            }

            self.ensureWebViewAttached()
            AudioSessionManager.shared.configureAudioSessionForCall()
            let vArg = self.videoJsArg(video)
            self.evaluateJs("answerCall(\(vArg));")
            self.isCameraEnabled = true
            self.callStatus = .active
            self.delegate?.engineDidUpdateCallStatus(.active)
            AppLogManager.shared.info("SipEngine", "Answering incoming call")
        }
    }

    public func transferCall(target: String) {
        let domain = lastSipCredentials?.domain ?? ""
        evaluateJs("transferCall('\(escapeForJs(target))', '\(escapeForJs(domain))');")
        AppLogManager.shared.info("SipEngine", "Transferring call to: \(target)")
    }

    public func toggleCamera() {
        let next = !isCameraEnabled
        evaluateJs("toggleCamera(\(next ? "true" : "false"));")
        DispatchQueue.main.async {
            self.isCameraEnabled = next
        }
    }

    public func switchCamera() {
        evaluateJs("switchCamera();")
    }

    public func terminateCall() {
        cancelPendingOutgoingCall()
        evaluateJs("hangupCall();")
        CallKitManager.shared.endCall()
        AudioSessionManager.shared.endAudioSession()

        DispatchQueue.main.async {
            self.callStatus = .ended
            self.isMuted = false
            self.isHeld = false
            self.incomingHasVideo = false
            self.isVideoActive = false
            self.isCameraEnabled = true
            self.delegate?.engineDidUpdateCallStatus(.ended)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                if self.callStatus == .ended {
                    self.callStatus = .idle
                    self.delegate?.engineDidUpdateCallStatus(.idle)
                }
            }
        }
        AppLogManager.shared.info("SipEngine", "Call terminated")
    }

    public func setMute(_ muted: Bool) {
        evaluateJs("toggleMute(\(muted ? "true" : "false"));")
        DispatchQueue.main.async {
            self.isMuted = muted
            AudioSessionManager.shared.setMuted(enabled: muted)
        }
    }

    public func toggleMute() {
        setMute(!isMuted)
    }

    public func setHold(_ held: Bool) {
        evaluateJs("toggleHold(\(held ? "true" : "false"));")
        DispatchQueue.main.async {
            self.isHeld = held
            if held {
                self.callStatus = .onHold
            } else {
                self.callStatus = .active
            }
            self.delegate?.engineDidUpdateCallStatus(self.callStatus)
        }
    }

    public func toggleHold() {
        setHold(!isHeld)
    }

    public func sendDTMF(_ tone: String) {
        let escaped = escapeForJs(tone)
        evaluateJs("sendDtmf('\(escaped)');")
        AppLogManager.shared.debug("SipEngine", "DTMF sent")
    }

    public func unregister() {
        pendingRegistration = nil
        lastSipCredentials = nil
        lastDisplayName = nil
        evaluateJs("destroyUA();")
        DispatchQueue.main.async {
            self.connectionStatus = .disconnected
            self.delegate?.engineDidUpdateConnectionStatus(.disconnected)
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

    private func escapeForJs(_ string: String) -> String {
        return string
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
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
                self.isReady = true
                self.pendingRegistration?()
                self.pendingRegistration = nil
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

        case "onCallProgress":
            DispatchQueue.main.async {
                self.callStatus = .ringingOutgoing
                self.delegate?.engineDidUpdateCallStatus(.ringingOutgoing)
            }

        case "onCallConfirmed":
            AudioSessionManager.shared.configureAudioSessionForCall()
            CallKitManager.shared.reportCallConnected()
            DispatchQueue.main.async {
                self.callStatus = .active
                self.delegate?.engineDidUpdateCallStatus(.active)
            }

        case "onCallEnded":
            let cause = body["cause"] as? String ?? "Ended"
            cancelPendingOutgoingCall()
            CallKitManager.shared.reportCallEndedExternally()
            AudioSessionManager.shared.endAudioSession()
            DispatchQueue.main.async {
                self.callStatus = .ended
                self.isMuted = false
                self.isHeld = false
                self.incomingHasVideo = false
                self.isVideoActive = false
                self.isCameraEnabled = true
                self.delegate?.engineDidUpdateCallStatus(.ended)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    if self.callStatus == .ended {
                        self.callStatus = .idle
                        self.delegate?.engineDidUpdateCallStatus(.idle)
                    }
                }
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
            // The engine sends "" when the caller has no display name: show the number then.
            let rawName = (body["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = !rawName.isEmpty ? rawName : (!number.isEmpty ? number : L("Unknown Number"))
            let decision = CallKitManager.shared.handleIncomingInvite(callerName: name, callerNumber: number)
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
            AppLogManager.shared.info("SipEngine", "Incoming call: \(name) (\(number))")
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

        case "onCallStatusChanged":
            if let status = body["status"] as? String {
                AppLogManager.shared.debug("SipEngine", "JS call status changed: \(status)")
            }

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
