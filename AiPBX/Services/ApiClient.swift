import Foundation

public enum ApiError: LocalizedError {
    case invalidUrl
    case serverError(statusCode: Int, message: String)
    case decodingError(Error)
    case networkError(Error)
    case custom(String)
    /// The password is right but the two-step verification code is needed (or the code is wrong).
    case otpRequired(String)

    public var errorDescription: String? {
        switch self {
        case .invalidUrl: return L("Invalid server address.")
        case .serverError(let code, let msg): return L("Server error (%@): %@", "\(code)", "\(msg)")
        case .decodingError(let err): return L("Data processing error: %@", "\(err.localizedDescription)")
        case .networkError(let err): return L("Network error: %@", "\(err.localizedDescription)")
        case .custom(let msg): return msg
        case .otpRequired(let msg): return msg
        }
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let serverTrust = challenge.protectionSpace.serverTrust {
            TlsIntermediateCache.shared.recordIntermediates(
                from: serverTrust,
                forHost: challenge.protectionSpace.host
            )
        }
        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

public final class ApiClient {
    /// Every request carries the app language, so the server answers in it.
    private func makeRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(AppLanguage.shared.code, forHTTPHeaderField: "X-App-Language")
        return request
    }

    public static let shared = ApiClient()

    /// Called when a 401 triggers a reactive token refresh so AppState can update its in-memory token.
    /// Carries the server address and previous token so receivers ignore stale/crossed refreshes.
    public var onTokenRefreshed: ((_ baseUrl: String, _ oldToken: String, LoginResponse) -> Void)?
    /// Called when refresh.php rejects the saved session with 401/403.
    /// Carries the server address and rejected token so receivers only act if still on that session.
    public var onSessionRejected: ((_ baseUrl: String, _ rejectedToken: String) -> Void)?

    private let sessionDelegate = NoRedirectDelegate()
    private let session: URLSession
    private let refreshLock = NSLock()
    private var inFlightRefreshes: [String: Task<LoginResponse, Error>] = [:]

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15.0
        config.timeoutIntervalForResource = 30.0
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config, delegate: sessionDelegate, delegateQueue: nil)
    }

    private func cleanUrl(_ baseUrl: String) -> String {
        let trimmed = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty,
              var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil else {
            return ""
        }
        components.scheme = "https"
        components.host = host.lowercased()
        components.path = components.path.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        guard components.url != nil, let normalized = components.string else {
            return ""
        }
        return normalized
    }

    public func httpsEndpoint(baseUrl: String, path: String, queryItems: [URLQueryItem] = []) -> URL? {
        let cleanBase = cleanUrl(baseUrl)
        guard !cleanBase.isEmpty,
              var components = URLComponents(string: cleanBase) else {
            return nil
        }
        let basePath = components.path.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        components.path = basePath + normalizedPath
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        return components.url
    }

    public func pinnedMediaUrl(from rawOrRelativeUrl: String, baseUrl: String) -> URL? {
        let cleanBase = cleanUrl(baseUrl)
        guard !cleanBase.isEmpty,
              let baseComp = URLComponents(string: cleanBase),
              let baseHost = baseComp.host?.lowercased(), !baseHost.isEmpty else {
            return nil
        }
        let raw = rawOrRelativeUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty,
              let rawComp = URLComponents(string: raw),
              rawComp.user == nil,
              rawComp.password == nil,
              rawComp.fragment == nil else {
            return nil
        }
        if rawComp.scheme != nil || rawComp.host != nil {
            guard rawComp.scheme?.lowercased() == "https",
                  let rawHost = rawComp.host?.lowercased(), rawHost == baseHost,
                  rawComp.port == baseComp.port else {
                return nil
            }
        }
        let rawPath = rawComp.path.hasPrefix("/") ? rawComp.path : "/\(rawComp.path)"
        let segments = rawPath.split(separator: "/", omittingEmptySubsequences: false).map { String($0) }
        guard !segments.contains("."), !segments.contains(".."),
              !rawPath.contains("\\"),
              !rawComp.percentEncodedPath.lowercased().contains("%2f"),
              !rawComp.percentEncodedPath.lowercased().contains("%5c") else {
            return nil
        }
        let basePath = baseComp.path.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        let finalPath: String
        if !basePath.isEmpty && rawPath.hasPrefix(basePath + "/chat/media/") {
            finalPath = rawPath
        } else if rawPath.hasPrefix("/chat/media/") {
            finalPath = basePath + rawPath
        } else {
            return nil
        }
        var pinned = URLComponents()
        pinned.scheme = "https"
        pinned.host = baseHost
        pinned.port = baseComp.port
        pinned.path = finalPath
        pinned.percentEncodedQuery = rawComp.percentEncodedQuery
        return pinned.url
    }

    public func fetchMediaData(from rawOrRelativeUrl: String, baseUrl: String, token: String? = nil) async throws -> Data {
        let base = cleanUrl(baseUrl)
        guard !base.isEmpty,
              let url = pinnedMediaUrl(from: rawOrRelativeUrl, baseUrl: base) else {
            throw ApiError.invalidUrl
        }
        let authToken: String
        if let token = token {
            guard !token.isEmpty else {
                throw ApiError.serverError(statusCode: 401, message: L("AiPBX session ended"))
            }
            authToken = token
        } else if let saved = SessionStore.load(),
                  cleanUrl(saved.baseUrl) == base,
                  !saved.token.isEmpty {
            authToken = saved.token
        } else {
            throw ApiError.serverError(statusCode: 401, message: L("AiPBX session ended"))
        }

        var request = makeRequest(url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: authToken)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        guard (200...299).contains(status), !data.isEmpty else {
            throw ApiError.serverError(statusCode: status, message: L("Could not load the photo"))
        }
        return data
    }

    /// Executes an authenticated request and reactively refreshes the token once on HTTP 401.
    /// Strictly bound to the originating server address and session generation to prevent cross-account/cross-server token leakage.
    private func performAuthenticated(_ request: URLRequest, baseUrl: String, token: String) async throws -> (Data, URLResponse) {
        let cleanBase = cleanUrl(baseUrl)
        let started = SessionStore.load()
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 401,
              !cleanBase.isEmpty,
              let started, cleanUrl(started.baseUrl) == cleanBase, !token.isEmpty,
              let saved = SessionStore.load(), cleanUrl(saved.baseUrl) == cleanBase,
              saved.generation == started.generation else {
            return (data, response)
        }

        // Another request may have completed a token rotation right before this request started or finished.
        if saved.token != token {
            if started.generation != nil, let retry = retryRequest(request, baseUrl: cleanBase, token: saved.token) {
                return try await session.data(for: retry)
            }
            return (data, response)
        }
        guard started.token == token else {
            return (data, response)
        }

        let refreshKey = "\(cleanBase)|\(started.generation ?? "")|\(token)"
        let refreshTask = getOrCreateRefreshTask(for: refreshKey) {
            Task<LoginResponse, Error> { [weak self] in
                defer {
                    self?.removeRefreshTask(for: refreshKey)
                }
                guard let self = self else { throw ApiError.custom("ApiClient deallocated") }
                guard let current = SessionStore.load(), self.cleanUrl(current.baseUrl) == cleanBase,
                      current.token == token, current.generation == started.generation else {
                    throw ApiError.custom("Session changed")
                }
                let refreshed = try await self.refreshSession(baseUrl: cleanBase, token: token)
                if let newToken = refreshed.token, !newToken.isEmpty,
                   SessionStore.replaceToken(newToken, ifCurrent: started) {
                    self.onTokenRefreshed?(cleanBase, token, refreshed)
                }
                return refreshed
            }
        }

        let refreshedToken: String?
        do {
            refreshedToken = try await refreshTask.value.token
        } catch ApiError.serverError(let code, _) where code == 401 || code == 403 {
            refreshedToken = nil
            let shouldNotify = SessionStore.clear(ifCurrent: started)
            if shouldNotify {
                onSessionRejected?(cleanBase, token)
            }
        } catch {
            refreshedToken = nil
        }

        if let current = SessionStore.load(), cleanUrl(current.baseUrl) == cleanBase,
           current.generation == started.generation,
           (current.token == refreshedToken || (started.generation != nil && current.token != token)),
           let retry = retryRequest(request, baseUrl: cleanBase, token: current.token) {
            return try await session.data(for: retry)
        }
        return (data, response)
    }

    private func retryRequest(_ request: URLRequest, baseUrl: String, token: String) -> URLRequest? {
        guard !token.isEmpty,
              let reqUrl = request.url,
              let base = URL(string: baseUrl),
              reqUrl.scheme?.lowercased() == base.scheme?.lowercased(),
              reqUrl.host?.lowercased() == base.host?.lowercased(),
              reqUrl.port == base.port else {
            return nil
        }
        let basePath = base.path.hasSuffix("/") ? base.path : base.path + "/"
        guard base.path.isEmpty || reqUrl.path.hasPrefix(basePath) || reqUrl.path == base.path else {
            return nil
        }
        var retry = request
        retry.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return retry
    }

    private func getOrCreateRefreshTask(
        for key: String,
        factory: () -> Task<LoginResponse, Error>
    ) -> Task<LoginResponse, Error> {
        refreshLock.lock()
        defer { refreshLock.unlock() }
        if let existing = inFlightRefreshes[key] {
            return existing
        }
        let task = factory()
        inFlightRefreshes[key] = task
        return task
    }

    private func removeRefreshTask(for key: String) {
        refreshLock.lock()
        defer { refreshLock.unlock() }
        inFlightRefreshes.removeValue(forKey: key)
    }

    // MARK: - Server Ping & Login

    public func ping(baseUrl: String) async throws -> ServerInfo {
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/api/mobile/ping.php") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "GET"

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            throw ApiError.serverError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 500, message: L("Could not reach the server"))
        }

        do {
            return try JSONDecoder().decode(ServerInfo.self, from: data)
        } catch {
            throw ApiError.decodingError(error)
        }
    }

    public func login(baseUrl: String, userOrExt: String, pass: String, otp: String? = nil) async throws -> LoginResponse {
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/api/mobile/login.php") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        var body: [String: Any] = [
            "username": userOrExt,
            "password": pass,
            "platform": "ios"
        ]
        if let otp = otp, !otp.isEmpty {
            body["otp"] = otp
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ApiError.custom(L("No response from the server"))
        }

        // The server's error text (lockout, inactive account, 2FA) is shown to
        // the user as is — the do/catch used to catch its own thrown error and
        // turn it into "Data processing error".
        let res: LoginResponse
        do {
            res = try JSONDecoder().decode(LoginResponse.self, from: data)
        } catch {
            if httpResponse.statusCode == 401 {
                throw ApiError.custom(L("Wrong username or password"))
            }
            throw ApiError.decodingError(error)
        }
        if res.otpRequired == true {
            throw ApiError.otpRequired(res.error ?? L("Verification code required."))
        }
        if !res.success {
            throw ApiError.custom(res.error ?? L("Sign-in failed"))
        }
        return res
    }

    public func googleLogin(baseUrl: String, idToken: String) async throws -> LoginResponse {
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/api/mobile/google_login.php") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        let body: [String: Any] = [
            "id_token": idToken,
            "device_name": "iOS",
            "platform": "ios"
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ApiError.custom(L("No response from the server"))
        }

        do {
            let res = try JSONDecoder().decode(LoginResponse.self, from: data)
            if !res.success {
                throw ApiError.custom(res.error ?? L("Google sign-in failed"))
            }
            return res
        } catch {
            if httpResponse.statusCode == 401 {
                throw ApiError.custom(L("Google account not matched or not authorized"))
            }
            throw ApiError.decodingError(error)
        }
    }

    public func qrLogin(baseUrl: String, qrToken: String) async throws -> LoginResponse {
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/api/mobile/qr_login.php") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        let body: [String: Any] = [
            "qr_token": qrToken,
            "device_name": "iPhone",
            "platform": "ios"
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ApiError.custom(L("No response from the server"))
        }

        do {
            let res = try JSONDecoder().decode(LoginResponse.self, from: data)
            if !res.success {
                throw ApiError.custom(res.error ?? L("QR code sign-in failed"))
            }
            return res
        } catch {
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let errMsg = json["error"] as? String {
                throw ApiError.custom(errMsg)
            }
            if httpResponse.statusCode == 401 {
                throw ApiError.custom(L("The QR code is invalid or expired"))
            }
            throw ApiError.decodingError(error)
        }
    }

    // MARK: - Voicemail

    public func getVoicemail(baseUrl: String, token: String) async throws -> VoicemailResponse {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/api/mobile/voicemail.php") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        let res = try? JSONDecoder().decode(VoicemailResponse.self, from: data)
        guard (200...299).contains(status), let res = res, res.success else {
            throw ApiError.custom(res?.error ?? L("Voicemail could not be loaded"))
        }
        return res
    }

    public func voicemailAction(baseUrl: String, token: String, action: String, id: String) async throws -> VoicemailResponse {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/api/mobile/voicemail.php") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["action": action, "id": id])

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        let res = try? JSONDecoder().decode(VoicemailResponse.self, from: data)
        guard (200...299).contains(status), let res = res, res.success else {
            throw ApiError.custom(res?.error ?? L("Voicemail could not be loaded"))
        }
        return res
    }

    public func downloadVoicemail(baseUrl: String, token: String, id: String) async throws -> Data {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(
            baseUrl: baseUrl,
            path: "/api/mobile/voicemail.php",
            queryItems: [
                URLQueryItem(name: "action", value: "play"),
                URLQueryItem(name: "id", value: id)
            ]
        ) else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        guard (200...299).contains(status), !data.isEmpty else {
            throw ApiError.custom(L("The message could not be played"))
        }
        return data
    }

    // MARK: - Call History

    // The endpoint on the server is call_history.php (same as Android); there was no history.php (404).
    public func getCallHistory(baseUrl: String, token: String, filter: String = "all", limit: Int = 100, offset: Int = 0) async throws -> CallHistoryResponse {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(
            baseUrl: baseUrl,
            path: "/api/mobile/call_history.php",
            queryItems: [
                URLQueryItem(name: "filter", value: filter),
                URLQueryItem(name: "limit", value: "\(limit)"),
                URLQueryItem(name: "offset", value: "\(offset)")
            ]
        ) else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            throw ApiError.serverError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 500, message: L("Could not load history"))
        }

        return try JSONDecoder().decode(CallHistoryResponse.self, from: data)
    }

    // MARK: - Contacts

    public func getContacts(baseUrl: String, token: String) async throws -> [ContactItem] {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/api/mobile/contacts.php") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            throw ApiError.serverError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 500, message: L("Could not load contacts"))
        }

        let res = try JSONDecoder().decode(ContactsResponse.self, from: data)
        return res.contacts ?? []
    }

    // MARK: - Features / DND / Forwarding

    public func getFeatures(baseUrl: String, token: String) async throws -> FeatureSettings {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/api/mobile/features.php") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            throw ApiError.serverError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 500, message: L("Could not get settings"))
        }

        let res = try JSONDecoder().decode(FeaturesResponse.self, from: data)
        if let features = res.features {
            return features
        }
        throw ApiError.custom(res.message ?? L("Could not read PBX settings"))
    }

    public func updateFeatures(baseUrl: String, token: String, settings: FeatureSettings) async throws -> Bool {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/api/mobile/features.php") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        let body: [String: Any] = [
            "dnd_enabled": settings.dndEnabled,
            "call_forward_number": settings.callForwardNumber ?? "",
            "cf_busy_number": settings.cfBusyNumber ?? "",
            "cf_noanswer_number": settings.cfNoAnswerNumber ?? "",
            "cf_noanswer_timeout": settings.cfNoAnswerTimeout ?? 20
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            throw ApiError.serverError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 500, message: L("Update failed"))
        }

        let res = try JSONDecoder().decode(FeaturesResponse.self, from: data)
        return res.success
    }

    public func getAgentStatus(baseUrl: String, token: String) async throws -> AgentStatusResponse {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/api/mobile/agent.php") else {
            throw ApiError.invalidUrl
        }
        var request = makeRequest(url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            throw ApiError.serverError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 500, message: L("Could not get agent status"))
        }
        return try JSONDecoder().decode(AgentStatusResponse.self, from: data)
    }

    public func postAgentAction(
        baseUrl: String,
        token: String,
        action: String,
        reason: String? = nil,
        queueName: String? = nil,
        login: Bool? = nil
    ) async throws -> AgentStatusResponse {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/api/mobile/agent.php") else {
            throw ApiError.invalidUrl
        }
        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        var body: [String: Any] = ["action": action]
        if let reason = reason, !reason.isEmpty { body["reason"] = reason }
        if let queueName = queueName, !queueName.isEmpty { body["queue_name"] = queueName }
        if let login = login { body["login"] = login }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let res = try JSONDecoder().decode(AgentStatusResponse.self, from: data)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode), res.success else {
            throw ApiError.custom(res.error ?? L("Agent action failed"))
        }
        return res
    }

    // MARK: - Chat APIs

    public func getChatConversations(baseUrl: String, token: String) async throws -> [ChatConversation] {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/chat/api/conversations") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            throw ApiError.serverError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 500, message: L("Could not get chats"))
        }

        let res = try JSONDecoder().decode(ChatConversationsResponse.self, from: data)
        return res.conversations ?? []
    }

    public func getChatMessages(baseUrl: String, token: String, convId: Int, limit: Int = 50, beforeId: Int64 = 0) async throws -> [ChatMessage] {
        let base = cleanUrl(baseUrl)
        var queryItems = [
            URLQueryItem(name: "conversation_id", value: "\(convId)"),
            URLQueryItem(name: "limit", value: "\(limit)")
        ]
        if beforeId > 0 {
            queryItems.append(URLQueryItem(name: "before_id", value: "\(beforeId)"))
        }
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/chat/api/messages", queryItems: queryItems) else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            throw ApiError.serverError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 500, message: L("Could not get messages"))
        }

        let res = try JSONDecoder().decode(ChatMessagesResponse.self, from: data)
        return res.messages ?? []
    }

    public func createDirectChat(baseUrl: String, token: String, targetExt: String) async throws -> ChatConversation {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/chat/api/conversations/direct") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        // The server (chat/handlers.go) expects "target_extension"; the old
        // addresses and the "target_ext" field returned 404/400.
        let body = ["target_extension": targetExt]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            throw ApiError.serverError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 500, message: L("Could not create the chat"))
        }

        let res = try JSONDecoder().decode(DirectChatResponse.self, from: data)
        if let conv = res.conversation {
            return conv
        }
        throw ApiError.custom(res.error ?? L("Could not open the direct chat"))
    }

    internal static func sanitizeMultipartFileName(_ raw: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\0", with: "")
            .replacingOccurrences(of: "\"", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "file" : String(cleaned.prefix(180))
    }

    internal static func sanitizeMultipartMimeType(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let ok = trimmed.range(of: #"^[A-Za-z0-9.+_-]+/[A-Za-z0-9.+_-]+$"#, options: .regularExpression) != nil
        return ok ? trimmed : "application/octet-stream"
    }

    public func uploadChatFile(baseUrl: String, token: String, fileData: Data, fileName: String, mimeType: String) async throws -> ChatUploadResponse {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/chat/api/upload") else {
            throw ApiError.invalidUrl
        }

        let boundary = "Boundary-\(UUID().uuidString)"
        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let safeFileName = Self.sanitizeMultipartFileName(fileName)
        let safeMimeType = Self.sanitizeMultipartMimeType(mimeType)
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeFileName)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: \(safeMimeType)\r\n\r\n".data(using: .utf8)!)
        body.append(fileData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        let res = try? JSONDecoder().decode(ChatUploadResponse.self, from: data)
        guard (200...299).contains(status), let res = res, res.success else {
            throw ApiError.custom(res?.error ?? L("Could not upload the file (HTTP %@)", "\(status)"))
        }
        return res
    }

    public func createGroupChat(baseUrl: String, token: String, title: String, members: [String], description: String = "") async throws -> ChatConversation {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/chat/api/conversations/group") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        let body: [String: Any] = [
            "title": title,
            "description": description,
            "members": members
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            throw ApiError.serverError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 500, message: L("Could not create the group"))
        }

        let res = try JSONDecoder().decode(GroupChatResponse.self, from: data)
        if let conv = res.conversation {
            return conv
        }
        throw ApiError.custom(res.error ?? L("Could not create the group chat"))
    }

    public func getGroupDetails(baseUrl: String, token: String, convId: Int) async throws -> ChatConversation {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(
            baseUrl: baseUrl,
            path: "/chat/api/conversations/group",
            queryItems: [URLQueryItem(name: "conversation_id", value: "\(convId)")]
        ) else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        let res = try? JSONDecoder().decode(GroupChatResponse.self, from: data)
        guard (200...299).contains(status), let res = res, res.success, let conv = res.conversation else {
            throw ApiError.custom(res?.error ?? L("Could not get group details (HTTP %@)", "\(status)"))
        }
        return conv
    }

    public func updateGroupInfo(baseUrl: String, token: String, convId: Int, title: String, description: String = "") async throws -> ChatConversation {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/chat/api/conversations/group/update") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "conversation_id": convId,
            "title": title,
            "description": description
        ])

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        let res = try? JSONDecoder().decode(GroupChatResponse.self, from: data)
        guard (200...299).contains(status), let res = res, res.success, let conv = res.conversation else {
            throw ApiError.custom(res?.error ?? L("Could not update the group (HTTP %@)", "\(status)"))
        }
        return conv
    }

    public func addGroupMembers(baseUrl: String, token: String, convId: Int, extensions: [String]) async throws -> [String] {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/chat/api/conversations/group/members/add") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "conversation_id": convId,
            "extensions": extensions
        ])

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        let res = try? JSONDecoder().decode(GroupMembersAddedResponse.self, from: data)
        guard (200...299).contains(status), let res = res, res.success else {
            throw ApiError.custom(res?.error ?? L("Could not add members (HTTP %@)", "\(status)"))
        }
        return res.added ?? []
    }

    public func removeGroupMember(baseUrl: String, token: String, convId: Int, extensionNumber: String) async throws -> Bool {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/chat/api/conversations/group/members/remove") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "conversation_id": convId,
            "extension": extensionNumber
        ])

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        let res = try? JSONDecoder().decode(GenericActionResponse.self, from: data)
        guard (200...299).contains(status), let res = res, res.success else {
            throw ApiError.custom(res?.error ?? L("Could not remove the member (HTTP %@)", "\(status)"))
        }
        return true
    }

    public func updateGroupMemberRole(baseUrl: String, token: String, convId: Int, extensionNumber: String, role: String) async throws -> Bool {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/chat/api/conversations/group/members/role") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "conversation_id": convId,
            "extension": extensionNumber,
            "role": role
        ])

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        let res = try? JSONDecoder().decode(GenericActionResponse.self, from: data)
        guard (200...299).contains(status), let res = res, res.success else {
            throw ApiError.custom(res?.error ?? L("Could not change the role (HTTP %@)", "\(status)"))
        }
        return true
    }

    public func deleteGroup(baseUrl: String, token: String, convId: Int) async throws -> Bool {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/chat/api/conversations/group/delete") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["conversation_id": convId])

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        let res = try? JSONDecoder().decode(GenericActionResponse.self, from: data)
        guard (200...299).contains(status), let res = res, res.success else {
            throw ApiError.custom(res?.error ?? L("Could not delete the group (HTTP %@)", "\(status)"))
        }
        return true
    }

    public func leaveGroup(baseUrl: String, token: String, convId: Int) async throws -> Bool {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/chat/api/conversations/group/leave") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        let body = ["conversation_id": convId]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            throw ApiError.serverError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 500, message: L("Could not leave the group"))
        }

        let res = try JSONDecoder().decode(GenericActionResponse.self, from: data)
        return res.success
    }

    // MARK: - Removing calls from the history

    /// Hides calls from the user's own call history; nil clears all of it.
    /// The call records on the server are kept.
    public func hideCalls(baseUrl: String, token: String, callKeys: [String]?) async throws {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/api/mobile/call_history.php") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        var body: [String: Any] = ["action": "clear"]
        if let keys = callKeys {
            body = ["action": "hide", "call_keys": keys]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (_, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        guard (200...299).contains(status) else {
            throw ApiError.serverError(statusCode: status, message: L("Could not update the call history"))
        }
    }

    // MARK: - Chat over REST (notification reply, deleting)

    /// Sends a text message and returns its id (0 when the server did not say).
    public func sendChatText(baseUrl: String, token: String, convId: Int, text: String) async throws -> Int64 {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/chat/api/messages") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        let body: [String: Any] = ["conversation_id": convId, "msg_type": "text", "message": text]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200...299).contains(status), json?["success"] as? Bool == true else {
            let serverMsg = (json?["error"] as? String) ?? ""
            throw ApiError.serverError(statusCode: status, message: serverMsg.isEmpty ? L("Could not send the message") : serverMsg)
        }
        let saved = json?["message"] as? [String: Any]
        return (saved?["id"] as? NSNumber)?.int64Value ?? 0
    }

    public func sendChatAttachment(
        baseUrl: String,
        token: String,
        convId: Int,
        msgType: String,
        message: String,
        attachmentUrl: String,
        fileName: String,
        fileSize: Int64,
        mimeType: String
    ) async throws -> Int64 {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/chat/api/messages") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        let body: [String: Any] = [
            "conversation_id": convId,
            "msg_type": msgType,
            "message": message,
            "attachment_url": attachmentUrl,
            "file_name": fileName,
            "file_size": fileSize,
            "mime_type": mimeType
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200...299).contains(status), json?["success"] as? Bool == true else {
            let serverMsg = (json?["error"] as? String) ?? ""
            throw ApiError.serverError(statusCode: status, message: serverMsg.isEmpty ? L("Could not send the message") : serverMsg)
        }
        let saved = json?["message"] as? [String: Any]
        return (saved?["id"] as? NSNumber)?.int64Value ?? 0
    }

    /// Marks a conversation read up to lastMessageId.
    public func markChatRead(baseUrl: String, token: String, convId: Int, lastMessageId: Int64) async throws {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/chat/api/read") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        let body: [String: Any] = ["conversation_id": convId, "last_message_id": lastMessageId]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (_, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        guard (200...299).contains(status) else {
            throw ApiError.serverError(statusCode: status, message: L("Update failed"))
        }
    }

    /// Deletes the user's own message for everyone in the chat. Already
    /// deleted (409) counts as done.
    public func deleteChatMessage(baseUrl: String, token: String, messageId: Int64) async throws {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/chat/api/messages/delete") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        let body: [String: Any] = ["message_id": messageId]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (_, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        if (200...299).contains(status) || status == 409 {
            return
        }
        if status == 403 {
            throw ApiError.custom(L("This message can no longer be deleted."))
        }
        throw ApiError.custom(L("Could not delete the message (HTTP %@)", "\(status)"))
    }

    /// Starts or joins a group chat voice/video conference call (POST /chat/api/conversations/call).
    public func startOrJoinChatCall(
        baseUrl: String,
        token: String,
        conversationId: Int,
        video: Bool = false,
        joinCallId: Int64? = nil
    ) async throws -> ChatCallResponse {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/chat/api/conversations/call") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        var body: [String: Any] = ["conversation_id": conversationId]
        if let callId = joinCallId, callId > 0 {
            body["action"] = "join"
            body["call_id"] = callId
        } else {
            body["action"] = "start"
            body["video"] = video
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        let decoded = try? JSONDecoder().decode(ChatCallResponse.self, from: data)
        if (200...299).contains(status),
           let res = decoded,
           res.success != false,
           let dial = res.call?.dial, !dial.isEmpty {
            return res
        }
        let msg = decoded?.error ?? L("Could not start group call (HTTP %@)", "\(status)")
        throw ApiError.custom(msg)
    }

    // MARK: - Session refresh & push registration

    /// Exchanges a stored bearer token for a fresh sign-in package (new token,
    /// SIP and TURN credentials). Used to restore the session at launch.
    public func refreshSession(baseUrl: String, token: String) async throws -> LoginResponse {
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/api/mobile/refresh.php") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        guard (200...299).contains(status) else {
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw ApiError.serverError(statusCode: status, message: (json?["error"] as? String) ?? "")
        }
        let res = try JSONDecoder().decode(LoginResponse.self, from: data)
        if !res.success {
            throw ApiError.custom(res.error ?? L("Sign-in failed"))
        }
        return res
    }

    /// Registers this iPhone for push: the APNs token (chat, test) and the
    /// PushKit VoIP token (incoming calls). Same endpoint as Android's FCM token.
    public func registerPushDevice(baseUrl: String, token: String, deviceId: String, apnsToken: String?,
                                   voipToken: String?, deviceName: String, appVersion: String, clearVoipToken: Bool = false) async throws {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/api/mobile/fcm_token.php") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        var body: [String: Any] = [
            "device_id": deviceId,
            "device_name": deviceName,
            "platform": "ios",
            "push_type": "apns",
            "app_version": appVersion,
            "fcm_token": apnsToken ?? ""
        ]
        if let voip = voipToken {
            body["voip_token"] = voip
        } else if clearVoipToken {
            body["voip_token"] = ""
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (_, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        guard (200...299).contains(status) else {
            throw ApiError.serverError(statusCode: status, message: "")
        }
    }

    /// Stops pushes to this iPhone (sign-out).
    public func unregisterPushDevice(baseUrl: String, token: String, deviceId: String) async throws {
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/api/mobile/fcm_token.php") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["device_id": deviceId])

        _ = try await session.data(for: request)
    }

    // MARK: - External Inbox APIs (WhatsApp, Telegram, Messenger, SMS, ...)

    public func getExternalInbox(
        baseUrl: String,
        token: String,
        channel: String? = nil
    ) async throws -> ExternalInboxListResponse {
        let base = cleanUrl(baseUrl)
        var queryItems = [URLQueryItem(name: "op", value: "list")]
        if let ch = channel, !ch.isEmpty, ch != "all" {
            queryItems.append(URLQueryItem(name: "channel", value: ch))
        }
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/api/mobile/external_inbox.php", queryItems: queryItems) else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 500
        let decoded = try? JSONDecoder().decode(ExternalInboxListResponse.self, from: data)
        guard (200...299).contains(statusCode), let res = decoded, res.success else {
            throw ApiError.custom(decoded?.error ?? L("Could not load external chats"))
        }
        return res
    }

    public func getExternalThread(
        baseUrl: String,
        token: String,
        channel: String,
        threadId: String,
        before: String? = nil
    ) async throws -> ExternalThreadResponse {
        let base = cleanUrl(baseUrl)
        var queryItems = [
            URLQueryItem(name: "op", value: "thread"),
            URLQueryItem(name: "channel", value: channel),
            URLQueryItem(name: "thread_id", value: threadId)
        ]
        if let before = before, !before.isEmpty {
            queryItems.append(URLQueryItem(name: "before", value: before))
        }
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/api/mobile/external_inbox.php", queryItems: queryItems) else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 500
        let decoded = try? JSONDecoder().decode(ExternalThreadResponse.self, from: data)
        guard (200...299).contains(statusCode), let res = decoded, res.success else {
            throw ApiError.custom(decoded?.error ?? L("Could not get messages"))
        }
        return res
    }

    public func getExternalTemplates(
        baseUrl: String,
        token: String,
        channel: String,
        accountId: String
    ) async throws -> [ExternalTemplate] {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(
            baseUrl: baseUrl,
            path: "/api/mobile/external_inbox.php",
            queryItems: [
                URLQueryItem(name: "op", value: "templates"),
                URLQueryItem(name: "channel", value: channel),
                URLQueryItem(name: "account_id", value: accountId)
            ]
        ) else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 500
        let decoded = try? JSONDecoder().decode(ExternalTemplatesResponse.self, from: data)
        guard (200...299).contains(statusCode), let res = decoded, res.success else {
            throw ApiError.custom(decoded?.error ?? L("No templates available"))
        }
        return res.templates ?? []
    }

    public func downloadExternalAttachment(
        baseUrl: String,
        token: String,
        channel: String,
        mediaId: String
    ) async throws -> ExternalAttachmentData {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(
            baseUrl: baseUrl,
            path: "/api/mobile/external_inbox.php",
            queryItems: [
                URLQueryItem(name: "op", value: "attachment"),
                URLQueryItem(name: "channel", value: channel),
                URLQueryItem(name: "media_id", value: mediaId)
            ]
        ) else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let httpResponse = response as? HTTPURLResponse
        let statusCode = httpResponse?.statusCode ?? 500
        guard (200...299).contains(statusCode), !data.isEmpty else {
            let errObj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let errMsg = (errObj?["error"] as? String) ?? L("Could not download attachment")
            throw ApiError.custom(errMsg)
        }

        let rawContentType = httpResponse?.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
        let mimeType = rawContentType.split(separator: ";").first.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? "application/octet-stream"

        var fileName = "attachment"
        if let disp = httpResponse?.value(forHTTPHeaderField: "Content-Disposition"),
           let range = disp.range(of: #"filename="?([^";\r\n]+)"?"#, options: .regularExpression) {
            let matched = String(disp[range])
            let stripped = matched
                .replacingOccurrences(of: "filename=", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            let sanitized = Self.sanitizeMultipartFileName(stripped).replacingOccurrences(of: "/", with: "_")
            if !sanitized.isEmpty {
                fileName = sanitized
            }
        }
        return ExternalAttachmentData(data: data, mimeType: mimeType, fileName: fileName)
    }

    public func sendExternalMessage(
        baseUrl: String,
        token: String,
        channel: String,
        threadId: String,
        requestId: String,
        text: String = "",
        accountId: String? = nil,
        peer: String? = nil,
        template: String? = nil,
        language: String? = nil,
        variables: [String] = [],
        fileData: Data? = nil,
        fileName: String? = nil,
        mimeType: String? = nil
    ) async throws -> ExternalActionResponse {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/api/mobile/external_inbox.php") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        if let fileData = fileData {
            let boundary = "Boundary-\(UUID().uuidString)"
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            var payload = Data()
            func appendField(_ name: String, _ value: String) {
                payload.append("--\(boundary)\r\n".data(using: .utf8)!)
                payload.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
                payload.append("\(value)\r\n".data(using: .utf8)!)
            }
            appendField("op", "send")
            appendField("channel", channel)
            appendField("thread_id", threadId)
            appendField("request_id", requestId)
            appendField("text", text)
            if let aid = accountId, !aid.isEmpty { appendField("account_id", aid) }
            if let p = peer, !p.isEmpty { appendField("peer", p) }

            let safeFileName = Self.sanitizeMultipartFileName(fileName ?? "file")
            let safeMimeType = Self.sanitizeMultipartMimeType(mimeType ?? "application/octet-stream")
            payload.append("--\(boundary)\r\n".data(using: .utf8)!)
            payload.append("Content-Disposition: form-data; name=\"attachment\"; filename=\"\(safeFileName)\"\r\n".data(using: .utf8)!)
            payload.append("Content-Type: \(safeMimeType)\r\n\r\n".data(using: .utf8)!)
            payload.append(fileData)
            payload.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
            request.httpBody = payload
        } else {
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            var jsonBody: [String: Any] = [
                "op": "send",
                "channel": channel,
                "thread_id": threadId,
                "request_id": requestId,
                "text": text
            ]
            if let aid = accountId, !aid.isEmpty { jsonBody["account_id"] = aid }
            if let p = peer, !p.isEmpty { jsonBody["peer"] = p }
            if let tpl = template, !tpl.isEmpty {
                jsonBody["template"] = tpl
                jsonBody["language"] = language ?? ""
                jsonBody["consent"] = "1"
                if !variables.isEmpty {
                    jsonBody["variables"] = variables
                }
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)
        }

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 500
        let decoded = try? JSONDecoder().decode(ExternalActionResponse.self, from: data)
        guard (200...299).contains(statusCode), let res = decoded, res.success else {
            throw ApiError.custom(decoded?.error ?? L("Could not send the message"))
        }
        return res
    }

    public func externalThreadAction(
        baseUrl: String,
        token: String,
        channel: String,
        threadId: String,
        action: String,
        targetUserId: Int = 0,
        note: String = ""
    ) async throws -> ExternalActionResponse {
        let base = cleanUrl(baseUrl)
        guard let url = httpsEndpoint(baseUrl: baseUrl, path: "/api/mobile/external_inbox.php") else {
            throw ApiError.invalidUrl
        }

        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        var jsonBody: [String: Any] = [
            "op": "action",
            "channel": channel,
            "thread_id": threadId,
            "action": action
        ]
        if targetUserId > 0 {
            jsonBody["target"] = targetUserId
        }
        if !note.isEmpty {
            jsonBody["note"] = note
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)

        let (data, response) = try await performAuthenticated(request, baseUrl: base, token: token)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 500
        let decoded = try? JSONDecoder().decode(ExternalActionResponse.self, from: data)
        guard (200...299).contains(statusCode), let res = decoded, res.success else {
            throw ApiError.custom(decoded?.error ?? L("Update failed"))
        }
        return res
    }
}
