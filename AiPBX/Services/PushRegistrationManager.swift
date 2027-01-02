import Foundation
import PushKit
import UIKit

/// APNs (chat, test) and PushKit VoIP (incoming call) tokens, sent to the PBX
/// through api/mobile/fcm_token.php like Android's FCM token. A VoIP push for
/// an incoming call is reported to CallKit at once (iOS requires it) and the
/// SIP connection is brought back so the PBX can deliver the INVITE: the iOS
/// counterpart of Android's AiPbxFirebaseMessagingService.
public final class PushRegistrationManager: NSObject, PKPushRegistryDelegate {
    public static let shared = PushRegistrationManager()

    private var voipRegistry: PKPushRegistry?
    private var apnsToken: String?
    private var voipToken: String?
    /// The token pair last accepted by the server, so a relaunch does not re-send it immediately,
    /// while still refreshing at least every 12 hours to keep `sys_mobile_devices.updated_at` fresh.
    private var lastSent: String?
    private var lastSentAt: Date?
    private static let refreshInterval: TimeInterval = 12 * 3600
    private var deviceTransaction: Task<Void, Never>?
    private var clearVoipToken = false
    private var wakeBackgroundTask: UIBackgroundTaskIdentifier = .invalid

    private override init() {
        super.init()
    }

    /// Stable per-install id; Android sends its own device id the same way.
    @MainActor
    public var deviceId: String {
        UIDevice.current.identifierForVendor?.uuidString ?? "ios-unknown"
    }

    /// Called at launch: PushKit must be registered early so a VoIP push that
    /// launched the app is delivered.
    public func start() {
        guard voipRegistry == nil else { return }
        let registry = PKPushRegistry(queue: .main)
        registry.delegate = self
        registry.desiredPushTypes = [.voIP]
        voipRegistry = registry
    }

    public func didReceiveApnsToken(_ data: Data) {
        Task { @MainActor in
            apnsToken = data.map { String(format: "%02.2hhx", $0) }.joined()
            AppLogManager.shared.info("Push", "APNs token received")
            uploadIfPossible()
        }
    }

    /// Sends the tokens when signed in. Called on sign-in and whenever a token changes.
    @MainActor
    public func uploadIfPossible() {
        let state = AppState.shared
        guard state.isLoggedIn, let token = state.token, !token.isEmpty else { return }
        guard apnsToken != nil || voipToken != nil || clearVoipToken else { return }
        let base = state.baseUrl
        let id = deviceId
        let apns = apnsToken
        let voip = voipToken
        let clear = clearVoipToken
        let key = "\(base)|\(token)|\(apns ?? "")|\(voip ?? "")|\(clear)"
        let previous = deviceTransaction
        deviceTransaction = Task { @MainActor in
            await previous?.value
            let recentlySent = key == lastSent
                && lastSentAt.map { Date().timeIntervalSince($0) < Self.refreshInterval } == true
            guard state.isLoggedIn, state.baseUrl == base, state.token == token else { return }
            let pushWakeAvailable = voip != nil && state.pushEnabledOnServer == true
            guard !recentlySent else {
                SipWebRtcEngine.shared.pushWakeAvailable = pushWakeAvailable
                return
            }
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
            do {
                try await ApiClient.shared.registerPushDevice(
                    baseUrl: base, token: token, deviceId: id, apnsToken: apns, voipToken: voip,
                    deviceName: UIDevice.current.name, appVersion: version, clearVoipToken: clear)
                if state.isLoggedIn && state.baseUrl == base && state.token == token {
                    lastSent = key
                    lastSentAt = Date()
                    SipWebRtcEngine.shared.pushWakeAvailable = pushWakeAvailable
                }
                AppLogManager.shared.info("Push", "Push tokens registered with the PBX")
            } catch {
                AppLogManager.shared.warn("Push", "Could not register push tokens: \(error.localizedDescription)")
            }
        }
    }

    /// Sign-out: the PBX stops pushing to this iPhone.
    @MainActor
    public func unregister(baseUrl: String, token: String) {
        lastSent = nil
        lastSentAt = nil
        SipWebRtcEngine.shared.pushWakeAvailable = false
        let id = deviceId
        let previous = deviceTransaction
        deviceTransaction = Task { @MainActor in
            await previous?.value
            try? await ApiClient.shared.unregisterPushDevice(baseUrl: baseUrl, token: token, deviceId: id)
            lastSent = nil
            lastSentAt = nil
        }
    }

    /// Acquires a named background execution assertion so iOS keeps the app & WKWebView
    /// alive after PushKit's completion() returns while SIP registers and receives the INVITE.
    public func beginVoipWakeBackgroundTask() {
        let work = { [weak self] in
            guard let self = self else { return }
            self.endVoipWakeBackgroundTask()
            self.wakeBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "VoIPPushWake") { [weak self] in
                AppLogManager.shared.warn("Push", "VoIP push wake background task expired")
                CallKitManager.shared.failPushedCall()
                self?.endVoipWakeBackgroundTask()
            }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    public func endVoipWakeBackgroundTask() {
        let work = { [weak self] in
            // Every end of a call passes here, also when the wake task ended at answer.
            SipWebRtcEngine.shared.goOfflineIfIdleInBackground()
            guard let self = self, self.wakeBackgroundTask != .invalid else { return }
            let taskId = self.wakeBackgroundTask
            self.wakeBackgroundTask = .invalid
            UIApplication.shared.endBackgroundTask(taskId)
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    internal static func extractString(_ raw: Any?) -> String {
        if let s = raw as? String {
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let n = raw as? NSNumber {
            return n.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    // MARK: - PKPushRegistryDelegate

    public func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
        guard type == .voIP else { return }
        let token = pushCredentials.token
        Task { @MainActor in
            voipToken = token.map { String(format: "%02.2hhx", $0) }.joined()
            clearVoipToken = false
            AppLogManager.shared.info("Push", "VoIP push token received")
            uploadIfPossible()
        }
    }

    public func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
        guard type == .voIP else { return }
        Task { @MainActor in
            voipToken = nil
            clearVoipToken = true
            SipWebRtcEngine.shared.pushWakeAvailable = false
            lastSent = nil
            lastSentAt = nil
            AppLogManager.shared.warn("Push", "VoIP push token invalidated")
            uploadIfPossible()
        }
    }

    public func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload,
                             for type: PKPushType, completion: @escaping () -> Void) {
        guard type == .voIP else {
            completion()
            return
        }
        let data = payload.dictionaryPayload
        let callerId = Self.extractString(data["caller_id"])
        let rawName = Self.extractString(data["caller_name"])
        let displayHandle = callerId.isEmpty ? L("Unknown Number") : callerId
        let callerName = rawName.isEmpty ? displayHandle : rawName
        let callId = Self.extractString(data["call_id"]).isEmpty ? Self.extractString(data["uuid"]) : Self.extractString(data["call_id"])
        let hasVideo: Bool = {
            if let b = data["video"] as? Bool { return b }
            let s = Self.extractString(data["video"]).lowercased()
            return s == "1" || s == "true"
        }()

        // Keep process + WKWebView alive across PushKit completion() until SIP INVITE arrives or times out.
        beginVoipWakeBackgroundTask()
        // Warm up WKWebView eagerly during cold background VoIP launch.
        SipWebRtcEngine.shared.prepareForVoipWake()

        AppLogManager.shared.info("Push", "VoIP push received (hasVideo=\(hasVideo))")

        // iOS ends the app (and eventually stops VoIP pushes) if a VoIP push
        // is not reported to CallKit synchronously before returning.
        CallKitManager.shared.reportPushedIncomingCall(
            callerName: callerName,
            callerNumber: displayHandle,
            callId: callId.isEmpty ? nil : callId,
            hasVideo: hasVideo
        ) { _ in
            completion()
        }

        Task { @MainActor in
            await AppState.shared.wakeForIncomingCall()
        }
    }
}
