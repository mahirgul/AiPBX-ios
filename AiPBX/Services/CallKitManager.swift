import Foundation
import CallKit
import AVFoundation

public final class CallKitManager: NSObject, CXProviderDelegate {
    public static let shared = CallKitManager()

    private let provider: CXProvider
    private let callController = CXCallController()
    private var currentCallUUID: UUID?

    /// A call reported from a VoIP push whose SIP INVITE has not arrived yet.
    private var pushCallUUID: UUID?
    private var pushCallId: String?
    private var pushCallCallerNumber: String?
    private var pushCallAnswered = false
    private var pushCallTimeout: DispatchWorkItem?
    /// Correlated declined pushed call so declining Call A never rejects an unrelated Call B.
    private struct DeclinedPushRecord {
        let callId: String?
        let normalizedCaller: String
        /// Its INVITE is rejected until then, as long as the PBX may still send it.
        let until: Date
        /// The app stays registered for it until then.
        let connectedUntil: Date
    }
    private var declinedPush: DeclinedPushRecord?
    /// How long a pushed call waits for the INVITE (the PBX waits up to 30 s for the app).
    private static let pushCallWait: TimeInterval = 35
    /// Once registered, the INVITE follows within a second (the PBX polls every 0.5 s).
    /// Nothing after this long means the caller has hung up.
    private static let inviteWaitAfterRegister: TimeInterval = 8
    /// How long the app stays registered to reject a declined call's INVITE. Shorter than `pushCallWait`:
    /// iOS allows about 30 s in the background and the app must still unregister in that time.
    private static let declinedInviteWait: TimeInterval = 20

    /// What the SIP engine should do with an INVITE.
    public enum IncomingCallDecision {
        /// Ring (the CallKit call is already showing or was just reported).
        case ring
        /// The user already answered the pushed call: answer the INVITE at once.
        case answer
        /// The user already declined the pushed call: reject the INVITE.
        case reject
    }

    public var onAnswerCall: (() -> Void)?
    public var onEndCall: (() -> Void)?
    public var onSetMute: ((Bool) -> Void)?
    public var onSetHold: ((Bool) -> Void)?
    public var onPlayDTMF: ((String) -> Void)?
    public var onAudioSessionActivated: (() -> Void)?

    public var hasActiveCallUUID: Bool {
        currentCallUUID != nil
    }

    /// A call is up, announced by a push, or declined with its INVITE still to be rejected.
    public var needsSipConnection: Bool {
        currentCallUUID != nil || pushCallUUID != nil || (declinedPush.map { $0.connectedUntil > Date() } ?? false)
    }

    private override init() {
        let configuration = CXProviderConfiguration()
        configuration.supportsVideo = true
        configuration.maximumCallsPerCallGroup = 1
        configuration.supportedHandleTypes = [.generic]

        self.provider = CXProvider(configuration: configuration)
        super.init()
        self.provider.setDelegate(self, queue: DispatchQueue.main)
    }

    internal static func normalizeCallerKey(_ number: String) -> String {
        let digits = number.filter { $0.isNumber || $0 == "+" || $0 == "*" || $0 == "#" }
        return digits.isEmpty ? number.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() : digits
    }

    internal static func shouldRejectDeclinedInvite(declinedCaller: String, incomingCaller: String, until: Date, now: Date = Date()) -> Bool {
        guard until > now else { return false }
        let a = normalizeCallerKey(declinedCaller)
        let b = normalizeCallerKey(incomingCaller)
        if a.isEmpty || b.isEmpty { return false }
        return a == b || a.hasSuffix(b) || b.hasSuffix(a)
    }

    public func reportIncomingCall(uuid: UUID, callerName: String, callerNumber: String,
                                   hasVideo: Bool = false,
                                   keepAsCurrent: Bool = true, completion: ((Error?) -> Void)? = nil) {
        let safeNumber = callerNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? L("Unknown Number") : callerNumber
        let safeName = callerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? safeNumber : callerName

        if keepAsCurrent {
            currentCallUUID = uuid
        }
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: safeNumber)
        update.localizedCallerName = safeName
        update.hasVideo = hasVideo
        update.supportsDTMF = true
        update.supportsHolding = true
        update.supportsGrouping = false
        update.supportsUngrouping = false

        provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
            DispatchQueue.main.async {
                if let error = error {
                    if self?.currentCallUUID == uuid { self?.currentCallUUID = nil }
                    if self?.pushCallUUID == uuid { self?.clearPushCall() }
                    AppLogManager.shared.error("CallKit", "Failed to report incoming call: \(error.localizedDescription)")
                } else {
                    AppLogManager.shared.info("CallKit", "Reported incoming call (hasVideo=\(hasVideo))")
                }
                completion?(error)
            }
        }
    }

    /// Reports the call a VoIP push announced. iOS requires reportNewIncomingCall
    /// synchronously for every VoIP push, even when busy or on duplicate push retries.
    public func reportPushedIncomingCall(callerName: String, callerNumber: String,
                                         callId: String? = nil, hasVideo: Bool = false,
                                         completion: @escaping (Error?) -> Void) {
        let uuid = UUID()
        let isDuplicate = (callId != nil && callId == pushCallId)
        if currentCallUUID != nil || isDuplicate {
            // Busy or duplicate push retry: satisfy iOS PushKit contract, then end the extra UUID only if report succeeded.
            reportIncomingCall(uuid: uuid, callerName: callerName, callerNumber: callerNumber, hasVideo: hasVideo, keepAsCurrent: false) { [weak self] error in
                if error == nil {
                    self?.provider.reportCall(with: uuid, endedAt: Date(), reason: .unanswered)
                }
                completion(error)
            }
            return
        }

        pushCallUUID = uuid
        pushCallId = callId
        pushCallCallerNumber = callerNumber
        pushCallAnswered = false
        declinedPush = nil
        reportIncomingCall(uuid: uuid, callerName: callerName, callerNumber: callerNumber, hasVideo: hasVideo, completion: completion)

        let timeout = DispatchWorkItem { [weak self] in
            self?.expirePushedCall(uuid, reason: .failed)
        }
        pushCallTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pushCallWait, execute: timeout)
    }

    /// Called by the SIP engine when it is registered: a pushed call whose INVITE still does
    /// not come was given up by the caller, so it must not ring on until `pushCallWait`.
    public func sipDidRegister() {
        guard let uuid = pushCallUUID else { return }
        // Replaces the running timeout: after a reconnect only the latest registration counts.
        pushCallTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            self?.expirePushedCall(uuid, reason: .unanswered)
        }
        pushCallTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.inviteWaitAfterRegister, execute: timeout)
    }

    private func expirePushedCall(_ uuid: UUID, reason: CXCallEndedReason) {
        guard pushCallUUID == uuid else { return }
        AppLogManager.shared.warn("CallKit", "The pushed call's INVITE did not arrive; ending it")
        provider.reportCall(with: uuid, endedAt: Date(), reason: reason)
        if currentCallUUID == uuid { currentCallUUID = nil }
        clearPushCall()
        AudioSessionManager.shared.resetForCallEnded()
        PushRegistrationManager.shared.endVoipWakeBackgroundTask()
    }

    /// Called by the SIP engine for every INVITE. A call announced by a push
    /// keeps its CallKit entry (no second ringing screen); any other call is
    /// reported as new.
    public func handleIncomingInvite(callerName: String, callerNumber: String, hasVideo: Bool = false) -> IncomingCallDecision {
        if let declined = declinedPush {
            if declined.until <= Date() {
                declinedPush = nil
            } else if Self.shouldRejectDeclinedInvite(declinedCaller: declined.normalizedCaller, incomingCaller: callerNumber, until: declined.until) {
                declinedPush = nil
                return .reject
            }
        }

        guard let uuid = pushCallUUID else {
            if currentCallUUID == nil {
                reportIncomingCall(uuid: UUID(), callerName: callerName, callerNumber: callerNumber, hasVideo: hasVideo)
            }
            return .ring
        }

        let answered = pushCallAnswered
        clearPushCall()
        currentCallUUID = uuid
        let update = CXCallUpdate()
        let safeNumber = callerNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? L("Unknown Number") : callerNumber
        update.remoteHandle = CXHandle(type: .generic, value: safeNumber)
        update.localizedCallerName = callerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? safeNumber : callerName
        update.hasVideo = hasVideo
        provider.reportCall(with: uuid, updated: update)
        return answered ? .answer : .ring
    }

    /// The pushed call cannot be delivered (no saved session): stop ringing now.
    public func failPushedCall() {
        let work = { [weak self] in
            guard let self = self, let uuid = self.pushCallUUID else { return }
            self.provider.reportCall(with: uuid, endedAt: Date(), reason: .failed)
            if self.currentCallUUID == uuid { self.currentCallUUID = nil }
            self.clearPushCall()
            PushRegistrationManager.shared.endVoipWakeBackgroundTask()
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    private func clearPushCall() {
        pushCallTimeout?.cancel()
        pushCallTimeout = nil
        pushCallUUID = nil
        pushCallId = nil
        pushCallCallerNumber = nil
        pushCallAnswered = false
    }

    public func startOutgoingCall(uuid: UUID, handle: String, isVideo: Bool = false, onFailure: @escaping () -> Void) {
        let work = { [weak self] in
            guard let self = self else { return }
            self.currentCallUUID = uuid
            let handleObj = CXHandle(type: .generic, value: handle)
            let action = CXStartCallAction(call: uuid, handle: handleObj)
            action.isVideo = isVideo
            let transaction = CXTransaction(action: action)

            self.callController.request(transaction) { [weak self] error in
                if let error = error {
                    DispatchQueue.main.async {
                        guard self?.currentCallUUID == uuid else { return }
                        self?.currentCallUUID = nil
                        onFailure()
                    }
                    AppLogManager.shared.error("CallKit", "Failed to start outgoing call: \(error.localizedDescription)")
                } else {
                    AppLogManager.shared.info("CallKit", "Started outgoing call (video=\(isVideo))")
                }
            }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    /// Routes in-app Answer through CallKit so Lock Screen, audio session activation, and call timer stay synchronized.
    public func requestAnswerCurrentCall(fallback: @escaping () -> Void) {
        let work = { [weak self] in
            guard let self = self, let uuid = self.currentCallUUID else {
                fallback()
                return
            }
            let action = CXAnswerCallAction(call: uuid)
            self.callController.request(CXTransaction(action: action)) { error in
                if let error = error {
                    AppLogManager.shared.warn("CallKit", "Request answer error: \(error.localizedDescription)")
                    DispatchQueue.main.async { fallback() }
                }
            }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    /// Routes in-app Mute toggle through CallKit so Lock Screen / CarPlay / Bluetooth headset stay synchronized.
    public func requestSetMute(_ muted: Bool, fallback: @escaping () -> Void) {
        let work = { [weak self] in
            guard let self = self, let uuid = self.currentCallUUID else {
                fallback()
                return
            }
            let action = CXSetMutedCallAction(call: uuid, muted: muted)
            self.callController.request(CXTransaction(action: action)) { error in
                if let error = error {
                    AppLogManager.shared.warn("CallKit", "Request mute error: \(error.localizedDescription)")
                    DispatchQueue.main.async { fallback() }
                }
            }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    /// Routes in-app Hold toggle through CallKit so Lock Screen / audio session state stay synchronized.
    public func requestSetHold(_ held: Bool, fallback: @escaping () -> Void) {
        let work = { [weak self] in
            guard let self = self, let uuid = self.currentCallUUID else {
                fallback()
                return
            }
            let action = CXSetHeldCallAction(call: uuid, onHold: held)
            self.callController.request(CXTransaction(action: action)) { error in
                if let error = error {
                    AppLogManager.shared.warn("CallKit", "Request hold error: \(error.localizedDescription)")
                    DispatchQueue.main.async { fallback() }
                }
            }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    public func reportCallConnected() {
        let work = { [weak self] in
            guard let self = self, let uuid = self.currentCallUUID else { return }
            self.provider.reportOutgoingCall(with: uuid, connectedAt: Date())
            PushRegistrationManager.shared.endVoipWakeBackgroundTask()
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    public func endCall() {
        let work = { [weak self] in
            guard let self = self, let uuid = self.currentCallUUID else { return }
            let endCallAction = CXEndCallAction(call: uuid)
            let transaction = CXTransaction(action: endCallAction)

            self.callController.request(transaction) { error in
                if let error = error {
                    AppLogManager.shared.warn("CallKit", "Request end call error: \(error.localizedDescription)")
                }
            }
            self.currentCallUUID = nil
            PushRegistrationManager.shared.endVoipWakeBackgroundTask()
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    public func reportCallEndedExternally(reason: CXCallEndedReason = .remoteEnded) {
        let work = { [weak self] in
            guard let self = self, let uuid = self.currentCallUUID else { return }
            self.provider.reportCall(with: uuid, endedAt: Date(), reason: reason)
            self.currentCallUUID = nil
            self.clearPushCall()
            PushRegistrationManager.shared.endVoipWakeBackgroundTask()
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    // MARK: - CXProviderDelegate

    public func providerDidReset(_ provider: CXProvider) {
        AppLogManager.shared.info("CallKit", "Provider did reset")
        AudioSessionManager.shared.callKitDidDeactivate(nil)
        AudioSessionManager.shared.resetForCallEnded()
        currentCallUUID = nil
        clearPushCall()
        PushRegistrationManager.shared.endVoipWakeBackgroundTask()
    }

    public func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        AppLogManager.shared.info("CallKit", "Performing outgoing call action via CallKit")
        AudioSessionManager.shared.configureAudioSessionForCall()
        provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: Date())
        action.fulfill()
    }

    public func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        AppLogManager.shared.info("CallKit", "User answered call via CallKit")
        AudioSessionManager.shared.configureAudioSessionForCall()
        if action.callUUID == pushCallUUID {
            // The INVITE is still on its way: it is answered when it arrives.
            pushCallAnswered = true
        } else {
            onAnswerCall?()
        }
        action.fulfill()
    }

    public func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        AppLogManager.shared.info("CallKit", "User ended call via CallKit")
        if action.callUUID == pushCallUUID {
            // Declined before the INVITE arrived: record correlated caller so unrelated calls are unaffected.
            declinedPush = DeclinedPushRecord(
                callId: pushCallId,
                normalizedCaller: pushCallCallerNumber ?? "",
                until: Date().addingTimeInterval(Self.pushCallWait),
                connectedUntil: Date().addingTimeInterval(Self.declinedInviteWait)
            )
            clearPushCall()
            if currentCallUUID == action.callUUID {
                currentCallUUID = nil
                AudioSessionManager.shared.resetForCallEnded()
            }
            // Stay awake to reject the INVITE, so the caller is not left ringing.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.declinedInviteWait) { [weak self] in
                guard let self = self, !self.needsSipConnection else { return }
                PushRegistrationManager.shared.endVoipWakeBackgroundTask()
            }
        } else if currentCallUUID == action.callUUID {
            currentCallUUID = nil
            AudioSessionManager.shared.resetForCallEnded()
            onEndCall?()
            PushRegistrationManager.shared.endVoipWakeBackgroundTask()
        }
        action.fulfill()
    }

    public func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        AppLogManager.shared.info("CallKit", "User toggled mute: \(action.isMuted)")
        AudioSessionManager.shared.setMuted(enabled: action.isMuted)
        onSetMute?(action.isMuted)
        action.fulfill()
    }

    public func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        AppLogManager.shared.info("CallKit", "User toggled hold: \(action.isOnHold)")
        onSetHold?(action.isOnHold)
        action.fulfill()
    }

    public func provider(_ provider: CXProvider, perform action: CXPlayDTMFCallAction) {
        AppLogManager.shared.info("CallKit", "User sent DTMF via CallKit")
        onPlayDTMF?(action.digits)
        action.fulfill()
    }

    public func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        AppLogManager.shared.info("CallKit", "Audio session activated by CallKit")
        AudioSessionManager.shared.callKitDidActivate(audioSession)
        DispatchQueue.main.async { [weak self] in
            self?.onAudioSessionActivated?()
        }
    }

    public func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        AppLogManager.shared.info("CallKit", "Audio session deactivated by CallKit")
        AudioSessionManager.shared.callKitDidDeactivate(audioSession)
    }
}
