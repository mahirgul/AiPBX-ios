import Foundation
import Combine
import UIKit
import SwiftUI

@MainActor
public final class AppState: ObservableObject, SipWebRtcEngineDelegate, ChatWebSocketDelegate {
    public static let shared = AppState()

    // MARK: - Auth & Session State
    @Published public var isLoggedIn: Bool = false
    @Published public var isLoading: Bool = false
    @Published public var errorMessage: String? = nil
    /// When set, the login screen asks for the two-step verification code (the server's message).
    @Published public var otpPromptMessage: String? = nil

    @Published public var baseUrl: String = UserDefaults.standard.string(forKey: "aipbx_base_url") ?? "https://pbx.example.com"
    @Published public var savedUsername: String = UserDefaults.standard.string(forKey: "aipbx_username") ?? ""
    @Published public var rememberMe: Bool = UserDefaults.standard.bool(forKey: "aipbx_remember_me")

    @Published public var userProfile: UserProfile? = nil
    @Published public var token: String? = nil
    @Published public var sipCredentials: SipCredentials? = nil

    // MARK: - Engine & Call State
    @Published public var connectionStatus: ConnectionStatus = .disconnected
    @Published public var callStatus: CallStatus = .idle
    @Published public var activeCallerName: String = ""
    @Published public var activeCallerNumber: String = ""
    @Published public var isSpeakerOn: Bool = false
    @Published public var isMuted: Bool = false
    @Published public var isCallSheetPresented: Bool = false
    @Published public var showMicrophonePermissionAlert: Bool = false

    // MARK: - Tab Data
    @Published public var callHistory: [CallRecord] = []
    @Published public var contacts: [ContactItem] = []
    @Published public var conversations: [ChatConversation] = []
    @Published public var features: FeatureSettings? = nil
    @Published public var externalChannels: [ExternalChannelInfo] = []
    @Published public var externalThreads: [ExternalThread] = []
    @Published public var externalTotalUnread: Int = 0
    @Published public var externalReadOnly: Bool = false
    @Published public var voicemailMessages: [VoicemailMessage] = []
    @Published public var newVoicemailCount: Int = 0

    /// An aipbx://login link, browser sign-in callback, or QR from another server: waiting for the user's confirmation.
    public struct PendingLinkLogin: Identifiable {
        public let id = UUID()
        public let serverUrl: String
        public let token: String
        public let isExternalAuth: Bool
        public var host: String {
            guard let comps = URLComponents(string: serverUrl), let h = comps.host else { return serverUrl }
            let portPart = comps.port.map { ":\($0)" } ?? ""
            let pathPart = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return pathPart.isEmpty ? "\(h)\(portPart)" : "\(h)\(portPart)/\(pathPart)"
        }

        public init(serverUrl: String, token: String, isExternalAuth: Bool = false) {
            self.serverUrl = serverUrl
            self.token = token
            self.isExternalAuth = isExternalAuth
        }
    }
    @Published public var pendingLinkLogin: PendingLinkLogin? = nil
    @Published public var activeConversationId: Int? = nil

    /// Live chat events for the open conversation screen.
    public let chatMessageReceived = PassthroughSubject<ChatMessage, Never>()
    public let chatMessageDeleted = PassthroughSubject<ChatMessageDeletion, Never>()

    private var cancellables = Set<AnyCancellable>()
    /// Monotonic counter incremented on every login and logout to discard stale in-flight responses.
    private var sessionGeneration: UInt64 = 0
    private var sipRegistrationPending = false

    private init() {
        SipWebRtcEngine.shared.delegate = self
        ChatWebSocketManager.shared.delegate = self

        ApiClient.shared.onTokenRefreshed = { [weak self] refreshedBaseUrl, oldToken, res in
            Task { @MainActor in
                guard let self = self,
                      let currentBase = self.cleanUrl(self.baseUrl),
                      currentBase == self.cleanUrl(refreshedBaseUrl),
                      self.token == oldToken else { return }
                if let newTok = res.token, !newTok.isEmpty {
                    self.token = newTok
                    ChatWebSocketManager.shared.updateReconnectToken(baseUrl: self.baseUrl, token: newTok)
                    PushRegistrationManager.shared.uploadIfPossible()
                }
                if let user = res.user {
                    self.userProfile = user
                }
                if let sip = res.sip {
                    self.sipCredentials = sip
                    self.sipRegistrationPending = true
                    self.applyPendingSipRegistration()
                }
            }
        }

        ApiClient.shared.onSessionRejected = { [weak self] rejectedBaseUrl, rejectedToken in
            Task { @MainActor in
                guard let self = self,
                      let currentBase = self.cleanUrl(self.baseUrl),
                      currentBase == self.cleanUrl(rejectedBaseUrl),
                      self.token == rejectedToken else { return }
                self.logout()
            }
        }

        AudioSessionManager.shared.$isSpeakerOn
            .receive(on: DispatchQueue.main)
            .assign(to: \.isSpeakerOn, on: self)
            .store(in: &cancellables)

        AudioSessionManager.shared.$isMuted
            .receive(on: DispatchQueue.main)
            .assign(to: \.isMuted, on: self)
            .store(in: &cancellables)

        CallKitManager.shared.onAnswerCall = { [weak self] in
            Task { @MainActor in
                self?.answerFromCallKit()
            }
        }

        CallKitManager.shared.onEndCall = { [weak self] in
            Task { @MainActor in
                self?.endCall()
            }
        }

        CallKitManager.shared.onSetMute = { muted in
            Task { @MainActor in
                SipWebRtcEngine.shared.setMute(muted)
            }
        }

        CallKitManager.shared.onSetHold = { held in
            Task { @MainActor in
                SipWebRtcEngine.shared.setHold(held)
            }
        }

        CallKitManager.shared.onPlayDTMF = { digits in
            Task { @MainActor in
                for ch in digits {
                    SipWebRtcEngine.shared.sendDTMF(String(ch))
                }
            }
        }
    }

    // MARK: - Login & Logout

    public func login(serverUrl: String, username: String, pass: String, otp: String? = nil) async -> Bool {
        isLoading = true
        errorMessage = nil
        otpPromptMessage = nil

        do {
            let res = try await ApiClient.shared.login(baseUrl: serverUrl, userOrExt: username, pass: pass, otp: otp)
            if rememberMe {
                UserDefaults.standard.set(username, forKey: "aipbx_username")
                UserDefaults.standard.set(true, forKey: "aipbx_remember_me")
            } else {
                UserDefaults.standard.removeObject(forKey: "aipbx_username")
                UserDefaults.standard.set(false, forKey: "aipbx_remember_me")
            }
            await handleLoginSuccess(res: res, serverUrl: serverUrl)
            return true
        } catch ApiError.otpRequired(let msg) {
            self.isLoading = false
            self.otpPromptMessage = msg
            return false
        } catch {
            self.isLoading = false
            self.errorMessage = error.localizedDescription
            return false
        }
    }

    public func handleLoginSuccess(res: LoginResponse, serverUrl: String) async {
        sessionGeneration &+= 1
        sipRegistrationPending = false
        let normalizedUrl = cleanUrl(serverUrl) ?? serverUrl
        self.baseUrl = normalizedUrl
        self.token = res.token
        self.userProfile = res.user
        self.sipCredentials = res.sip
        self.isLoggedIn = true
        self.isLoading = false

        UserDefaults.standard.set(normalizedUrl, forKey: "aipbx_base_url")
        if let tok = res.token, !tok.isEmpty {
            SessionStore.save(baseUrl: normalizedUrl, token: tok)
        }
        PushRegistrationManager.shared.uploadIfPossible()

        // Register SIP WebRTC
        if let sip = res.sip {
            let dName = res.user?.fullName ?? res.user?.username ?? sip.sipUsername
            SipWebRtcEngine.shared.register(sip: sip, displayName: dName)
            AudioSessionManager.shared.requestMicrophonePermission { _ in }
        }

        // Connect Chat WebSocket
        if let tok = res.token {
            ChatWebSocketManager.shared.connect(baseUrl: normalizedUrl, token: tok)
        }

        // Refresh initial data
        await refreshAllData()
    }

    public func loginWithGoogle(serverUrl: String, idToken: String) async -> Bool {
        isLoading = true
        errorMessage = nil

        do {
            let res = try await ApiClient.shared.googleLogin(baseUrl: serverUrl, idToken: idToken)
            await handleLoginSuccess(res: res, serverUrl: serverUrl)
            return true
        } catch {
            self.isLoading = false
            self.errorMessage = error.localizedDescription
            return false
        }
    }

    public func loginWithQr(serverUrl: String, qrToken: String) async -> Bool {
        isLoading = true
        errorMessage = nil

        do {
            let res = try await ApiClient.shared.qrLogin(baseUrl: serverUrl, qrToken: qrToken)
            await handleLoginSuccess(res: res, serverUrl: serverUrl)
            return true
        } catch {
            self.isLoading = false
            self.errorMessage = error.localizedDescription
            return false
        }
    }

    internal func cleanUrl(_ url: String) -> String? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty,
              var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil else {
            return nil
        }
        components.scheme = "https"
        components.host = host.lowercased()
        components.path = components.path.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        guard let normalized = components.string, components.url != nil else {
            return nil
        }
        return normalized
    }

    public struct PendingAuthFlow {
        public let serverUrl: String
        public let stateNonce: String
        public let startedAt: Date
        public var isValid: Bool {
            Date().timeIntervalSince(startedAt) < 300 // 5 minutes validity
        }
    }
    public var activeAuthFlow: PendingAuthFlow?

    @discardableResult
    public func startExternalAuth(serverUrl: String) -> PendingAuthFlow? {
        guard let clean = cleanUrl(serverUrl) else {
            activeAuthFlow = nil
            return nil
        }
        let flow = PendingAuthFlow(serverUrl: clean, stateNonce: UUID().uuidString.lowercased(), startedAt: Date())
        activeAuthFlow = flow
        return flow
    }

    public func handleDeepLinkUrl(_ url: URL) {
        guard url.scheme?.lowercased() == "aipbx",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        let queryItems = components.queryItems ?? []
        func param(_ name: String) -> String? {
            queryItems.first(where: { $0.name == name })?.value?.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        switch url.host?.lowercased() {
        case "login":
            // Invitation email / mobile sign-in page: aipbx://login?server=…&token=…
            let rawServer = param("server") ?? ""
            let token = param("token") ?? ""
            guard let server = cleanUrl(rawServer), !token.isEmpty else {
                errorMessage = L("The sign-in link is missing or broken.")
                return
            }
            // A fake link must not connect the app to another PBX: ask first.
            pendingLinkLogin = PendingLinkLogin(serverUrl: server, token: token)

        case "auth":
            // Returning from external OAuth (Google / SAML / OIDC)
            guard let flow = activeAuthFlow, flow.isValid,
                  let targetServer = cleanUrl(flow.serverUrl) else {
                errorMessage = L("Google sign-in could not be completed. Please try again.")
                activeAuthFlow = nil
                return
            }
            // If the callback includes a state parameter, verify exact nonce match against active flow.
            if let returnedState = param("state"), !returnedState.isEmpty, returnedState != flow.stateNonce {
                errorMessage = L("Google sign-in could not be completed. Please try again.")
                activeAuthFlow = nil
                return
            }
            activeAuthFlow = nil

            if param("success") == "1" {
                guard let code = param("code"), !code.isEmpty else {
                    errorMessage = L("Google sign-in could not be completed. Please try again.")
                    return
                }
                // Always require explicit user confirmation before exchanging the callback code.
                pendingLinkLogin = PendingLinkLogin(serverUrl: targetServer, token: code, isExternalAuth: true)
            } else {
                // Do not display raw, untrusted external error text
                errorMessage = L("Google sign-in failed.")
            }

        default:
            return
        }
    }

    /// The confirmed link sign-in. The open session is closed only AFTER the
    /// NEW sign-in succeeds (on a failed sign-in the user keeps their session).
    public func confirmPendingLinkLogin() {
        guard let pending = pendingLinkLogin else { return }
        pendingLinkLogin = nil
        Task { @MainActor in
            self.isLoading = true
            self.errorMessage = nil
            do {
                let res = try await ApiClient.shared.qrLogin(baseUrl: pending.serverUrl, qrToken: pending.token)
                if self.isLoggedIn { self.logout() }
                await self.handleLoginSuccess(res: res, serverUrl: pending.serverUrl)
            } catch {
                self.isLoading = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    public func logout() {
        sessionGeneration &+= 1
        sipRegistrationPending = false
        restoreTask?.cancel()
        restoreTask = nil
        activeAuthFlow = nil
        if let tok = token, !tok.isEmpty {
            PushRegistrationManager.shared.unregister(baseUrl: baseUrl, token: tok)
        }
        SessionStore.clear()
        SipWebRtcEngine.shared.unregister()
        ChatWebSocketManager.shared.disconnect()
        AppLogManager.shared.clear()
        URLCache.shared.removeAllCachedResponses()
        let tempAttachments = FileManager.default.temporaryDirectory.appendingPathComponent("aipbx-attachments", isDirectory: true)
        try? FileManager.default.removeItem(at: tempAttachments)

        isLoggedIn = false
        token = nil
        userProfile = nil
        sipCredentials = nil
        callHistory.removeAll()
        contacts.removeAll()
        conversations.removeAll()
        features = nil
        externalChannels.removeAll()
        externalThreads.removeAll()
        externalTotalUnread = 0
        externalReadOnly = false
        voicemailMessages.removeAll()
        newVoicemailCount = 0
        callStatus = .idle
        isCallSheetPresented = false
    }

    // MARK: - Session restore & push wake-up

    private var restoreTask: Task<Bool, Never>?

    /// Signs back in with the token kept in the Keychain (app relaunched by
    /// iOS or by the user). A rejected token (expired, account disabled) is
    /// forgotten; a network error keeps it for the next try.
    @discardableResult
    public func restoreSessionIfNeeded() async -> Bool {
        if isLoggedIn { return true }
        if let running = restoreTask { return await running.value }
        guard let saved = SessionStore.load() else { return false }

        let task = Task<Bool, Never> { @MainActor in
            self.isLoading = true
            defer { if !self.isLoggedIn { self.isLoading = false } }
            do {
                let res = try await ApiClient.shared.refreshSession(baseUrl: saved.baseUrl, token: saved.token)
                guard let currentSaved = SessionStore.load(),
                      currentSaved.token == saved.token,
                      let currentClean = self.cleanUrl(currentSaved.baseUrl),
                      currentClean == self.cleanUrl(saved.baseUrl) else {
                    AppLogManager.shared.info("AppState", "Session changed or cleared during restore; ignoring stale response")
                    return false
                }
                await self.handleLoginSuccess(res: res, serverUrl: saved.baseUrl)
                AppLogManager.shared.info("AppState", "Session restored")
                return true
            } catch ApiError.serverError(let code, _) where code == 401 || code == 403 {
                if let currentSaved = SessionStore.load(),
                   currentSaved.token == saved.token,
                   let currentClean = self.cleanUrl(currentSaved.baseUrl),
                   currentClean == self.cleanUrl(saved.baseUrl) {
                    SessionStore.clear()
                }
                AppLogManager.shared.warn("AppState", "Saved session rejected (\(code)); sign-in needed")
                return false
            } catch {
                AppLogManager.shared.warn("AppState", "Session restore failed: \(error.localizedDescription)")
                return false
            }
        }
        restoreTask = task
        let ok = await task.value
        restoreTask = nil
        return ok
    }

    /// A VoIP push announced a call: make sure the SIP account is registered
    /// so the PBX can deliver the INVITE (it waits for the mobile contact).
    public func wakeForIncomingCall() async {
        if !isLoggedIn {
            if !(await restoreSessionIfNeeded()) {
                CallKitManager.shared.failPushedCall()
            }
            return
        }
        if sipRegistrationPending {
            applyPendingSipRegistration()
            return
        }
        if let sip = sipCredentials {
            let dName = userProfile?.fullName ?? userProfile?.username ?? sip.sipUsername
            SipWebRtcEngine.shared.register(sip: sip, displayName: dName)
        }
    }

    private func applyPendingSipRegistration() {
        guard sipRegistrationPending, isLoggedIn, let sip = sipCredentials,
              callStatus == .idle || callStatus == .ended else { return }
        sipRegistrationPending = false
        let name = userProfile?.fullName ?? userProfile?.username ?? sip.sipUsername
        SipWebRtcEngine.shared.register(sip: sip, displayName: name)
    }

    // MARK: - Data Synchronization

    /// Same login on the same server. The token is not compared: a refresh during the
    /// request changes it inside the same session, and that answer is still ours.
    private func isCurrentSession(_ gen: UInt64, serverUrl: String, token: String) -> Bool {
        return isLoggedIn && sessionGeneration == gen && self.baseUrl == serverUrl
    }

    public func refreshAllData() async {
        guard let token = token else { return }
        let gen = sessionGeneration
        let url = baseUrl

        async let histTask = ApiClient.shared.getCallHistory(baseUrl: url, token: token)
        async let contactsTask = ApiClient.shared.getContacts(baseUrl: url, token: token)
        async let convsTask = ApiClient.shared.getChatConversations(baseUrl: url, token: token)
        async let featTask = ApiClient.shared.getFeatures(baseUrl: url, token: token)
        async let vmTask = ApiClient.shared.getVoicemail(baseUrl: url, token: token)

        if let historyRes = try? await histTask {
            guard isCurrentSession(gen, serverUrl: url, token: token) else { return }
            self.callHistory = historyRes.calls ?? []
        }
        if let contactsRes = try? await contactsTask {
            guard isCurrentSession(gen, serverUrl: url, token: token) else { return }
            self.contacts = contactsRes
        }
        if let convsRes = try? await convsTask {
            guard isCurrentSession(gen, serverUrl: url, token: token) else { return }
            self.conversations = convsRes
        }
        if let featRes = try? await featTask {
            guard isCurrentSession(gen, serverUrl: url, token: token) else { return }
            self.features = featRes
            let channels = featRes.externalChannels ?? []
            self.externalChannels = channels
            if channels.isEmpty {
                self.externalThreads = []
                self.externalTotalUnread = 0
                self.externalReadOnly = false
            }
        }
        if let vmRes = try? await vmTask {
            guard isCurrentSession(gen, serverUrl: url, token: token) else { return }
            let msgs = vmRes.messages ?? []
            self.voicemailMessages = msgs
            self.newVoicemailCount = vmRes.newCount ?? msgs.filter { $0.isNew }.count
        }
        if !self.externalChannels.isEmpty {
            await refreshExternalInbox()
        }
    }

    public func refreshExternalInbox() async {
        guard let token = token, !externalChannels.isEmpty else { return }
        let gen = sessionGeneration
        let url = baseUrl
        if let res = try? await ApiClient.shared.getExternalInbox(baseUrl: url, token: token) {
            guard isCurrentSession(gen, serverUrl: url, token: token) else { return }
            if let ch = res.channels {
                self.externalChannels = ch
            }
            let threads = res.threads ?? []
            self.externalThreads = threads
            self.externalTotalUnread = res.totalUnread ?? threads.reduce(0) { $0 + $1.unreadCount }
            self.externalReadOnly = res.readOnly ?? false
        }
    }

    public func refreshVoicemail() async {
        guard let token = token else { return }
        let gen = sessionGeneration
        let url = baseUrl
        if let vmRes = try? await ApiClient.shared.getVoicemail(baseUrl: url, token: token) {
            guard isCurrentSession(gen, serverUrl: url, token: token) else { return }
            let msgs = vmRes.messages ?? []
            self.voicemailMessages = msgs
            self.newVoicemailCount = vmRes.newCount ?? msgs.filter { $0.isNew }.count
        }
    }

    public func refreshCallHistory() async {
        guard let token = token else { return }
        let gen = sessionGeneration
        let url = baseUrl
        if let historyRes = try? await ApiClient.shared.getCallHistory(baseUrl: url, token: token) {
            guard isCurrentSession(gen, serverUrl: url, token: token) else { return }
            self.callHistory = historyRes.calls ?? []
        }
    }

    public func updateFeatures(_ settings: FeatureSettings) async {
        guard let token = token else { return }
        let gen = sessionGeneration
        let url = baseUrl
        do {
            let success = try await ApiClient.shared.updateFeatures(baseUrl: url, token: token, settings: settings)
            if success && isCurrentSession(gen, serverUrl: url, token: token) {
                self.features = settings
                AppLogManager.shared.info("AppState", "Features updated successfully")
            }
        } catch {
            AppLogManager.shared.error("AppState", "Error updating features: \(error.localizedDescription)")
        }
    }

    // MARK: - Call Handling

    public var isVideoCallsEnabled: Bool {
        return features?.video?.enabled ?? false
    }

    public var isChatCallsEnabled: Bool {
        return features?.chatCalls ?? false
    }

    public func makeCall(to target: String, withVideo: Bool = false) {
        guard !target.isEmpty else { return }
        applyPendingSipRegistration()
        self.activeCallerName = target
        self.activeCallerNumber = target
        if AudioSessionManager.shared.isMicrophoneAuthorized {
            self.isCallSheetPresented = true
        }
        let videoCfg = withVideo ? (features?.video ?? VideoSettings(enabled: true, resolution: "1280x720", fps: 24)) : nil
        SipWebRtcEngine.shared.makeCall(target: target, video: videoCfg)
    }

    private var pendingAnswerVideo: VideoSettings?

    public func answerCall(withVideo: Bool = false) {
        let videoCfg = withVideo ? (features?.video ?? VideoSettings(enabled: true, resolution: "1280x720", fps: 24)) : nil
        pendingAnswerVideo = videoCfg
        if CallKitManager.shared.hasActiveCallUUID && callStatus == .ringingIncoming {
            CallKitManager.shared.requestAnswerCurrentCall { [weak self] in
                Task { @MainActor in
                    guard let self = self else { return }
                    let cfg = self.pendingAnswerVideo
                    self.pendingAnswerVideo = nil
                    SipWebRtcEngine.shared.answerCall(video: cfg)
                }
            }
        } else {
            pendingAnswerVideo = nil
            SipWebRtcEngine.shared.answerCall(video: videoCfg)
        }
    }

    public func answerFromCallKit() {
        let cfg = pendingAnswerVideo
        pendingAnswerVideo = nil
        SipWebRtcEngine.shared.answerCall(video: cfg)
    }

    public func transferCall(to target: String) {
        let clean = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        SipWebRtcEngine.shared.transferCall(target: clean)
    }

    public func toggleCamera() {
        SipWebRtcEngine.shared.toggleCamera()
    }

    public func switchCamera() {
        SipWebRtcEngine.shared.switchCamera()
    }

    public func endCall() {
        SipWebRtcEngine.shared.terminateCall()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            self.isCallSheetPresented = false
        }
    }

    public func toggleSpeaker() {
        AudioSessionManager.shared.setSpeaker(enabled: !isSpeakerOn)
    }

    public func toggleMute() {
        let next = !SipWebRtcEngine.shared.isMuted
        if CallKitManager.shared.hasActiveCallUUID {
            CallKitManager.shared.requestSetMute(next) {
                SipWebRtcEngine.shared.setMute(next)
            }
        } else {
            SipWebRtcEngine.shared.setMute(next)
        }
    }

    public func toggleHold() {
        let next = !SipWebRtcEngine.shared.isHeld
        if CallKitManager.shared.hasActiveCallUUID {
            CallKitManager.shared.requestSetHold(next) {
                SipWebRtcEngine.shared.setHold(next)
            }
        } else {
            SipWebRtcEngine.shared.setHold(next)
        }
    }

    public func sendDTMF(_ digit: String) {
        SipWebRtcEngine.shared.sendDTMF(digit)
    }

    // MARK: - SipWebRtcEngineDelegate

    nonisolated public func engineDidUpdateConnectionStatus(_ status: ConnectionStatus) {
        Task { @MainActor in
            self.connectionStatus = status
        }
    }

    nonisolated public func engineDidUpdateCallStatus(_ status: CallStatus) {
        Task { @MainActor in
            self.callStatus = status
            if status == .ringingIncoming || status == .connecting || status == .active || status == .onHold {
                self.isCallSheetPresented = true
            } else if status == .ended || status == .idle {
                self.applyPendingSipRegistration()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    if self.callStatus == .idle || self.callStatus == .ended {
                        self.isCallSheetPresented = false
                    }
                }
            }
        }
    }

    nonisolated public func engineDidReceiveIncomingCall(callerName: String, callerNumber: String) {
        Task { @MainActor in
            self.activeCallerName = callerName
            self.activeCallerNumber = callerNumber
            self.isCallSheetPresented = true
        }
    }

    nonisolated public func engineDidDenyMicrophonePermission() {
        Task { @MainActor in
            self.isCallSheetPresented = false
            self.showMicrophonePermissionAlert = true
        }
    }

    // MARK: - ChatWebSocketDelegate

    nonisolated public func webSocketDidUpdateConnectionState(_ isConnected: Bool) {
        Task { @MainActor in
            AppLogManager.shared.info("AppState", "WebSocket state: \(isConnected ? "Connected" : "Disconnected")")
        }
    }

    nonisolated public func webSocketDidReceiveNewMessage(_ message: ChatMessage) {
        Task { @MainActor in
            let isMine = message.isMe ?? false
            let isOpen = self.activeConversationId == message.conversationId
            var conversation: ChatConversation? = nil
            if let index = self.conversations.firstIndex(where: { $0.id == message.conversationId }) {
                self.conversations[index].lastMessageText = message.message
                self.conversations[index].lastMessageAt = message.createdAt
                if !isOpen && !isMine {
                    self.conversations[index].unreadCount += 1
                }
                conversation = self.conversations[index]
            }
            self.chatMessageReceived.send(message)

            if !isMine && !message.isSystem && !(isOpen && UIApplication.shared.applicationState == .active) {
                ChatNotifications.shared.show(message: message, conversation: conversation)
            }
        }
    }

    nonisolated public func webSocketDidReceiveMessageDeleted(conversationId: Int, messageId: Int64) {
        Task { @MainActor in
            self.chatMessageDeleted.send(ChatMessageDeletion(conversationId: conversationId, messageId: messageId))
        }
    }

    nonisolated public func webSocketDidReceivePresence(extensionNumber: String, isOnline: Bool) {
        Task { @MainActor in
            if let idx = self.contacts.firstIndex(where: { $0.extensionNumber == extensionNumber }) {
                self.contacts[idx].status = isOnline ? "online" : "offline"
            }
        }
    }

    nonisolated public func webSocketDidReceiveTyping(conversationId: Int, senderName: String, isTyping: Bool) {
        // Handled in ChatRoomView
    }

    nonisolated public func webSocketDidReceiveVoicemail(newCount: Int) {
        Task { @MainActor in
            self.newVoicemailCount = newCount
            await self.refreshVoicemail()
        }
    }
}
