import Foundation
import Combine
import UIKit
import SwiftUI
import UserNotifications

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
    /// nil until the PBX says so; false means calls cannot ring while the app is closed.
    @Published public private(set) var pushEnabledOnServer: Bool? = nil

    // MARK: - Engine & Call State
    @Published public var connectionStatus: ConnectionStatus = .disconnected
    @Published public var callStatus: CallStatus = .idle
    @Published public var activeCallerName: String = ""
    @Published public var activeCallerNumber: String = ""
    @Published public var isSpeakerOn: Bool = false
    @Published public var isMuted: Bool = false
    @Published public var isCallSheetPresented: Bool = false
    @Published public var showMicrophonePermissionAlert: Bool = false
    @Published public var showCameraPermissionAlert: Bool = false

    // MARK: - Tab Data
    @Published public var callHistory: [CallRecord] = []
    @Published public var contacts: [ContactItem] = []
    @Published public var conversations: [ChatConversation] = []
    @Published public var features: FeatureSettings? = nil
    @Published public var externalChannels: [ExternalChannelInfo] = []
    @Published public var externalThreads: [ExternalThread] = []
    @Published public var externalTotalUnread: Int = 0
    public var isExternalReadOnly: Bool {
        (userProfile?.role ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "read_only_admin"
    }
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
    @Published public var activeExternalThreadKey: String? = nil
    @Published public var pendingNotificationTarget: ChatNotifications.NotificationTarget? = nil

    /// Live chat events for the open conversation screen.
    public let chatMessageReceived = PassthroughSubject<ChatMessage, Never>()
    public let chatMessageDeleted = PassthroughSubject<ChatMessageDeletion, Never>()
    /// Fired when the app resumes from background or the Chat WebSocket reconnects so open views sync missed messages.
    public let chatShouldReload = PassthroughSubject<Void, Never>()

    private var cancellables = Set<AnyCancellable>()
    /// Monotonic counter incremented on every login and logout to discard stale in-flight responses.
    private var sessionGeneration: UInt64 = 0
    private var sipRegistrationPending = false
    /// Live chat presence set remembered even when `presence_snapshot` arrives before `contacts` finish loading.
    private var onlineExtensions = Set<String>()

    private init() {
        SipWebRtcEngine.shared.delegate = self
        ChatWebSocketManager.shared.delegate = self

        ApiClient.shared.onTokenRefreshed = { [weak self] refreshedBaseUrl, oldToken, res in
            Task { @MainActor in
                guard let self = self,
                      let currentBase = self.cleanUrl(self.baseUrl),
                      currentBase == self.cleanUrl(refreshedBaseUrl),
                      self.token == oldToken else { return }
                if let pushEnabled = res.pushConfig?.enabled {
                    self.pushEnabledOnServer = pushEnabled
                }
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
        self.pushEnabledOnServer = res.pushConfig?.enabled
        if res.pushConfig?.enabled == false {
            AppLogManager.shared.warn("AppState", "Push is off on the PBX: calls cannot ring while the app is closed")
        }
        self.isLoggedIn = true
        self.isLoading = false

        UserDefaults.standard.set(normalizedUrl, forKey: "aipbx_base_url")
        if let tok = res.token, !tok.isEmpty {
            SessionStore.save(baseUrl: normalizedUrl, token: tok)
        }
        PushRegistrationManager.shared.uploadIfPossible()

        // Register SIP WebRTC only when the PBX issued a SIP password (Mobile phone mode enabled)
        if let sip = res.sip, !sip.sipPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let dName = res.user?.fullName ?? res.user?.username ?? sip.sipUsername
            SipWebRtcEngine.shared.register(sip: sip, displayName: dName)
            AudioSessionManager.shared.requestMicrophonePermission { _ in }
        } else if let sip = res.sip {
            AppLogManager.shared.warn("AppState", "SIP disabled for extension \(sip.extensionNumber): empty SIP password (check Mobile Phone Mode on PBX)")
            SipWebRtcEngine.shared.unregister()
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

    /// Parses a scanned QR string — either the standard JSON pairing payload
    /// (`{"type":"aipbx_qr_login","server":"...","qr_token":"..."}`) or an
    /// `aipbx://login?server=...&token=...` deep-link URL.
    public func parseScannedQrPayload(_ code: String) -> (serverUrl: String, qrToken: String)? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let type = json["type"] as? String, type == "aipbx_qr_login",
           let server = json["server"] as? String,
           let qrToken = json["qr_token"] as? String,
           let normalized = cleanUrl(server) {
            let cleanToken = qrToken.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanToken.isEmpty {
                return (normalized, cleanToken)
            }
        }

        if let url = URL(string: trimmed),
           url.scheme?.lowercased() == "aipbx",
           url.host?.lowercased() == "login",
           let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            let items = components.queryItems ?? []
            let rawServer = items.first(where: { $0.name == "server" })?.value ?? ""
            let rawToken = items.first(where: { $0.name == "token" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if let normalized = cleanUrl(rawServer), !rawToken.isEmpty {
                return (normalized, rawToken)
            }
        }

        return nil
    }

    /// The confirmed link sign-in. Accepts the captured `PendingLinkLogin` directly
    /// because SwiftUI clears `$pendingLinkLogin` before invoking the alert button action.
    /// The open session is closed only AFTER the NEW sign-in succeeds (on a failed sign-in
    /// the user keeps their session).
    @discardableResult
    public func confirmPendingLinkLogin(_ item: PendingLinkLogin? = nil) -> Task<Void, Never>? {
        guard let pending = item ?? pendingLinkLogin else { return nil }
        pendingLinkLogin = nil
        self.isLoading = true
        self.errorMessage = nil
        return Task { @MainActor in
            do {
                let res = try await ApiClient.shared.qrLogin(baseUrl: pending.serverUrl, qrToken: pending.token)
                guard !Task.isCancelled else { return }
                if self.isLoggedIn { self.logout() }
                await self.handleLoginSuccess(res: res, serverUrl: pending.serverUrl)
            } catch {
                guard !Task.isCancelled else { return }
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
        let tempVoiceNotes = FileManager.default.temporaryDirectory.appendingPathComponent("aipbx-voice-notes", isDirectory: true)
        try? FileManager.default.removeItem(at: tempVoiceNotes)

        isLoggedIn = false
        token = nil
        userProfile = nil
        sipCredentials = nil
        pushEnabledOnServer = nil
        callHistory.removeAll()
        contacts.removeAll()
        onlineExtensions.removeAll()
        conversations.removeAll()
        features = nil
        externalChannels.removeAll()
        externalThreads.removeAll()
        externalTotalUnread = 0
        voicemailMessages.removeAll()
        newVoicemailCount = 0
        activeConversationId = nil
        activeExternalThreadKey = nil
        pendingNotificationTarget = nil
        pendingAnswerChoice = nil
        callStatus = .idle
        isCallSheetPresented = false
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        ChatNotifications.shared.updateBadgeCount(0)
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
    /// Always force-replaces any zombie background socket so registration happens immediately.
    public func wakeForIncomingCall() async {
        if !isLoggedIn {
            // The radio may still be waking up: one failed request must not lose the call.
            // A rejected session is cleared from the Keychain, which ends the retries.
            for _ in 0..<30 { // ends sooner with the pushed call (needsSipConnection)
                if await restoreSessionIfNeeded() { return }
                guard SessionStore.load() != nil, CallKitManager.shared.needsSipConnection else { break }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            CallKitManager.shared.failPushedCall()
            return
        }
        if sipRegistrationPending {
            applyPendingSipRegistration(forceReconnect: true)
            return
        }
        if let sip = sipCredentials, !sip.sipPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let dName = userProfile?.fullName ?? userProfile?.username ?? sip.sipUsername
            SipWebRtcEngine.shared.register(sip: sip, displayName: dName, forceReconnect: true)
        }
    }

    private func applyPendingSipRegistration(forceReconnect: Bool = false) {
        guard sipRegistrationPending, isLoggedIn, let sip = sipCredentials,
              callStatus == .idle || callStatus == .ended else { return }
        sipRegistrationPending = false
        guard !sip.sipPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            SipWebRtcEngine.shared.unregister()
            return
        }
        let name = userProfile?.fullName ?? userProfile?.username ?? sip.sipUsername
        SipWebRtcEngine.shared.register(sip: sip, displayName: name, forceReconnect: forceReconnect)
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
            self.applyKnownPresence()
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

    nonisolated public static func canonicalExternalThreadKey(channel: String, threadId: String) -> String {
        let ch = channel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tid = threadId.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ":+", with: ":")
        return "\(ch):\(tid)"
    }

    public func isExternalThreadActive(channel: String, threadId: String) -> Bool {
        guard let active = activeExternalThreadKey else { return false }
        return active == Self.canonicalExternalThreadKey(channel: channel, threadId: threadId)
    }

    public func handleNotificationTap(userInfo: [AnyHashable: Any]) {
        guard let target = ChatNotifications.parseNotificationTarget(from: userInfo) else { return }
        pendingNotificationTarget = target
        if isLoggedIn {
            Task { @MainActor in
                switch target {
                case .chat:
                    await self.refreshConversations()
                case .externalThread:
                    await self.refreshExternalInbox()
                case .voicemail:
                    await self.refreshVoicemail()
                }
            }
        }
    }

    public func handleAppDidBecomeActive() {
        guard isLoggedIn, let tok = token, !tok.isEmpty else { return }
        PushRegistrationManager.shared.uploadIfPossible()
        ChatWebSocketManager.shared.ensureConnected(baseUrl: baseUrl, token: tok)
        ChatWebSocketManager.shared.setActive(true)
        chatShouldReload.send()
        Task { @MainActor in
            await self.refreshConversations()
            if !self.externalChannels.isEmpty {
                await self.refreshExternalInbox()
            }
            self.syncAppBadge()
        }
    }

    public func syncAppBadge() {
        let total = conversations.reduce(0) { $0 + $1.unreadCount } + externalTotalUnread + newVoicemailCount
        ChatNotifications.shared.updateBadgeCount(total)
    }

    public func handleAppDidEnterBackground() {
        ChatWebSocketManager.shared.setActive(false)
    }

    public func refreshConversations() async {
        guard let token = token else { return }
        let gen = sessionGeneration
        let url = baseUrl
        if let convsRes = try? await ApiClient.shared.getChatConversations(baseUrl: url, token: token) {
            guard isCurrentSession(gen, serverUrl: url, token: token) else { return }
            self.conversations = convsRes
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

    internal enum PendingAnswerChoice: Equatable {
        case audioOnly
        case video(VideoSettings)
    }

    internal var pendingAnswerChoice: PendingAnswerChoice?

    internal func resolvedVideoSettingsForAnswer(
        choice: PendingAnswerChoice?,
        incomingHasVideo: Bool,
        videoCallsEnabled: Bool
    ) -> VideoSettings? {
        switch choice {
        case .audioOnly:
            return nil
        case .video(let settings):
            return settings
        case .none:
            guard incomingHasVideo && videoCallsEnabled else { return nil }
            return features?.video ?? VideoSettings(enabled: true, resolution: "1280x720", fps: 24)
        }
    }

    public func answerCall(withVideo: Bool = false) {
        let choice: PendingAnswerChoice = withVideo
            ? .video(features?.video ?? VideoSettings(enabled: true, resolution: "1280x720", fps: 24))
            : .audioOnly
        pendingAnswerChoice = choice
        if CallKitManager.shared.hasActiveCallUUID && callStatus == .ringingIncoming {
            CallKitManager.shared.requestAnswerCurrentCall { [weak self] in
                Task { @MainActor in
                    guard let self = self, let activeChoice = self.pendingAnswerChoice else { return }
                    let cfg = self.resolvedVideoSettingsForAnswer(
                        choice: activeChoice,
                        incomingHasVideo: SipWebRtcEngine.shared.incomingHasVideo,
                        videoCallsEnabled: self.isVideoCallsEnabled
                    )
                    self.pendingAnswerChoice = nil
                    SipWebRtcEngine.shared.answerCall(video: cfg)
                }
            }
        } else {
            let cfg = resolvedVideoSettingsForAnswer(
                choice: choice,
                incomingHasVideo: SipWebRtcEngine.shared.incomingHasVideo,
                videoCallsEnabled: isVideoCallsEnabled
            )
            pendingAnswerChoice = nil
            SipWebRtcEngine.shared.answerCall(video: cfg)
        }
    }

    public func answerFromCallKit() {
        let choice = pendingAnswerChoice
        pendingAnswerChoice = nil
        let cfg = resolvedVideoSettingsForAnswer(
            choice: choice,
            incomingHasVideo: SipWebRtcEngine.shared.incomingHasVideo,
            videoCallsEnabled: isVideoCallsEnabled
        )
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
        pendingAnswerChoice = nil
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

    internal func applyKnownPresence() {
        var online = onlineExtensions
        if (connectionStatus == .connected || ChatWebSocketManager.shared.isConnected),
           let ownExt = userProfile?.extensionNumber, !ownExt.isEmpty {
            online.insert(ownExt)
        }
        for idx in contacts.indices {
            if online.contains(contacts[idx].extensionNumber),
               contacts[idx].status.lowercased() == "offline" {
                contacts[idx].status = "online"
            }
        }
    }

    internal func recordPresenceEvent(extensionNumber: String, isOnline: Bool) {
        guard !extensionNumber.isEmpty else { return }
        if isOnline {
            onlineExtensions.insert(extensionNumber)
        } else {
            onlineExtensions.remove(extensionNumber)
        }
        if let idx = contacts.firstIndex(where: { $0.extensionNumber == extensionNumber }) {
            let keepOwnOnline = !isOnline
                && extensionNumber == userProfile?.extensionNumber
                && connectionStatus == .connected
            if keepOwnOnline {
                contacts[idx].status = "online"
            } else {
                contacts[idx].status = isOnline ? "online" : "offline"
            }
        }
    }

    // MARK: - SipWebRtcEngineDelegate

    nonisolated public func engineDidUpdateConnectionStatus(_ status: ConnectionStatus) {
        Task { @MainActor in
            self.connectionStatus = status
            self.applyKnownPresence()
        }
    }

    nonisolated public func engineDidUpdateCallStatus(_ status: CallStatus) {
        Task { @MainActor in
            self.callStatus = status
            if status == .ringingIncoming || status == .connecting || status == .active || status == .onHold {
                self.isCallSheetPresented = true
            } else if status == .ended || status == .idle {
                self.pendingAnswerChoice = nil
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
            self.pendingAnswerChoice = nil
            self.activeCallerName = callerName
            self.activeCallerNumber = callerNumber
            self.isCallSheetPresented = true
        }
    }

    nonisolated public func engineDidDenyMicrophonePermission() {
        Task { @MainActor in
            self.pendingAnswerChoice = nil
            self.isCallSheetPresented = false
            self.showMicrophonePermissionAlert = true
        }
    }

    // MARK: - ChatWebSocketDelegate

    nonisolated public func webSocketDidUpdateConnectionState(_ isConnected: Bool) {
        Task { @MainActor in
            AppLogManager.shared.info("AppState", "WebSocket state: \(isConnected ? "Connected" : "Disconnected")")
            if isConnected {
                self.applyKnownPresence()
                self.chatShouldReload.send()
                await self.refreshConversations()
                if !self.externalChannels.isEmpty {
                    await self.refreshExternalInbox()
                }
            } else {
                self.onlineExtensions.removeAll()
            }
        }
    }

    nonisolated public func webSocketDidReceiveGroupCreated(_ conversation: ChatConversation) {
        Task { @MainActor in
            if !self.conversations.contains(where: { $0.id == conversation.id }) {
                self.conversations.insert(conversation, at: 0)
            }
        }
    }

    nonisolated public func webSocketDidReceiveGroupDeleted(conversationId: Int) {
        Task { @MainActor in
            self.conversations.removeAll { $0.id == conversationId }
            self.syncAppBadge()
        }
    }

    nonisolated public func webSocketDidReceiveNewMessage(_ message: ChatMessage) {
        Task { @MainActor in
            let isMine = message.isMe ?? false
            let isOpen = self.activeConversationId == message.conversationId
            var conversation: ChatConversation? = nil
            if let index = self.conversations.firstIndex(where: { $0.id == message.conversationId }) {
                let previewText: String?
                if let text = message.message, !text.isEmpty {
                    previewText = text
                } else if message.msgType == "image" {
                    previewText = "📷"
                } else if message.msgType == "file" {
                    previewText = "📎 " + (message.fileName ?? "")
                } else {
                    previewText = message.message
                }
                self.conversations[index].lastMessageText = previewText
                self.conversations[index].lastMessageAt = message.createdAt
                self.conversations[index].lastSystemEvent = message.systemEvent
                self.conversations[index].lastSystemMeta = message.systemMeta
                if !isOpen && !isMine {
                    self.conversations[index].unreadCount += 1
                }
                let updated = self.conversations.remove(at: index)
                self.conversations.insert(updated, at: 0)
                conversation = updated
            } else {
                // Brand-new conversation (direct, group, or first app notice): fetch the list so it appears immediately.
                await self.refreshConversations()
                conversation = self.conversations.first(where: { $0.id == message.conversationId })
            }
            self.chatMessageReceived.send(message)

            if message.isAppNotice {
                if let slug = message.appNoticeSlug, let focus = message.appNoticeFocus,
                   (message.isMobileInboxNotice || self.externalChannels.contains(where: { $0.slug == slug })) {
                    await self.refreshExternalInbox()
                    let isViewingThread = self.isExternalThreadActive(channel: slug, threadId: focus)
                        && UIApplication.shared.applicationState == .active
                    if !isViewingThread {
                        let title = conversation?.displayTitle ?? message.senderName
                        ChatNotifications.shared.showExternal(
                            channel: slug,
                            threadId: focus,
                            title: title,
                            body: message.message ?? ""
                        )
                    }
                    return
                }
                if !(isOpen && UIApplication.shared.applicationState == .active) {
                    ChatNotifications.shared.show(message: message, conversation: conversation)
                }
                return
            }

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
            self.recordPresenceEvent(extensionNumber: extensionNumber, isOnline: isOnline)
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

    nonisolated public func webSocketDidReceiveExternalMessage(channel: String, threadId: String, title: String, text: String) {
        Task { @MainActor in
            await self.refreshExternalInbox()
            let isViewingThread = self.isExternalThreadActive(channel: channel, threadId: threadId)
                && UIApplication.shared.applicationState == .active
            if !isViewingThread {
                let displayTitle = title.isEmpty ? channel.capitalized : title
                ChatNotifications.shared.showExternal(
                    channel: channel,
                    threadId: threadId,
                    title: displayTitle,
                    body: text
                )
            }
        }
    }
}
