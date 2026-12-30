import Foundation
import AVFoundation
import WebRTC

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

    internal var isWebRtcManualAudioEnabled: Bool {
        RTCAudioSession.sharedInstance().useManualAudio
    }

    private override init() {
        super.init()
        // Hand audio session activation/deactivation exclusively to CallKit so
        // native WebRTC never races AVAudioSession and never drops audio.
        let rtcSession = RTCAudioSession.sharedInstance()
        rtcSession.useManualAudio = true
        rtcSession.isAudioEnabled = false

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

    public var isCameraAuthorized: Bool {
        AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    }

    public func requestCameraPermission(completion: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            DispatchQueue.main.async { completion(true) }
        case .denied, .restricted:
            AppLogManager.shared.warn("Camera", "Camera permission denied or restricted")
            DispatchQueue.main.async { completion(false) }
        case .notDetermined:
            AppLogManager.shared.info("Camera", "Requesting native camera permission")
            AVCaptureDevice.requestAccess(for: .video) { granted in
                AppLogManager.shared.info("Camera", "Camera permission granted: \(granted)")
                DispatchQueue.main.async { completion(granted) }
            }
        @unknown default:
            DispatchQueue.main.async { completion(false) }
        }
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
        let rtcSession = RTCAudioSession.sharedInstance()
        rtcSession.useManualAudio = true

        // Use HFP (.allowBluetooth) only in .voiceChat so Bluetooth headsets use bidirectional
        // audio instead of A2DP output + iPhone mic. Do NOT call setActive(true) here: CallKit
        // owns activation and delivers didActivate(audioSession:).
        let config = RTCAudioSessionConfiguration.webRTC()
        config.category = AVAudioSession.Category.playAndRecord.rawValue
        config.mode = AVAudioSession.Mode.voiceChat.rawValue
        config.categoryOptions = [.allowBluetooth]
        RTCAudioSessionConfiguration.setWebRTC(config)

        rtcSession.lockForConfiguration()
        defer { rtcSession.unlockForConfiguration() }
        do {
            try rtcSession.setConfiguration(config)
            AppLogManager.shared.info("AudioSession", "RTCAudioSession configured for voice call (manualAudio=true)")
        } catch {
            AppLogManager.shared.warn("AudioSession", "RTCAudioSession config fallback: \(error.localizedDescription)")
            do {
                try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth])
                AppLogManager.shared.info("AudioSession", "AVAudioSession category configured for voice call")
            } catch {
                AppLogManager.shared.error("AudioSession", "Failed to configure audio session category: \(error.localizedDescription)")
            }
        }
    }

    public func callKitDidActivate(_ audioSession: AVAudioSession? = nil) {
        stateLock.lock()
        _callKitOwnsAudioSession = true
        _voicemailPlaybackActive = false
        stateLock.unlock()

        let activeSession = audioSession ?? AVAudioSession.sharedInstance()
        let rtcSession = RTCAudioSession.sharedInstance()
        rtcSession.useManualAudio = true
        rtcSession.audioSessionDidActivate(activeSession)
        rtcSession.isAudioEnabled = true

        let outputs = activeSession.currentRoute.outputs
        let routeNames = outputs.map { $0.portType.rawValue }.joined(separator: ",")
        let speakerActive = outputs.contains { $0.portType == .builtInSpeaker }
        AppLogManager.shared.info("AudioSession", "RTCAudioSession activated & enabled via CallKit (route=\(routeNames))")
        DispatchQueue.main.async { self.isSpeakerOn = speakerActive }
    }

    /// CallKit deactivates audio both when a call ends and when a call is placed on hold;
    /// preserve `isMuted` across hold and only clear mute in `resetForCallEnded()`.
    public func callKitDidDeactivate(_ audioSession: AVAudioSession? = nil) {
        stateLock.lock()
        _callKitOwnsAudioSession = false
        stateLock.unlock()

        let rtcSession = RTCAudioSession.sharedInstance()
        rtcSession.isAudioEnabled = false
        if let audioSession {
            rtcSession.audioSessionDidDeactivate(audioSession)
            DispatchQueue.main.async { self.isSpeakerOn = false }
            AppLogManager.shared.info("AudioSession", "RTCAudioSession deactivated via CallKit")
        } else {
            deactivateSessionIfOwned(resetMute: false)
        }
    }

    public func activateAudioForSimulatorFallbackIfNeeded() {
        #if targetEnvironment(simulator)
        stateLock.lock()
        let alreadyActive = _callKitOwnsAudioSession
        stateLock.unlock()
        guard !alreadyActive else { return }
        let rtcSession = RTCAudioSession.sharedInstance()
        rtcSession.audioSessionDidActivate(AVAudioSession.sharedInstance())
        rtcSession.isAudioEnabled = true
        #endif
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

        let rtcSession = RTCAudioSession.sharedInstance()
        rtcSession.isAudioEnabled = false
        rtcSession.lockForConfiguration()
        defer { rtcSession.unlockForConfiguration() }
        do {
            try rtcSession.overrideOutputAudioPort(.none)
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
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

    /// Coordinates chat voice note recording so it never clobbers an active VoIP call.
    public func beginVoiceNoteRecording() -> Bool {
        stateLock.lock()
        if _callKitOwnsAudioSession {
            stateLock.unlock()
            AppLogManager.shared.warn("AudioSession", "Blocked voice note recording while CallKit owns audio")
            return false
        }
        _voicemailPlaybackActive = true
        stateLock.unlock()

        RTCAudioSession.sharedInstance().isAudioEnabled = false
        let session = AVAudioSession.sharedInstance()
        do {
            do {
                try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP])
            } catch {
                try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            }
            try session.setActive(true)
            return true
        } catch {
            AppLogManager.shared.error("AudioSession", "Failed to activate voice note recording session: \(error.localizedDescription)")
            stateLock.lock()
            _voicemailPlaybackActive = false
            stateLock.unlock()
            return false
        }
    }

    public func endVoiceNoteRecording() {
        endVoicemailPlayback()
    }

    /// Auto-promotes built-in earpiece calls to speakerphone when video activates,
    /// without overriding connected Bluetooth or wired headsets.
    public func promoteSpeakerForVideoIfEarpiece() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        let hasExternalRoute = outputs.contains { out in
            out.portType != .builtInReceiver && out.portType != .builtInSpeaker
        }
        if !hasExternalRoute && !isSpeakerOn {
            setSpeaker(enabled: true)
        }
    }

    public func setSpeaker(enabled: Bool) {
        let rtcSession = RTCAudioSession.sharedInstance()
        rtcSession.lockForConfiguration()
        defer { rtcSession.unlockForConfiguration() }
        do {
            if enabled {
                try rtcSession.overrideOutputAudioPort(.speaker)
            } else {
                try rtcSession.overrideOutputAudioPort(.none)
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

/// Shared `AVAudioPlayerDelegate` used by voicemail and external-chat audio playback views.
/// Automatically fires `onFinish` when playback completes or an `AVAudioSession` interruption occurs.
public final class AudioPlaybackDelegate: NSObject, AVAudioPlayerDelegate {
    private let onFinish: () -> Void
    private var interruptionObserver: NSObjectProtocol?

    public init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
        super.init()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            self?.onFinish()
        }
    }

    deinit {
        if let obs = interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        onFinish()
    }
}
