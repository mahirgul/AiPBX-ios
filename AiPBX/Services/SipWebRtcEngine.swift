import Foundation
import UIKit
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

/// Orchestrates SIP signaling (`SipJsRuntime` + `NativeWebSocketBridge`), native WebRTC media
/// (`NativeWebRtcBridge`), CallKit, and AudioSession entirely inside the Main App process.
///
/// Architectural layer (L2): coordinates L1 engines (`SipJsRuntime`, `NativeWebSocketBridge`,
/// `NativeWebRtcBridge`) and system call services without hosting any out-of-process `WKWebView`.
public final class SipWebRtcEngine: NSObject, ObservableObject {
    public static let shared = SipWebRtcEngine()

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

    private let runtime = SipJsRuntime()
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
    private var lastBackgroundedAt: Date?
    private var lastForceReconnectAt: Date?
    private var lastForegroundResumeAt: Date?

    /// The PBX accepted a VoIP token and has push on, so it can wake the app for a call.
    /// Only then is it safe to drop the SIP registration in the background.
    public var pushWakeAvailable = false {
        didSet {
            // The app may have gone to the background before the PBX confirmed the push token.
            if pushWakeAvailable && !oldValue { goOfflineIfIdleInBackground() }
        }
    }
    /// True until the app first becomes active: a VoIP push can launch it straight into the background.
    private var isInBackground = true
    private var wentOffline = false
    private var offlineBackgroundTask: UIBackgroundTaskIdentifier = .invalid

    private override init() {
        super.init()
        configureBridges()
        CallKitManager.shared.onAudioSessionActivated = { [weak self] in
            self?.flushPendingOutgoingCall()
            self?.flushPendingIncomingAnswer()
        }
        startNetworkAndLifecycleObservers()
        runtime.startIfNeeded()
    }

    private func configureBridges() {
        runtime.onMessage = { [weak self] body in
            self?.handleJsMessage(body)
        }

        NativeWebSocketBridge.shared.onEvent = { [weak self] payload in
            self?.runtime.callFunction("__aipbxWsEvent", arguments: [payload])
        }

        let rtcBridge = NativeWebRtcBridge.shared
        rtcBridge.onResolveRequest = { [weak self] reqId, result, errorMessage, errorName in
            let safeResult: Any
            if let r = result,
               (r is Bool || r is NSNull || r is [String: Any] || r is [Any] || r is String || r is Int || r is Double) {
                safeResult = r
            } else {
                safeResult = NSNull()
            }
            self?.runtime.callFunction(
                "__aipbxRtcResolve",
                arguments: [reqId, safeResult, errorMessage ?? NSNull(), errorName ?? NSNull()]
            )
        }
        rtcBridge.onPeerEvent = { [weak self] payload in
            self?.runtime.callFunction("__aipbxRtcEvent", arguments: [payload])
        }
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
                    self.runtime.callFunction("onNetworkChanged")
                    if self.callStatus == .idle || self.callStatus == .ended {
                        if let creds = self.lastSipCredentials {
                            self.register(sip: creds, displayName: self.lastDisplayName ?? creds.sipUsername, forceReconnect: true)
                        } else {
                            self.reRegister(force: true)
                        }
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
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
    }

    @objc private func handleDidEnterBackground() {
        DispatchQueue.main.async { [weak self] in
            self?.lastBackgroundedAt = Date()
            self?.isInBackground = true
            self?.goOfflineIfIdleInBackground()
        }
    }

    /// Without a call to serve, a backgrounded app must not stay registered: iOS suspends it
    /// without closing the socket, and the PBX would keep sending INVITEs to that dead contact
    /// (until the registration expires) instead of a VoIP push.
    internal static func shouldStayOffline(inBackground: Bool, pushWakeAvailable: Bool,
                                           needsSipConnection: Bool, callStatus: CallStatus) -> Bool {
        inBackground && pushWakeAvailable && !needsSipConnection && (callStatus == .idle || callStatus == .ended)
    }

    private var shouldStayOffline: Bool {
        Self.shouldStayOffline(
            inBackground: isInBackground,
            pushWakeAvailable: pushWakeAvailable,
            needsSipConnection: CallKitManager.shared.needsSipConnection,
            callStatus: callStatus
        )
    }

    /// Unregisters shortly after the app went to the background or a background call ended.
    /// The delay lets a BYE or 603 leave first and ignores quick app switches.
    public func goOfflineIfIdleInBackground() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isInBackground, self.pushWakeAvailable,
                  self.offlineBackgroundTask == .invalid else { return }
            self.offlineBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "SipGoOffline") { [weak self] in
                self?.endOfflineBackgroundTask()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self = self else { return }
                guard self.shouldStayOffline else {
                    self.endOfflineBackgroundTask()
                    return
                }
                AppLogManager.shared.info("SipEngine", "Background: SIP unregistered, calls arrive by VoIP push")
                self.wentOffline = true
                self.pendingRegistration = nil
                self.runtime.callFunction("destroyUA")
                self.connectionStatus = .disconnected
                self.delegate?.engineDidUpdateConnectionStatus(.disconnected)
                // JsSIP sends REGISTER with Expires: 0, then closes the socket within 2 s.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                    self?.endOfflineBackgroundTask()
                }
            }
        }
    }

    private func endOfflineBackgroundTask() {
        guard offlineBackgroundTask != .invalid else { return }
        let taskId = offlineBackgroundTask
        offlineBackgroundTask = .invalid
        UIApplication.shared.endBackgroundTask(taskId)
    }

    @objc private func handleWillEnterForeground() {
        handleAppWillEnterForeground()
    }

    public func handleAppWillEnterForeground() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.isInBackground = false
            self.runtime.startIfNeeded()
            let now = Date()
            if self.wentOffline, let creds = self.lastSipCredentials {
                self.lastBackgroundedAt = nil
                self.lastForegroundResumeAt = now
                self.register(sip: creds, displayName: self.lastDisplayName ?? creds.sipUsername, forceReconnect: true)
                return
            }
            // Deduplicate back-to-back willEnterForegroundNotification + SwiftUI scenePhase(.active)
            // and avoid stomping on a VoIP push forceReconnect that just fired.
            if let lastResume = self.lastForegroundResumeAt, now.timeIntervalSince(lastResume) < 1.5 {
                return
            }
            if let lastForce = self.lastForceReconnectAt, now.timeIntervalSince(lastForce) < 1.5 {
                self.lastBackgroundedAt = nil
                self.lastForegroundResumeAt = now
                return
            }
            self.lastForegroundResumeAt = now

            guard let creds = self.lastSipCredentials else { return }
            let suspendedLong = self.lastBackgroundedAt.map { now.timeIntervalSince($0) >= 5.0 } ?? false
            self.lastBackgroundedAt = nil
            if self.isReady && (self.callStatus == .idle || self.callStatus == .ended) {
                if suspendedLong {
                    self.register(sip: creds, displayName: self.lastDisplayName ?? creds.sipUsername, forceReconnect: true)
                } else {
                    self.reRegister(force: true)
                }
            }
        }
    }

    /// Ensures the in-process JavaScriptCore SIP runtime is booted during cold background VoIP push launch.
    public func prepareForVoipWake() {
        runtime.startIfNeeded()
    }

    internal static func isValidWssUrl(_ raw: String) -> Bool {
        return NativeWebSocketBridge.validateWssUrl(raw) != nil
    }

    // MARK: - Video Container

    public func attachVideoContainer(_ container: UIView) {
        NativeWebRtcBridge.shared.attachVideoContainer(container)
    }

    public func detachVideoContainer(_ container: UIView) {
        NativeWebRtcBridge.shared.detachVideoContainer(container)
    }

    // MARK: - Testing Hook

    internal func evaluateAsyncJsForTesting(_ body: String, completion: @escaping (Any?, String?) -> Void) {
        runtime.startIfNeeded()
        runtime.evaluateAsyncScript(body, completion: completion)
    }

    // MARK: - Video Arg Helper

    private func videoArgDict(_ video: VideoSettings?) -> Any {
        guard let video = video, video.enabled else { return NSNull() }
        let parts = (video.resolution ?? "1280x720").split(separator: "x")
        let w = parts.count == 2 ? (Int(parts[0]) ?? 1280) : 1280
        let h = parts.count == 2 ? (Int(parts[1]) ?? 720) : 720
        let fps = video.fps ?? 24
        return ["w": w, "h": h, "fps": fps]
    }

    // MARK: - Public Controls

    public func register(sip: SipCredentials, displayName: String, forceReconnect: Bool = false) {
        guard Self.isValidWssUrl(sip.wsUrl) else {
            AppLogManager.shared.error("SipEngine", "Rejected non-WSS SIP WebSocket URL")
            DispatchQueue.main.async {
                self.connectionStatus = .disconnected
                self.delegate?.engineDidUpdateConnectionStatus(.disconnected)
            }
            return
        }
        guard !sip.sipPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            AppLogManager.shared.warn("SipEngine", "Skipped SIP registration: empty SIP password (enable Mobile Phone Mode for extension \(sip.extensionNumber))")
            unregister()
            return
        }
        runtime.startIfNeeded()

        let apply = { [weak self] in
            guard let self = self else { return }
            self.lastSipCredentials = sip
            self.lastDisplayName = displayName
            if self.shouldStayOffline {
                // Network change or token refresh in the background: register on the next push or foreground.
                self.wentOffline = true
                AppLogManager.shared.debug("SipEngine", "Registration deferred: idle in background")
                return
            }
            self.wentOffline = false
            if forceReconnect {
                self.lastForceReconnectAt = Date()
            }

            let action = { [weak self] in
                guard let self = self else { return }
                let cleanTurnUrls = (sip.turn?.urls ?? [])
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                self.runtime.callFunction(
                    "initUA",
                    arguments: [
                        sip.wsUrl,
                        sip.sipUsername,
                        sip.sipPassword,
                        sip.domain,
                        displayName,
                        cleanTurnUrls,
                        sip.turn?.username ?? "",
                        sip.turn?.credential ?? "",
                        forceReconnect,
                    ]
                )
                AppLogManager.shared.info("SipEngine", "Register called for user (forceReconnect=\(forceReconnect))")
            }

            if self.isReady {
                action()
            } else {
                self.pendingRegistration = action
            }
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    public func reRegister(force: Bool = false) {
        guard isReady else { return }
        runtime.callFunction("reRegister", arguments: [force])
    }

    public func checkEngineStatus() {
        guard isReady else { return }
        runtime.callFunction("checkEngineStatus")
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
        AppLogManager.shared.info("SipEngine", "Executing WebRTC makeCall after audio session readiness")
        act()
    }

    private func flushPendingIncomingAnswer() {
        pendingIncomingAnswerFallback?.cancel()
        pendingIncomingAnswerFallback = nil
        guard let act = pendingIncomingAnswerAction else { return }
        pendingIncomingAnswerAction = nil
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

            AudioSessionManager.shared.configureAudioSessionForCall()

            let cleanTurnUrls = (sip.turn?.urls ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let videoArg = self.videoArgDict(video)

            self.cancelPendingCalls()
            self.pendingOutgoingAction = { [weak self] in
                self?.runtime.callFunction(
                    "makeCall",
                    arguments: [
                        target,
                        sip.domain,
                        cleanTurnUrls,
                        sip.turn?.username ?? "",
                        sip.turn?.credential ?? "",
                        videoArg,
                    ]
                )
            }

            let fallback = DispatchWorkItem { [weak self] in
                AudioSessionManager.shared.activateAudioForSimulatorFallbackIfNeeded()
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
                self.runtime.callFunction("rejectCall")
                CallKitManager.shared.endCall()
                AudioSessionManager.shared.resetForCallEnded()
                self.callStatus = .idle
                self.delegate?.engineDidDenyMicrophonePermission()
                self.delegate?.engineDidUpdateCallStatus(.idle)
                return
            }

            let videoArg = self.videoArgDict(video)
            self.isCameraEnabled = true

            // Avoid racing CallKit's AVAudioSession activation (prevents one-way/silent audio).
            if AudioSessionManager.shared.isCallKitAudioActive {
                self.runtime.callFunction("answerCall", arguments: [videoArg])
            } else {
                self.pendingIncomingAnswerFallback?.cancel()
                self.pendingIncomingAnswerAction = { [weak self] in
                    self?.runtime.callFunction("answerCall", arguments: [videoArg])
                }
                let fallback = DispatchWorkItem { [weak self] in
                    AudioSessionManager.shared.activateAudioForSimulatorFallbackIfNeeded()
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
        runtime.callFunction("transferCall", arguments: [target, domain])
        AppLogManager.shared.info("SipEngine", "Transferring call")
    }

    public func toggleCamera() {
        let next = !isCameraEnabled
        runtime.callFunction("toggleCamera", arguments: [next])
        DispatchQueue.main.async {
            self.isCameraEnabled = next
        }
    }

    public func switchCamera() {
        runtime.callFunction("switchCamera")
    }

    public func terminateCall() {
        cancelPendingCalls()
        runtime.callFunction("hangupCall")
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
        runtime.callFunction("toggleMute", arguments: [muted])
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
        runtime.callFunction("toggleHold", arguments: [held])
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
        runtime.callFunction("sendDtmf", arguments: [tone])
        AppLogManager.shared.debug("SipEngine", "DTMF sent")
    }

    public func unregister() {
        cancelPendingCalls()
        let hadCall = callStatus != .idle && callStatus != .ended
        pendingRegistration = nil
        lastSipCredentials = nil
        lastDisplayName = nil
        wentOffline = false
        runtime.callFunction("destroyUA")
        NativeWebSocketBridge.shared.closeAll()
        NativeWebRtcBridge.shared.resetAll()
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

    // MARK: - In-Process JS Bridge Routing

    private func handleJsMessage(_ body: [String: Any]) {
        guard let action = body["action"] as? String else { return }

        if action.hasPrefix("ws_") {
            NativeWebSocketBridge.shared.handleBridgeMessage(action: action, body: body)
            return
        }

        if action.hasPrefix("rtc_") {
            NativeWebRtcBridge.shared.handleBridgeMessage(action: action, body: body)
            return
        }

        if action == "log" {
            if let msg = body["message"] as? String {
                AppLogManager.shared.debug("WebRTC-JS", msg)
            }
            return
        }

        DispatchQueue.main.async { [weak self] in
            self?.handleSipControlMessage(action: action, body: body)
        }
    }

    private func handleSipControlMessage(action: String, body: [String: Any]) {
        switch action {
        case "onEngineReady":
            AppLogManager.shared.info("SipEngine", "In-process JavaScriptCore SIP engine is ready")
            self.isReady = true
            if let pending = self.pendingRegistration {
                self.pendingRegistration = nil
                pending()
            }

        case "onStatusChanged":
            if let statusStr = body["status"] as? String {
                let status = ConnectionStatus(rawValue: statusStr) ?? .disconnected
                self.connectionStatus = status
                self.delegate?.engineDidUpdateConnectionStatus(status)
                AppLogManager.shared.info("SipEngine", "SIP status: \(statusStr)")
                if status == .connected {
                    CallKitManager.shared.sipDidRegister()
                }
            }

        case "onStatusQueryResponse":
            let isReg = body["isRegistered"] as? Bool ?? false
            let isConn = body["isConnected"] as? Bool ?? false
            let next: ConnectionStatus = isReg ? .connected : (isConn ? .connecting : .disconnected)
            if self.connectionStatus != next {
                self.connectionStatus = next
                self.delegate?.engineDidUpdateConnectionStatus(next)
            }

        case "onAuthFailed":
            let code = (body["code"] as? NSNumber)?.intValue ?? 0
            AppLogManager.shared.warn("SipEngine", "SIP auth rejected (code=\(code))")
            self.connectionStatus = .disconnected
            self.delegate?.engineDidUpdateConnectionStatus(.disconnected)

        case "onProgressWithRingback":
            let localTone = body["localTone"] as? Bool ?? true
            if self.callStatus == .connecting || self.callStatus == .ringingOutgoing {
                self.localRingbackAllowed = localTone
                self.callStatus = .ringingOutgoing
                self.delegate?.engineDidUpdateCallStatus(.ringingOutgoing)
            }

        case "onCallProgress":
            if self.callStatus == .connecting || self.callStatus == .ringingOutgoing {
                self.localRingbackAllowed = true
                self.callStatus = .ringingOutgoing
                self.delegate?.engineDidUpdateCallStatus(.ringingOutgoing)
            }

        case "onCallConfirmed":
            CallKitManager.shared.reportCallConnected()
            self.localRingbackAllowed = false
            self.callStatus = .active
            self.delegate?.engineDidUpdateCallStatus(.active)

        case "onHoldStateChanged":
            let held = body["held"] as? Bool ?? false
            if self.callStatus == .active || self.callStatus == .onHold {
                self.isHeld = held
                self.callStatus = held ? .onHold : .active
                self.delegate?.engineDidUpdateCallStatus(self.callStatus)
            }

        case "onTransferState", "onConsultStateChanged":
            let state = body["state"] as? String ?? ""
            AppLogManager.shared.info("SipEngine", "\(action): \(state)")

        case "onCallEnded":
            let cause = body["cause"] as? String ?? "Ended"
            cancelPendingCalls()
            CallKitManager.shared.reportCallEndedExternally()
            AudioSessionManager.shared.resetForCallEnded()
            self.resetCallState(endDelay: 1.0)
            AppLogManager.shared.info("SipEngine", "Call ended: \(cause)")

        case "setIncomingVideo":
            let hasVideo = body["hasVideo"] as? Bool ?? false
            self.incomingHasVideo = hasVideo

        case "onVideoActive":
            let active = body["active"] as? Bool ?? false
            self.isVideoActive = active
            if active {
                AudioSessionManager.shared.promoteSpeakerForVideoIfEarpiece()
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
                runtime.callFunction("rejectCall")
                PushRegistrationManager.shared.endVoipWakeBackgroundTask()
                break
            }
            self.activeCallerName = name
            self.activeCallerNumber = number
            self.callStatus = .ringingIncoming
            self.delegate?.engineDidReceiveIncomingCall(callerName: name, callerNumber: number)
            self.delegate?.engineDidUpdateCallStatus(.ringingIncoming)
            AppLogManager.shared.info("SipEngine", "Incoming call received (video=\(hasVideo))")
            switch decision {
            case .ring:
                break
            case .answer:
                // Answered on the CallKit screen while the INVITE was on its way.
                Task { @MainActor in
                    let videoCfg: VideoSettings? = (hasVideo && AppState.shared.isVideoCallsEnabled)
                        ? (AppState.shared.features?.video ?? VideoSettings(enabled: true, resolution: "1280x720", fps: 24))
                        : nil
                    self.answerCall(video: videoCfg)
                }
            case .reject:
                break
            }

        case "onRemoteAudioPlaying":
            AppLogManager.shared.info("SipEngine", "Remote audio playback confirmed active")

        default:
            break
        }
    }
}
