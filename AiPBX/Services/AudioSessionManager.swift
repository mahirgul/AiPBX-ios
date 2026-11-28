import Foundation
import AVFoundation

public final class AudioSessionManager: NSObject, ObservableObject {
    public static let shared = AudioSessionManager()

    @Published public private(set) var isSpeakerOn: Bool = false
    @Published public private(set) var isMuted: Bool = false

    private override init() {
        super.init()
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
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth, .allowBluetoothA2DP])
            AppLogManager.shared.info("AudioSession", "AVAudioSession category configured for voice call")
        } catch {
            AppLogManager.shared.error("AudioSession", "Failed to configure audio session category: \(error.localizedDescription)")
        }
    }

    private var callKitOwnsAudioSession = false

    public func callKitDidActivate() {
        callKitOwnsAudioSession = true
    }

    public func callKitDidDeactivate() {
        callKitOwnsAudioSession = false
        endAudioSession()
    }

    public func endAudioSession() {
        guard !callKitOwnsAudioSession else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.overrideOutputAudioPort(.none)
            try session.setActive(false, options: .notifyOthersOnDeactivation)
            isSpeakerOn = false
            isMuted = false
            AppLogManager.shared.info("AudioSession", "AVAudioSession deactivated")
        } catch {
            AppLogManager.shared.warn("AudioSession", "Error deactivating audio session: \(error.localizedDescription)")
        }
    }

    public func setSpeaker(enabled: Bool) {
        let session = AVAudioSession.sharedInstance()
        do {
            if enabled {
                try session.overrideOutputAudioPort(.speaker)
            } else {
                try session.overrideOutputAudioPort(.none)
            }
            self.isSpeakerOn = enabled
            AppLogManager.shared.info("AudioSession", "Speaker toggled: \(enabled)")
        } catch {
            AppLogManager.shared.error("AudioSession", "Failed to toggle speaker: \(error.localizedDescription)")
        }
    }

    public func setMuted(enabled: Bool) {
        self.isMuted = enabled
        AppLogManager.shared.info("AudioSession", "Mute toggled: \(enabled)")
    }
}
