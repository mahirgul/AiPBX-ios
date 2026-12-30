import Foundation
import UIKit
import AVFoundation
import CoreMedia
import WebRTC

/// Native WebRTC media engine hosted in the Main App process so audio shares CallKit's
/// AVAudioSession directly (via RTCAudioSession.useManualAudio = true) instead of being
/// silenced by iOS's out-of-process WKWebView GPUProcess audio isolation.
///
/// Architectural layer (L2): owns RTCPeerConnectionFactory, RTCPeerConnection instances,
/// local audio/video capture, and native Metal video views (RTCMTLVideoView). Has zero
/// knowledge of SIP, JsSIP, CallKit, or SwiftUI AppState.
public final class NativeWebRtcBridge: NSObject {
    public static let shared = NativeWebRtcBridge()

    /// Resolve a JS async bridge call: `(reqId, resultValue, errorMessage, errorName)`
    public var onResolveRequest: ((Int, Any?, String?, String?) -> Void)?
    /// Push a WebRTC peer/track event to JS (`window.__aipbxRtcEvent(payload)`)
    public var onPeerEvent: (([String: Any]) -> Void)?

    private let rtcQueue = DispatchQueue(label: "com.mhrgl.aipbx.nativewebrtc")
    private let factory: RTCPeerConnectionFactory

    private final class LocalVideoEntry {
        let track: RTCVideoTrack
        let source: RTCVideoSource
        let capturer: RTCCameraVideoCapturer
        let facing: String
        let width: Int
        let height: Int
        let fps: Int

        init(track: RTCVideoTrack, source: RTCVideoSource, capturer: RTCCameraVideoCapturer,
             facing: String, width: Int, height: Int, fps: Int) {
            self.track = track
            self.source = source
            self.capturer = capturer
            self.facing = facing
            self.width = width
            self.height = height
            self.fps = fps
        }
    }

    private final class FirstFrameVideoObserver: NSObject, RTCVideoRenderer {
        private var fired = false
        private let lock = NSLock()
        private let onFirstFrame: () -> Void

        init(onFirstFrame: @escaping () -> Void) {
            self.onFirstFrame = onFirstFrame
            super.init()
        }

        func setSize(_ size: CGSize) {}

        func renderFrame(_ frame: RTCVideoFrame?) {
            guard frame != nil else { return }
            lock.lock()
            let shouldFire = !fired
            fired = true
            lock.unlock()
            if shouldFire {
                onFirstFrame()
            }
        }
    }

    private final class TurnsCertificateVerifier: NSObject, RTCSSLCertificateVerifier {
        private let lock = NSLock()
        private var allowedHosts: [String]

        init(allowedHosts: [String]) {
            self.allowedHosts = allowedHosts
            super.init()
        }

        func updateAllowedHosts(_ hosts: [String]) {
            lock.lock()
            allowedHosts = hosts
            lock.unlock()
        }

        private func snapshotAllowedHosts() -> [String] {
            lock.lock()
            defer { lock.unlock() }
            return allowedHosts
        }

        func verify(_ derCertificate: Data) -> Bool {
            evaluate(chain: [derCertificate], source: "leaf")
        }

        @objc(verifyChain:)
        func verifyChain(_ derCertificateChain: [Data]) -> Bool {
            evaluate(chain: derCertificateChain, source: "chain")
        }

        private func evaluate(chain: [Data], source: String) -> Bool {
            let hosts = snapshotAllowedHosts()
            let cached = TlsIntermediateCache.shared.intermediates(forHosts: hosts)
            let result = SystemTlsVerifier.verify(
                derCertificateChain: chain,
                allowedHosts: hosts,
                extraIntermediates: cached,
                allowNetworkFetch: true
            )
            if result.trusted {
                AppLogManager.shared.info(
                    "NativeWebRTC",
                    "Verified TURNS TLS cert via iOS trust store (host=\(result.matchedHost ?? "?"), source=\(source), certs=\(chain.count), cachedIntermediates=\(cached.count))"
                )
            } else {
                AppLogManager.shared.warn(
                    "NativeWebRTC",
                    "Rejected TURNS TLS cert (hosts=\(hosts.joined(separator: ",")), source=\(source), certs=\(chain.count), reason=\(result.errorSummary ?? "untrusted"))"
                )
            }
            return result.trusted
        }
    }

    private final class PeerConnectionEntry {
        let id: String
        let pc: RTCPeerConnection
        let delegateProxy: PeerConnectionDelegateProxy
        let certificateVerifier: TurnsCertificateVerifier
        var senders: [String: RTCRtpSender] = [:]
        var remoteVideoTracks: [String: RTCVideoTrack] = [:]
        var firstFrameObservers: [String: FirstFrameVideoObserver] = [:]

        init(
            id: String,
            pc: RTCPeerConnection,
            delegateProxy: PeerConnectionDelegateProxy,
            certificateVerifier: TurnsCertificateVerifier
        ) {
            self.id = id
            self.pc = pc
            self.delegateProxy = delegateProxy
            self.certificateVerifier = certificateVerifier
        }
    }

    private final class PeerConnectionDelegateProxy: NSObject, RTCPeerConnectionDelegate {
        let pcId: String
        weak var owner: NativeWebRtcBridge?

        init(pcId: String, owner: NativeWebRtcBridge) {
            self.pcId = pcId
            self.owner = owner
            super.init()
        }

        func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {
            owner?.handleSignalingState(pcId: pcId, state: stateChanged)
        }

        func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
        func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
        func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}

        func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
            owner?.handleIceConnectionState(pcId: pcId, state: newState)
        }

        func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
            owner?.handleIceGatheringState(pcId: pcId, pc: peerConnection, state: newState)
        }

        func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
            owner?.handleIceCandidate(pcId: pcId, pc: peerConnection, candidate: candidate)
        }

        func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
        func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}

        func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
            owner?.handlePeerConnectionState(pcId: pcId, state: newState)
        }

        func peerConnection(_ peerConnection: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams mediaStreams: [RTCMediaStream]) {
            owner?.handleAddReceiver(pcId: pcId, receiver: rtpReceiver, streams: mediaStreams)
        }

        func peerConnection(_ peerConnection: RTCPeerConnection, didRemove rtpReceiver: RTCRtpReceiver) {
            owner?.handleRemoveReceiver(pcId: pcId, receiver: rtpReceiver)
        }
    }

    // Mutated exclusively on rtcQueue
    private var localAudioTracks: [String: RTCAudioTrack] = [:]
    private var localVideoTracks: [String: LocalVideoEntry] = [:]
    private var peerConnections: [String: PeerConnectionEntry] = [:]

    // Video rendering state (mutated exclusively on Main thread)
    private weak var videoHostContainer: UIView?
    private var remoteVideoView: RTCMTLVideoView?
    private var localVideoView: RTCMTLVideoView?
    private var currentRemoteVideoTrack: RTCVideoTrack?
    private var currentLocalVideoTrack: RTCVideoTrack?
    private var localVideoFacing: String = "user"
    private var localVideoEnabled: Bool = true

    private override init() {
        // Ensure AudioSessionManager has enabled RTCAudioSession.useManualAudio = true
        // BEFORE RTCPeerConnectionFactory initializes the iOS audio device module.
        _ = AudioSessionManager.shared
        RTCInitializeSSL()
        let encoderFactory = RTCDefaultVideoEncoderFactory()
        let decoderFactory = RTCDefaultVideoDecoderFactory()
        self.factory = RTCPeerConnectionFactory(encoderFactory: encoderFactory, decoderFactory: decoderFactory)
        super.init()
        AppLogManager.shared.info("NativeWebRTC", "Initialized native RTCPeerConnectionFactory (manualAudio=\(RTCAudioSession.sharedInstance().useManualAudio))")
    }

    // MARK: - Pure Mapping Helpers (Unit Tested)

    public struct IceServerSpec: Equatable {
        public let urls: [String]
        public let username: String?
        public let credential: String?
    }

    internal static func extractIceServerSpecs(from raw: Any?) -> [IceServerSpec] {
        guard let list = raw as? [[String: Any]] else { return [] }
        var specs: [IceServerSpec] = []
        for entry in list {
            var urls: [String] = []
            if let single = entry["urls"] as? String {
                let trimmed = single.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { urls.append(trimmed) }
            } else if let arr = entry["urls"] as? [String] {
                urls = arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            } else if let legacy = entry["url"] as? String {
                let trimmed = legacy.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { urls.append(trimmed) }
            }
            guard !urls.isEmpty else { continue }
            let user = (entry["username"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cred = entry["credential"] as? String
            specs.append(IceServerSpec(
                urls: urls,
                username: (user?.isEmpty == false) ? user : nil,
                credential: (cred?.isEmpty == false) ? cred : nil
            ))
        }
        return specs
    }

    internal static func parseSdpType(_ raw: String) -> RTCSdpType {
        switch raw.lowercased() {
        case "offer": return .offer
        case "pranswer": return .prAnswer
        case "rollback": return .rollback
        default: return .answer
        }
    }

    internal static func sdpTypeString(_ type: RTCSdpType) -> String {
        switch type {
        case .offer: return "offer"
        case .prAnswer: return "pranswer"
        case .answer: return "answer"
        case .rollback: return "rollback"
        default: return "answer"
        }
    }

    internal static func signalingStateString(_ state: RTCSignalingState) -> String {
        switch state {
        case .stable: return "stable"
        case .haveLocalOffer: return "have-local-offer"
        case .haveLocalPrAnswer: return "have-local-pranswer"
        case .haveRemoteOffer: return "have-remote-offer"
        case .haveRemotePrAnswer: return "have-remote-pranswer"
        case .closed: return "closed"
        default: return "stable"
        }
    }

    internal static func iceGatheringStateString(_ state: RTCIceGatheringState) -> String {
        switch state {
        case .new: return "new"
        case .gathering: return "gathering"
        case .complete: return "complete"
        default: return "new"
        }
    }

    internal static func iceConnectionStateString(_ state: RTCIceConnectionState) -> String {
        switch state {
        case .new: return "new"
        case .checking: return "checking"
        case .connected: return "connected"
        case .completed: return "completed"
        case .failed: return "failed"
        case .disconnected: return "disconnected"
        case .closed: return "closed"
        default: return "new"
        }
    }

    internal static func peerConnectionStateString(_ state: RTCPeerConnectionState) -> String {
        switch state {
        case .new: return "new"
        case .connecting: return "connecting"
        case .connected: return "connected"
        case .disconnected: return "disconnected"
        case .failed: return "failed"
        case .closed: return "closed"
        default: return "new"
        }
    }

    internal static func buildMediaConstraints(from options: [String: Any]?) -> RTCMediaConstraints {
        var mandatory: [String: String] = [:]
        if let opts = options {
            if let iceRestart = opts["iceRestart"] as? Bool, iceRestart {
                mandatory["IceRestart"] = "true"
            }
            if let audio = opts["offerToReceiveAudio"] as? Bool {
                mandatory["OfferToReceiveAudio"] = audio ? "true" : "false"
            }
            if let video = opts["offerToReceiveVideo"] as? Bool {
                mandatory["OfferToReceiveVideo"] = video ? "true" : "false"
            }
        }
        return RTCMediaConstraints(mandatoryConstraints: mandatory.isEmpty ? nil : mandatory, optionalConstraints: nil)
    }

    private static func serializeDescription(_ desc: RTCSessionDescription?) -> [String: Any]? {
        guard let desc = desc else { return nil }
        return [
            "type": sdpTypeString(desc.type),
            "sdp": desc.sdp,
        ]
    }

    private static func makeRtcConfiguration(iceServersRaw: Any?) -> RTCConfiguration {
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.continualGatheringPolicy = .gatherOnce
        config.bundlePolicy = .balanced
        config.rtcpMuxPolicy = .require
        config.iceServers = extractIceServerSpecs(from: iceServersRaw).map { spec in
            if let u = spec.username, let c = spec.credential {
                return RTCIceServer(urlStrings: spec.urls, username: u, credential: c)
            }
            return RTCIceServer(urlStrings: spec.urls)
        }
        return config
    }

    // MARK: - Native Video Container (Main Thread)

    public func attachVideoContainer(_ container: UIView) {
        let apply = { [weak self, weak container] in
            guard let self = self, let container = container else { return }
            self.videoHostContainer = container

            let remoteView: RTCMTLVideoView
            if let existing = self.remoteVideoView {
                remoteView = existing
            } else {
                let v = RTCMTLVideoView(frame: .zero)
                v.videoContentMode = .scaleAspectFit
                v.backgroundColor = .black
                v.translatesAutoresizingMaskIntoConstraints = false
                v.isUserInteractionEnabled = false
                self.remoteVideoView = v
                remoteView = v
            }

            let localView: RTCMTLVideoView
            if let existing = self.localVideoView {
                localView = existing
            } else {
                let v = RTCMTLVideoView(frame: .zero)
                v.videoContentMode = .scaleAspectFill
                v.backgroundColor = UIColor(white: 0.08, alpha: 1.0)
                v.layer.cornerRadius = 10
                v.layer.masksToBounds = true
                v.layer.borderWidth = 2
                v.layer.borderColor = UIColor.white.withAlphaComponent(0.7).cgColor
                v.translatesAutoresizingMaskIntoConstraints = false
                v.isUserInteractionEnabled = false
                self.localVideoView = v
                localView = v
            }

            if remoteView.superview !== container {
                remoteView.removeFromSuperview()
                container.addSubview(remoteView)
                NSLayoutConstraint.activate([
                    remoteView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                    remoteView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                    remoteView.topAnchor.constraint(equalTo: container.topAnchor),
                    remoteView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                ])
            }

            if localView.superview !== container {
                localView.removeFromSuperview()
                container.addSubview(localView)
                NSLayoutConstraint.activate([
                    localView.trailingAnchor.constraint(equalTo: container.safeAreaLayoutGuide.trailingAnchor, constant: -12),
                    localView.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor, constant: 12),
                    localView.widthAnchor.constraint(equalToConstant: 112),
                    localView.heightAnchor.constraint(equalToConstant: 150),
                ])
            }

            if let track = self.currentRemoteVideoTrack {
                track.remove(remoteView)
                track.add(remoteView)
            }
            if let track = self.currentLocalVideoTrack {
                track.remove(localView)
                track.add(localView)
            }
            self.refreshLocalVideoAppearance()
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    public func detachVideoContainer(_ container: UIView) {
        let apply = { [weak self, weak container] in
            guard let self = self, let container = container, self.videoHostContainer === container else { return }
            self.videoHostContainer = nil
            if let rv = self.remoteVideoView {
                self.currentRemoteVideoTrack?.remove(rv)
                rv.removeFromSuperview()
            }
            if let lv = self.localVideoView {
                self.currentLocalVideoTrack?.remove(lv)
                lv.removeFromSuperview()
            }
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    private func setCurrentLocalVideoTrack(_ track: RTCVideoTrack?, facing: String, enabled: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if let prev = self.currentLocalVideoTrack, let lv = self.localVideoView {
                prev.remove(lv)
            }
            self.currentLocalVideoTrack = track
            self.localVideoFacing = facing
            self.localVideoEnabled = enabled
            if let track = track, let lv = self.localVideoView {
                track.add(lv)
            }
            self.refreshLocalVideoAppearance()
        }
    }

    private func setCurrentRemoteVideoTrack(_ track: RTCVideoTrack?) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if let prev = self.currentRemoteVideoTrack, let rv = self.remoteVideoView {
                prev.remove(rv)
            }
            self.currentRemoteVideoTrack = track
            if let track = track, let rv = self.remoteVideoView {
                track.add(rv)
            }
        }
    }

    private func refreshLocalVideoAppearance() {
        guard let lv = self.localVideoView else { return }
        lv.isHidden = (self.currentLocalVideoTrack == nil)
        lv.alpha = self.localVideoEnabled ? 1.0 : 0.25
        lv.transform = (self.localVideoFacing == "user") ? CGAffineTransform(scaleX: -1, y: 1) : .identity
    }

    // MARK: - Reset / Lifecycle

    public func resetAll() {
        rtcQueue.async { [weak self] in
            guard let self = self else { return }
            for (_, entry) in self.peerConnections {
                for (trackId, observer) in entry.firstFrameObservers {
                    entry.remoteVideoTracks[trackId]?.remove(observer)
                }
                entry.firstFrameObservers.removeAll()
                entry.remoteVideoTracks.removeAll()
                entry.pc.close()
            }
            self.peerConnections.removeAll()

            for (_, track) in self.localAudioTracks {
                track.isEnabled = false
            }
            self.localAudioTracks.removeAll()

            for (_, vEntry) in self.localVideoTracks {
                vEntry.track.isEnabled = false
                vEntry.capturer.stopCapture()
            }
            self.localVideoTracks.removeAll()

            self.setCurrentLocalVideoTrack(nil, facing: "user", enabled: true)
            self.setCurrentRemoteVideoTrack(nil)
            AppLogManager.shared.info("NativeWebRTC", "Reset all native PeerConnections and media tracks")
        }
    }

    // MARK: - JS Bridge Message Dispatch

    public func handleBridgeMessage(action: String, body: [String: Any]) {
        let reqId = (body["reqId"] as? NSNumber)?.intValue ?? 0

        switch action {
        case "rtc_getUserMedia":
            let wantAudio = body["audio"] as? Bool ?? false
            let videoSpec = body["video"]
            handleGetUserMedia(reqId: reqId, wantAudio: wantAudio, videoSpec: videoSpec)

        case "rtc_pcCreate":
            guard let pcId = body["pcId"] as? String else { return }
            let iceServers = body["iceServers"]
            rtcQueue.async { [weak self] in
                self?.createPeerConnection(pcId: pcId, iceServersRaw: iceServers)
            }

        case "rtc_pcSetConfiguration":
            guard let pcId = body["pcId"] as? String else { return }
            let iceServers = body["iceServers"]
            rtcQueue.async { [weak self] in
                guard let entry = self?.peerConnections[pcId] else { return }
                let specs = Self.extractIceServerSpecs(from: iceServers)
                let turnsHosts = Self.extractTurnsHosts(from: specs)
                if !turnsHosts.isEmpty {
                    entry.certificateVerifier.updateAllowedHosts(turnsHosts)
                }
                let config = Self.makeRtcConfiguration(iceServersRaw: iceServers)
                _ = entry.pc.setConfiguration(config)
            }

        case "rtc_pcAddTrack":
            guard let pcId = body["pcId"] as? String,
                  let senderId = body["senderId"] as? String,
                  let trackId = body["trackId"] as? String else { return }
            let streamIds = body["streamIds"] as? [String] ?? []
            rtcQueue.async { [weak self] in
                self?.addTrack(pcId: pcId, senderId: senderId, trackId: trackId, streamIds: streamIds)
            }

        case "rtc_pcReplaceTrack":
            guard let pcId = body["pcId"] as? String,
                  let senderId = body["senderId"] as? String else {
                resolve(reqId, result: nil, error: "Invalid replaceTrack arguments", name: "TypeError")
                return
            }
            let newTrackId = body["newTrackId"] as? String
            rtcQueue.async { [weak self] in
                self?.replaceTrack(reqId: reqId, pcId: pcId, senderId: senderId, newTrackId: newTrackId)
            }

        case "rtc_pcCreateOffer":
            guard let pcId = body["pcId"] as? String else {
                resolve(reqId, result: nil, error: "Missing pcId", name: "InvalidStateError")
                return
            }
            let options = body["options"] as? [String: Any]
            rtcQueue.async { [weak self] in
                self?.createOffer(reqId: reqId, pcId: pcId, options: options)
            }

        case "rtc_pcCreateAnswer":
            guard let pcId = body["pcId"] as? String else {
                resolve(reqId, result: nil, error: "Missing pcId", name: "InvalidStateError")
                return
            }
            let options = body["options"] as? [String: Any]
            rtcQueue.async { [weak self] in
                self?.createAnswer(reqId: reqId, pcId: pcId, options: options)
            }

        case "rtc_pcSetLocalDescription":
            guard let pcId = body["pcId"] as? String,
                  let type = body["type"] as? String,
                  let sdp = body["sdp"] as? String else {
                resolve(reqId, result: nil, error: "Invalid setLocalDescription arguments", name: "TypeError")
                return
            }
            rtcQueue.async { [weak self] in
                self?.setLocalDescription(reqId: reqId, pcId: pcId, type: type, sdp: sdp)
            }

        case "rtc_pcSetRemoteDescription":
            guard let pcId = body["pcId"] as? String,
                  let type = body["type"] as? String,
                  let sdp = body["sdp"] as? String else {
                resolve(reqId, result: nil, error: "Invalid setRemoteDescription arguments", name: "TypeError")
                return
            }
            rtcQueue.async { [weak self] in
                self?.setRemoteDescription(reqId: reqId, pcId: pcId, type: type, sdp: sdp)
            }

        case "rtc_pcAddIceCandidate":
            guard let pcId = body["pcId"] as? String else {
                resolve(reqId, result: nil, error: "Missing pcId", name: "InvalidStateError")
                return
            }
            let candidate = body["candidate"] as? String ?? ""
            let sdpMid = body["sdpMid"] as? String
            let sdpMLineIndex = (body["sdpMLineIndex"] as? NSNumber)?.int32Value ?? 0
            rtcQueue.async { [weak self] in
                self?.addIceCandidate(reqId: reqId, pcId: pcId, candidate: candidate, sdpMid: sdpMid, sdpMLineIndex: sdpMLineIndex)
            }

        case "rtc_pcClose":
            guard let pcId = body["pcId"] as? String else { return }
            rtcQueue.async { [weak self] in
                self?.closePeerConnection(pcId: pcId)
            }

        case "rtc_trackSetEnabled":
            guard let trackId = body["trackId"] as? String else { return }
            let enabled = body["enabled"] as? Bool ?? true
            rtcQueue.async { [weak self] in
                self?.setTrackEnabled(trackId: trackId, enabled: enabled)
            }

        case "rtc_trackStop":
            guard let trackId = body["trackId"] as? String else { return }
            rtcQueue.async { [weak self] in
                self?.stopTrack(trackId: trackId)
            }

        case "rtc_dtmfInsert":
            guard let pcId = body["pcId"] as? String,
                  let senderId = body["senderId"] as? String,
                  let tones = body["tones"] as? String else { return }
            let durationMs = (body["duration"] as? NSNumber)?.doubleValue ?? 100
            let gapMs = (body["interToneGap"] as? NSNumber)?.doubleValue ?? 70
            rtcQueue.async { [weak self] in
                guard let sender = self?.peerConnections[pcId]?.senders[senderId],
                      let dtmf = sender.dtmfSender else { return }
                let dur = max(0.04, min(6.0, durationMs / 1000.0))
                let gap = max(0.03, min(6.0, gapMs / 1000.0))
                _ = dtmf.insertDtmf(tones, duration: dur, interToneGap: gap)
            }

        default:
            break
        }
    }

    // MARK: - Media Acquisition

    private func handleGetUserMedia(reqId: Int, wantAudio: Bool, videoSpec: Any?) {
        let wantVideo: Bool
        var facing = "user"
        var targetWidth = 1280
        var targetHeight = 720
        var targetFps = 24

        if let b = videoSpec as? Bool {
            wantVideo = b
        } else if let dict = videoSpec as? [String: Any] {
            wantVideo = true
            if let f = dict["facingMode"] as? String {
                facing = f
            } else if let fDict = dict["facingMode"] as? [String: Any] {
                facing = (fDict["exact"] as? String) ?? (fDict["ideal"] as? String) ?? "user"
            }
            if let w = Self.extractIntConstraint(dict["width"]) { targetWidth = w }
            if let h = Self.extractIntConstraint(dict["height"]) { targetHeight = h }
            if let fps = Self.extractIntConstraint(dict["frameRate"]) { targetFps = fps }
        } else {
            wantVideo = false
        }

        if !wantAudio && !wantVideo {
            resolve(reqId, result: nil, error: "No media tracks requested", name: "TypeError")
            return
        }

        let proceedWithMedia = { [weak self] in
            self?.rtcQueue.async {
                self?.createLocalMediaStream(
                    reqId: reqId,
                    wantAudio: wantAudio,
                    wantVideo: wantVideo,
                    facing: facing,
                    targetWidth: targetWidth,
                    targetHeight: targetHeight,
                    targetFps: targetFps
                )
            }
        }

        guard wantVideo else {
            proceedWithMedia()
            return
        }

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            proceedWithMedia()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                if granted {
                    proceedWithMedia()
                } else {
                    self?.resolve(reqId, result: nil, error: "Camera permission denied", name: "NotAllowedError")
                }
            }
        case .denied, .restricted:
            resolve(reqId, result: nil, error: "Camera permission denied", name: "NotAllowedError")
        @unknown default:
            resolve(reqId, result: nil, error: "Camera unavailable", name: "NotFoundError")
        }
    }

    private static func extractIntConstraint(_ raw: Any?) -> Int? {
        if let n = raw as? Int { return n }
        if let d = raw as? Double { return Int(d) }
        if let dict = raw as? [String: Any] {
            if let v = dict["ideal"] as? Int { return v }
            if let v = dict["ideal"] as? Double { return Int(v) }
            if let v = dict["max"] as? Int { return v }
            if let v = dict["max"] as? Double { return Int(v) }
            if let v = dict["exact"] as? Int { return v }
            if let v = dict["exact"] as? Double { return Int(v) }
        }
        return nil
    }

    private func createLocalMediaStream(reqId: Int, wantAudio: Bool, wantVideo: Bool,
                                        facing: String, targetWidth: Int, targetHeight: Int, targetFps: Int) {
        var tracksPayload: [[String: Any]] = []
        var createdAudioId: String?

        if wantAudio {
            let audioConstraints = RTCMediaConstraints(
                mandatoryConstraints: [
                    "googEchoCancellation": "true",
                    "googAutoGainControl": "true",
                    "googNoiseSuppression": "true",
                    "googHighpassFilter": "true",
                ],
                optionalConstraints: nil
            )
            let audioSource = factory.audioSource(with: audioConstraints)
            let trackId = "aud_\(UUID().uuidString)"
            let audioTrack = factory.audioTrack(with: audioSource, trackId: trackId)
            audioTrack.isEnabled = true
            localAudioTracks[trackId] = audioTrack
            createdAudioId = trackId
            tracksPayload.append([
                "id": trackId,
                "kind": "audio",
                "enabled": true,
                "readyState": "live",
                "muted": false,
                "settings": [:],
            ])
        }

        if wantVideo {
            let desiredPosition: AVCaptureDevice.Position = (facing == "environment") ? .back : .front
            let devices = RTCCameraVideoCapturer.captureDevices()
            guard let device = devices.first(where: { $0.position == desiredPosition }) ?? devices.first else {
                if let aid = createdAudioId {
                    localAudioTracks.removeValue(forKey: aid)?.isEnabled = false
                }
                resolve(reqId, result: nil, error: "No camera device available", name: "NotFoundError")
                return
            }

            let formats = RTCCameraVideoCapturer.supportedFormats(for: device)
            guard let format = Self.selectBestFormat(formats: formats, targetWidth: targetWidth, targetHeight: targetHeight) else {
                if let aid = createdAudioId {
                    localAudioTracks.removeValue(forKey: aid)?.isEnabled = false
                }
                resolve(reqId, result: nil, error: "No supported camera format found", name: "OverconstrainedError")
                return
            }

            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let fps = Self.selectBestFps(format: format, targetFps: targetFps)
            let actualFacing = (device.position == .back) ? "environment" : "user"

            // Avoid running two AVCaptureSessions simultaneously during camera switch:
            // pause any existing capturer first so iOS ISP acquisition does not contend.
            let hadActiveVideoTrack = !localVideoTracks.isEmpty
            for existing in localVideoTracks.values {
                existing.capturer.stopCapture()
            }

            let videoSource = factory.videoSource()
            let capturer = RTCCameraVideoCapturer(delegate: videoSource)
            let trackId = "vid_\(UUID().uuidString)"
            let videoTrack = factory.videoTrack(with: videoSource, trackId: trackId)
            videoTrack.isEnabled = true

            capturer.startCapture(with: device, format: format, fps: fps)

            let entry = LocalVideoEntry(
                track: videoTrack,
                source: videoSource,
                capturer: capturer,
                facing: actualFacing,
                width: Int(dims.width),
                height: Int(dims.height),
                fps: fps
            )
            localVideoTracks[trackId] = entry
            if !hadActiveVideoTrack {
                setCurrentLocalVideoTrack(videoTrack, facing: actualFacing, enabled: true)
            }

            tracksPayload.append([
                "id": trackId,
                "kind": "video",
                "enabled": true,
                "readyState": "live",
                "muted": false,
                "settings": [
                    "width": Int(dims.width),
                    "height": Int(dims.height),
                    "frameRate": fps,
                    "facingMode": actualFacing,
                ],
            ])
            AppLogManager.shared.info("NativeWebRTC", "Started camera capture (\(actualFacing) \(dims.width)x\(dims.height)@\(fps)fps)")
        }

        let streamId = "ms_\(UUID().uuidString)"
        resolve(reqId, result: [
            "streamId": streamId,
            "tracks": tracksPayload,
        ], error: nil, name: nil)
    }

    private static func selectBestFormat(formats: [AVCaptureDevice.Format], targetWidth: Int, targetHeight: Int) -> AVCaptureDevice.Format? {
        var best: AVCaptureDevice.Format?
        var bestDiff = Int.max
        for fmt in formats {
            let dims = CMVideoFormatDescriptionGetDimensions(fmt.formatDescription)
            let w = Int(dims.width)
            let h = Int(dims.height)
            let diff = abs(w - targetWidth) + abs(h - targetHeight)
            if diff < bestDiff {
                bestDiff = diff
                best = fmt
            }
        }
        return best ?? formats.first
    }

    private static func selectBestFps(format: AVCaptureDevice.Format, targetFps: Int) -> Int {
        guard let range = format.videoSupportedFrameRateRanges.max(by: { $0.maxFrameRate < $1.maxFrameRate }) else {
            return max(15, min(30, targetFps))
        }
        let minFps = Int(ceil(range.minFrameRate))
        let maxFps = Int(floor(range.maxFrameRate))
        return max(minFps, min(maxFps, targetFps))
    }

    // MARK: - PeerConnection Operations (rtcQueue)

    internal static func extractTurnsHosts(from specs: [IceServerSpec]) -> [String] {
        SystemTlsVerifier.extractTurnsHosts(from: specs.flatMap { $0.urls })
    }

    private func createPeerConnection(pcId: String, iceServersRaw: Any?) {
        let specs = Self.extractIceServerSpecs(from: iceServersRaw)
        let turnsHosts = Self.extractTurnsHosts(from: specs)
        let config = Self.makeRtcConfiguration(iceServersRaw: iceServersRaw)
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let proxy = PeerConnectionDelegateProxy(pcId: pcId, owner: self)
        let verifier = TurnsCertificateVerifier(allowedHosts: turnsHosts)
        guard let pc = factory.peerConnection(
            with: config,
            constraints: constraints,
            certificateVerifier: verifier,
            delegate: proxy
        ) else {
            AppLogManager.shared.error("NativeWebRTC", "Failed to create RTCPeerConnection (\(pcId))")
            return
        }
        peerConnections[pcId] = PeerConnectionEntry(
            id: pcId,
            pc: pc,
            delegateProxy: proxy,
            certificateVerifier: verifier
        )
        let urlSummary = specs.flatMap { $0.urls }.joined(separator: ",")
        let hasCreds = specs.contains { $0.username != nil && $0.credential != nil }
        AppLogManager.shared.info("NativeWebRTC", "Created native RTCPeerConnection (\(pcId), iceServers=\(config.iceServers.count), hasCreds=\(hasCreds), turnsHosts=[\(turnsHosts.joined(separator: ","))], urls=[\(urlSummary)])")
    }

    private func addTrack(pcId: String, senderId: String, trackId: String, streamIds: [String]) {
        guard let entry = peerConnections[pcId] else { return }
        let track: RTCMediaStreamTrack? = localAudioTracks[trackId] ?? localVideoTracks[trackId]?.track
        guard let mediaTrack = track else {
            AppLogManager.shared.warn("NativeWebRTC", "addTrack: unknown trackId \(trackId)")
            return
        }
        let ids = streamIds.isEmpty ? ["aipbx_stream"] : streamIds
        if let sender = entry.pc.add(mediaTrack, streamIds: ids) {
            entry.senders[senderId] = sender
        }
    }

    private func replaceTrack(reqId: Int, pcId: String, senderId: String, newTrackId: String?) {
        guard let entry = peerConnections[pcId], let sender = entry.senders[senderId] else {
            resolve(reqId, result: nil, error: "Sender not found", name: "InvalidStateError")
            return
        }
        if let newTrackId = newTrackId, !newTrackId.isEmpty {
            if let audioTrack = localAudioTracks[newTrackId] {
                sender.track = audioTrack
                resolve(reqId, result: true, error: nil, name: nil)
            } else if let videoEntry = localVideoTracks[newTrackId] {
                sender.track = videoEntry.track
                setCurrentLocalVideoTrack(videoEntry.track, facing: videoEntry.facing, enabled: videoEntry.track.isEnabled)
                resolve(reqId, result: true, error: nil, name: nil)
            } else {
                resolve(reqId, result: nil, error: "Replacement track not found", name: "NotFoundError")
            }
        } else {
            sender.track = nil
            resolve(reqId, result: true, error: nil, name: nil)
        }
    }

    private func createOffer(reqId: Int, pcId: String, options: [String: Any]?) {
        guard let entry = peerConnections[pcId] else {
            resolve(reqId, result: nil, error: "PeerConnection closed", name: "InvalidStateError")
            return
        }
        let constraints = Self.buildMediaConstraints(from: options)
        entry.pc.offer(for: constraints) { [weak self] sdp, error in
            if let error = error {
                self?.resolve(reqId, result: nil, error: error.localizedDescription, name: "OperationError")
                return
            }
            guard let sdp = sdp else {
                self?.resolve(reqId, result: nil, error: "Empty SDP offer", name: "OperationError")
                return
            }
            self?.resolve(reqId, result: [
                "type": Self.sdpTypeString(sdp.type),
                "sdp": sdp.sdp,
            ], error: nil, name: nil)
        }
    }

    private func createAnswer(reqId: Int, pcId: String, options: [String: Any]?) {
        guard let entry = peerConnections[pcId] else {
            resolve(reqId, result: nil, error: "PeerConnection closed", name: "InvalidStateError")
            return
        }
        let constraints = Self.buildMediaConstraints(from: options)
        entry.pc.answer(for: constraints) { [weak self] sdp, error in
            if let error = error {
                self?.resolve(reqId, result: nil, error: error.localizedDescription, name: "OperationError")
                return
            }
            guard let sdp = sdp else {
                self?.resolve(reqId, result: nil, error: "Empty SDP answer", name: "OperationError")
                return
            }
            self?.resolve(reqId, result: [
                "type": Self.sdpTypeString(sdp.type),
                "sdp": sdp.sdp,
            ], error: nil, name: nil)
        }
    }

    private func setLocalDescription(reqId: Int, pcId: String, type: String, sdp: String) {
        guard let entry = peerConnections[pcId] else {
            resolve(reqId, result: nil, error: "PeerConnection closed", name: "InvalidStateError")
            return
        }
        let desc = RTCSessionDescription(type: Self.parseSdpType(type), sdp: sdp)
        entry.pc.setLocalDescription(desc) { [weak self] error in
            if let error = error {
                self?.resolve(reqId, result: nil, error: error.localizedDescription, name: "OperationError")
                return
            }
            self?.rtcQueue.async {
                guard let currentEntry = self?.peerConnections[pcId] else {
                    self?.resolve(reqId, result: [:], error: nil, name: nil)
                    return
                }
                var payload: [String: Any] = [
                    "signalingState": Self.signalingStateString(currentEntry.pc.signalingState),
                    "iceGatheringState": Self.iceGatheringStateString(currentEntry.pc.iceGatheringState),
                ]
                if let local = Self.serializeDescription(currentEntry.pc.localDescription) {
                    payload["localDescription"] = local
                }
                self?.resolve(reqId, result: payload, error: nil, name: nil)
            }
        }
    }

    private func setRemoteDescription(reqId: Int, pcId: String, type: String, sdp: String) {
        guard let entry = peerConnections[pcId] else {
            resolve(reqId, result: nil, error: "PeerConnection closed", name: "InvalidStateError")
            return
        }
        let desc = RTCSessionDescription(type: Self.parseSdpType(type), sdp: sdp)
        entry.pc.setRemoteDescription(desc) { [weak self] error in
            if let error = error {
                self?.resolve(reqId, result: nil, error: error.localizedDescription, name: "OperationError")
                return
            }
            self?.rtcQueue.async {
                guard let currentEntry = self?.peerConnections[pcId] else {
                    self?.resolve(reqId, result: [:], error: nil, name: nil)
                    return
                }
                var payload: [String: Any] = [
                    "signalingState": Self.signalingStateString(currentEntry.pc.signalingState),
                ]
                if let remote = Self.serializeDescription(currentEntry.pc.remoteDescription) {
                    payload["remoteDescription"] = remote
                }
                self?.resolve(reqId, result: payload, error: nil, name: nil)
            }
        }
    }

    private func addIceCandidate(reqId: Int, pcId: String, candidate: String, sdpMid: String?, sdpMLineIndex: Int32) {
        guard let entry = peerConnections[pcId] else {
            resolve(reqId, result: nil, error: "PeerConnection closed", name: "InvalidStateError")
            return
        }
        if candidate.isEmpty {
            resolve(reqId, result: true, error: nil, name: nil)
            return
        }
        let ice = RTCIceCandidate(sdp: candidate, sdpMLineIndex: sdpMLineIndex, sdpMid: sdpMid)
        entry.pc.add(ice) { [weak self] error in
            if let error = error {
                self?.resolve(reqId, result: nil, error: error.localizedDescription, name: "OperationError")
            } else {
                self?.resolve(reqId, result: true, error: nil, name: nil)
            }
        }
    }

    private func closePeerConnection(pcId: String) {
        guard let entry = peerConnections.removeValue(forKey: pcId) else { return }
        for (trackId, observer) in entry.firstFrameObservers {
            entry.remoteVideoTracks[trackId]?.remove(observer)
        }
        entry.firstFrameObservers.removeAll()
        let closedRemoteTracks = Array(entry.remoteVideoTracks.values)
        entry.remoteVideoTracks.removeAll()
        entry.pc.close()

        if !closedRemoteTracks.isEmpty {
            DispatchQueue.main.async { [weak self] in
                guard let self = self, let active = self.currentRemoteVideoTrack else { return }
                if closedRemoteTracks.contains(where: { $0 === active }) {
                    self.setCurrentRemoteVideoTrack(nil)
                }
            }
        }
        AppLogManager.shared.info("NativeWebRTC", "Closed native RTCPeerConnection (\(pcId))")
    }

    private func setTrackEnabled(trackId: String, enabled: Bool) {
        if let audio = localAudioTracks[trackId] {
            audio.isEnabled = enabled
        } else if let videoEntry = localVideoTracks[trackId] {
            videoEntry.track.isEnabled = enabled
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if self.currentLocalVideoTrack === videoEntry.track {
                    self.localVideoEnabled = enabled
                    self.refreshLocalVideoAppearance()
                }
            }
        }
    }

    private func stopTrack(trackId: String) {
        if let audio = localAudioTracks.removeValue(forKey: trackId) {
            audio.isEnabled = false
        } else if let videoEntry = localVideoTracks.removeValue(forKey: trackId) {
            videoEntry.track.isEnabled = false
            videoEntry.capturer.stopCapture()
            let fallback = localVideoTracks.values.first
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if self.currentLocalVideoTrack === videoEntry.track {
                    if let fb = fallback {
                        self.setCurrentLocalVideoTrack(fb.track, facing: fb.facing, enabled: fb.track.isEnabled)
                    } else {
                        self.setCurrentLocalVideoTrack(nil, facing: "user", enabled: true)
                    }
                }
            }
        }
    }

    // MARK: - Delegate Callbacks -> JS

    private func handleSignalingState(pcId: String, state: RTCSignalingState) {
        emitEvent([
            "event": "signalingstatechange",
            "pcId": pcId,
            "state": Self.signalingStateString(state),
        ])
    }

    private func handleIceConnectionState(pcId: String, state: RTCIceConnectionState) {
        let stateStr = Self.iceConnectionStateString(state)
        if state == .connected || state == .completed {
            let rtcAudio = RTCAudioSession.sharedInstance()
            let route = AVAudioSession.sharedInstance().currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
            AppLogManager.shared.info("NativeWebRTC", "ICE \(stateStr) (\(pcId)) — rtcAudioEnabled=\(rtcAudio.isAudioEnabled), route=\(route)")
        }
        emitEvent([
            "event": "iceconnectionstatechange",
            "pcId": pcId,
            "state": stateStr,
        ])
    }

    private func handlePeerConnectionState(pcId: String, state: RTCPeerConnectionState) {
        emitEvent([
            "event": "connectionstatechange",
            "pcId": pcId,
            "state": Self.peerConnectionStateString(state),
        ])
    }

    private func handleIceGatheringState(pcId: String, pc: RTCPeerConnection, state: RTCIceGatheringState) {
        let stateStr = Self.iceGatheringStateString(state)
        var payload: [String: Any] = [
            "event": "icegatheringstatechange",
            "pcId": pcId,
            "state": stateStr,
        ]
        if let local = Self.serializeDescription(pc.localDescription) {
            payload["localDescription"] = local
        }
        emitEvent(payload)
    }

    private func handleIceCandidate(pcId: String, pc: RTCPeerConnection, candidate: RTCIceCandidate) {
        var payload: [String: Any] = [
            "event": "icecandidate",
            "pcId": pcId,
            "candidate": [
                "candidate": candidate.sdp,
                "sdpMid": candidate.sdpMid ?? "",
                "sdpMLineIndex": Int(candidate.sdpMLineIndex),
            ],
        ]
        if let local = Self.serializeDescription(pc.localDescription) {
            payload["localDescription"] = local
        }
        emitEvent(payload)
    }

    private func handleAddReceiver(pcId: String, receiver: RTCRtpReceiver, streams: [RTCMediaStream]) {
        guard let track = receiver.track else { return }
        let trackId = track.trackId
        let kind = track.kind
        let streamIds = streams.map { $0.streamId }

        if kind == "video", let videoTrack = track as? RTCVideoTrack {
            rtcQueue.async { [weak self] in
                guard let self = self, let entry = self.peerConnections[pcId] else { return }
                entry.remoteVideoTracks[trackId] = videoTrack
                let observer = FirstFrameVideoObserver { [weak self] in
                    self?.rtcQueue.async {
                        guard let self = self, let e = self.peerConnections[pcId] else { return }
                        if let obs = e.firstFrameObservers.removeValue(forKey: trackId) {
                            e.remoteVideoTracks[trackId]?.remove(obs)
                        }
                        self.emitEvent([
                            "event": "trackUnmuted",
                            "pcId": pcId,
                            "trackId": trackId,
                        ])
                    }
                }
                entry.firstFrameObservers[trackId] = observer
                videoTrack.add(observer)
                self.setCurrentRemoteVideoTrack(videoTrack)

                self.emitEvent([
                    "event": "track",
                    "pcId": pcId,
                    "track": [
                        "id": trackId,
                        "kind": "video",
                        "enabled": videoTrack.isEnabled,
                        "muted": true,
                        "readyState": "live",
                    ],
                    "streamIds": streamIds,
                ])
            }
        } else {
            emitEvent([
                "event": "track",
                "pcId": pcId,
                "track": [
                    "id": trackId,
                    "kind": kind,
                    "enabled": track.isEnabled,
                    "muted": false,
                    "readyState": "live",
                ],
                "streamIds": streamIds,
            ])
        }
    }

    private func handleRemoveReceiver(pcId: String, receiver: RTCRtpReceiver) {
        guard let track = receiver.track, track.kind == "video" else { return }
        let trackId = track.trackId
        rtcQueue.async { [weak self] in
            guard let self = self, let entry = self.peerConnections[pcId] else { return }
            if let obs = entry.firstFrameObservers.removeValue(forKey: trackId) {
                entry.remoteVideoTracks[trackId]?.remove(obs)
            }
            if let removed = entry.remoteVideoTracks.removeValue(forKey: trackId) {
                DispatchQueue.main.async {
                    if self.currentRemoteVideoTrack === removed {
                        self.setCurrentRemoteVideoTrack(nil)
                    }
                }
            }
        }
    }

    // MARK: - Dispatch Helpers

    private func resolve(_ reqId: Int, result: Any?, error: String?, name: String?) {
        DispatchQueue.main.async { [weak self] in
            self?.onResolveRequest?(reqId, result, error, name)
        }
    }

    private func emitEvent(_ payload: [String: Any]) {
        DispatchQueue.main.async { [weak self] in
            self?.onPeerEvent?(payload)
        }
    }
}
