import Foundation
import AVFoundation

public final class AudioSessionManager: NSObject, ObservableObject {
    public static let shared = AudioSessionManager()

    @Published public private(set) var isSpeakerOn: Bool = false
    @Published public private(set) var isMuted: Bool = false

    private let stateLock = NSLock()
    private var _callKitOwnsAudioSession = false
    private var _voicemailPlaybackActive = false

    public var isCallKitAudioActive: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _callKitOwnsAudioSession
    }

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRouteChange(_:)),
            name: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance()
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleRouteChange(_ notification: Notification) {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        let speakerActive = outputs.contains { $0.portType == .builtInSpeaker }
        DispatchQueue.main.async {
            if self.isSpeakerOn != speakerActive {
                self.isSpeakerOn = speakerActive
            }
        }
    }

    public var isMicrophoneAuthorized: Bool {
        if #available(iOS 17.0, *) {
            return AVAudioApplication.shared.recordPermission == .granted
        }
        return AVAudioSession.sharedInstance().recordPermission == .granted
    }

    public func requestMicrophonePermission(completion: @escaping (Bool) -> Void) {
        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted:
                DispatchQueue.main.async { completion(true) }
            case .denied:
                AppLogManager.shared.warn("AudioSession", "Microphone permission previously denied")
                DispatchQueue.main.async { completion(false) }
            case .undetermined:
                AppLogManager.shared.info("AudioSession", "Requesting native microphone permission (iOS 17+)")
                AVAudioApplication.requestRecordPermission { granted in
                    AppLogManager.shared.info("AudioSession", "Microphone permission granted: \(granted)")
                    DispatchQueue.main.async { completion(granted) }
                }
            @unknown default:
                DispatchQueue.main.async { completion(false) }
            }
            return
        }

        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted:
            DispatchQueue.main.async { completion(true) }
        case .denied:
            AppLogManager.shared.warn("AudioSession", "Microphone permission previously denied")
            DispatchQueue.main.async { completion(false) }
        case .undetermined:
            AppLogManager.shared.info("AudioSession", "Requesting native microphone permission")
            session.requestRecordPermission { granted in
                AppLogManager.shared.info("AudioSession", "Microphone permission granted: \(granted)")
                DispatchQueue.main.async { completion(granted) }
            }
        @unknown default:
            DispatchQueue.main.async { completion(false) }
        }
    }

    public func configureAudioSessionForCall() {
        let session = AVAudioSession.sharedInstance()
        do {
            // Use HFP (.allowBluetooth) only in .voiceChat so Bluetooth headsets use bidirectional audio instead of A2DP output + iPhone mic.
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth])
            AppLogManager.shared.info("AudioSession", "AVAudioSession category configured for voice call")
        } catch {
            AppLogManager.shared.error("AudioSession", "Failed to configure audio session category: \(error.localizedDescription)")
        }
    }

    public func callKitDidActivate() {
        stateLock.lock()
        _callKitOwnsAudioSession = true
        _voicemailPlaybackActive = false
        stateLock.unlock()
        // Sync speaker flag with actual CallKit route.
        let speakerActive = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
        DispatchQueue.main.async { self.isSpeakerOn = speakerActive }
    }

    /// CallKit deactivates audio both when a call ends and when a call is placed on hold;
    /// preserve `isMuted` across hold and only clear mute in `resetForCallEnded()`.
    public func callKitDidDeactivate() {
        stateLock.lock()
        _callKitOwnsAudioSession = false
        stateLock.unlock()
        deactivateSessionIfOwned(resetMute: false)
    }

    public func endAudioSession() {
        resetForCallEnded()
    }

    public func resetForCallEnded() {
        deactivateSessionIfOwned(resetMute: true)
    }

    private func deactivateSessionIfOwned(resetMute: Bool) {
        stateLock.lock()
        let ownedByCallKit = _callKitOwnsAudioSession
        stateLock.unlock()
        guard !ownedByCallKit else {
            if resetMute {
                DispatchQueue.main.async { self.isMuted = false }
            }
            return
        }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.overrideOutputAudioPort(.none)
            try session.setActive(false, options: .notifyOthersOnDeactivation)
            DispatchQueue.main.async {
                self.isSpeakerOn = false
                if resetMute { self.isMuted = false }
            }
            AppLogManager.shared.info("AudioSession", "AVAudioSession deactivated")
        } catch {
            AppLogManager.shared.warn("AudioSession", "Error deactivating audio session: \(error.localizedDescription)")
        }
    }

    /// Coordinates voicemail playback so it never clobbers an active VoIP call's AVAudioSession.
    public func beginVoicemailPlayback() -> Bool {
        stateLock.lock()
        if _callKitOwnsAudioSession {
            stateLock.unlock()
            return false
        }
        _voicemailPlaybackActive = true
        stateLock.unlock()

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [])
            try session.setActive(true)
            return true
        } catch {
            stateLock.lock()
            _voicemailPlaybackActive = false
            stateLock.unlock()
            return false
        }
    }

    public func endVoicemailPlayback() {
        stateLock.lock()
        let wasPlaying = _voicemailPlaybackActive
        _voicemailPlaybackActive = false
        let inCall = _callKitOwnsAudioSession
        stateLock.unlock()
        guard wasPlaying && !inCall else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    public func setSpeaker(enabled: Bool) {
        let session = AVAudioSession.sharedInstance()
        do {
            if enabled {
                try session.overrideOutputAudioPort(.speaker)
            } else {
                try session.overrideOutputAudioPort(.none)
            }
            DispatchQueue.main.async { self.isSpeakerOn = enabled }
            AppLogManager.shared.info("AudioSession", "Speaker toggled: \(enabled)")
        } catch {
            AppLogManager.shared.error("AudioSession", "Failed to toggle speaker: \(error.localizedDescription)")
        }
    }

    public func setMuted(enabled: Bool) {
        DispatchQueue.main.async { self.isMuted = enabled }
        AppLogManager.shared.info("AudioSession", "Mute toggled: \(enabled)")
    }
}
