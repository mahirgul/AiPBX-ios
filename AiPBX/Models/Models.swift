import Foundation

// MARK: - Server & Auth Models

public struct ServerInfo: Codable {
    public let success: Bool
    public let service: String?
    public let version: String?
    public let siteTitle: String?
    public let brandTitle: String?
    public let brandSub: String?
    public let serverTime: Int64?

    enum CodingKeys: String, CodingKey {
        case success
        case service
        case version
        case siteTitle = "site_title"
        case brandTitle = "brand_title"
        case brandSub = "brand_sub"
        case serverTime = "server_time"
    }
}

public struct PushConfig: Codable {
    public let enabled: Bool?
    public let provider: String?
    public let fcmProjectId: String?
    public let fcmAppId: String?
    public let fcmApiKey: String?
    public let fcmSenderId: String?

    enum CodingKeys: String, CodingKey {
        case enabled
        case provider
        case fcmProjectId = "fcm_project_id"
        case fcmAppId = "fcm_app_id"
        case fcmApiKey = "fcm_api_key"
        case fcmSenderId = "fcm_sender_id"
    }
}

public struct LoginResponse: Codable {
    public let success: Bool
    public let error: String?
    public let token: String?
    public let user: UserProfile?
    public let sip: SipCredentials?
    public let pushConfig: PushConfig?
    /// Two-step verification is on for the account: a 6-digit code is needed with the password.
    public let otpRequired: Bool?

    enum CodingKeys: String, CodingKey {
        case success
        case error
        case token
        case user
        case sip
        case pushConfig = "push_config"
        case otpRequired = "otp_required"
    }
}

public struct UserProfile: Codable, Equatable {
    public let id: Int
    public let username: String
    public let fullName: String?
    public let extensionNumber: String
    public let role: String?

    public var displayName: String {
        if let fn = fullName, !fn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return fn
        }
        return username
    }

    enum CodingKeys: String, CodingKey {
        case id
        case username
        case fullName = "full_name"
        case extensionNumber = "extension"
        case role
    }
}

public struct SipCredentials: Codable {
    public let extensionNumber: String
    public let sipUsername: String
    public let sipPassword: String
    public let domain: String
    public let wsUrl: String
    public let turn: TurnConfig?

    enum CodingKeys: String, CodingKey {
        case extensionNumber = "extension"
        case sipUsername = "sip_username"
        case sipPassword = "sip_password"
        case domain
        case wsUrl = "ws_url"
        case turn
    }
}

public struct TurnConfig: Codable {
    public let username: String?
    public let credential: String?
    public let urls: [String]?
}

// MARK: - Enums

public enum ConnectionStatus: String, Codable {
    case disconnected = "DISCONNECTED"
    case connecting = "CONNECTING"
    case connected = "CONNECTED"

    public var localizedText: String {
        switch self {
        case .disconnected: return L("Not Connected")
        case .connecting: return L("Connecting...")
        case .connected: return L("Connected")
        }
    }
}

public enum CallStatus: String, Codable {
    case idle = "IDLE"
    case connecting = "CONNECTING"
    case ringingOutgoing = "RINGING_OUTGOING"
    case ringingIncoming = "RINGING_INCOMING"
    case active = "ACTIVE"
    case onHold = "ON_HOLD"
    case ended = "ENDED"

    public var localizedText: String {
        switch self {
        case .idle: return L("Ready")
        case .connecting: return L("Calling...")
        case .ringingOutgoing: return L("Ringing...")
        case .ringingIncoming: return L("Incoming Call...")
        case .active: return L("In Call")
        case .onHold: return L("On hold")
        case .ended: return L("Call Ended")
        }
    }
}

// MARK: - Voicemail Models

public struct VoicemailMessage: Codable, Identifiable, Equatable {
    public var id: String
    public var isNew: Bool
    public let callerName: String?
    public let callerNumber: String?
    public let time: String?
    public let duration: Int
    public let hasAudio: Bool
    public let summary: String?
    public let transcript: String?

    enum CodingKeys: String, CodingKey {
        case id
        case isNew = "new"
        case callerName = "caller_name"
        case callerNumber = "caller_number"
        case time
        case duration
        case hasAudio = "has_audio"
        case summary
        case transcript
    }
}

public struct VoicemailResponse: Codable {
    public let success: Bool
    public let messages: [VoicemailMessage]?
    public let newCount: Int?
    public let id: String?
    public let error: String?

    enum CodingKeys: String, CodingKey {
        case success
        case messages
        case newCount = "new_count"
        case id
        case error
    }
}

// MARK: - Call History Models

public struct CallHistoryResponse: Codable {
    public let success: Bool
    public let extensionNumber: String?
    public let filter: String?
    public let totalReturned: Int?
    public let stats: CallStats?
    public let calls: [CallRecord]?

    enum CodingKeys: String, CodingKey {
        case success
        case extensionNumber = "extension"
        case filter
        case totalReturned = "total_returned"
        case stats
        case calls
    }
}

public struct CallStats: Codable {
    public let totalCalls: Int?
    public let incomingCalls: Int?
    public let outgoingCalls: Int?
    public let missedCalls: Int?
    public let totalBillsec: Int?

    enum CodingKeys: String, CodingKey {
        case totalCalls = "total_calls"
        case incomingCalls = "incoming_calls"
        case outgoingCalls = "outgoing_calls"
        case missedCalls = "missed_calls"
        case totalBillsec = "total_billsec"
    }
}

public struct CallRecord: Codable, Identifiable, Equatable {
    public let id: Int64
    public let calldate: String
    public let direction: String // "in", "out", "missed"
    public let party: String
    public let partyName: String?
    public let duration: Int
    public let billsec: Int
    public let disposition: String?
    public let channel: String?
    /// Identifies the call for hiding it from the user's own history; older
    /// servers do not send it, then calls cannot be removed.
    public let callKey: String?

    public var formattedDuration: String {
        let minutes = billsec / 60
        let seconds = billsec % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    public var effectiveName: String {
        if let name = partyName, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        return party
    }

    enum CodingKeys: String, CodingKey {
        case id
        case calldate
        case direction
        case party
        case partyName = "party_name"
        case duration
        case billsec
        case disposition
        case channel
        case callKey = "call_key"
    }
}

// MARK: - Contacts Models

public struct ContactsResponse: Codable {
    public let success: Bool
    public let total: Int?
    public let contacts: [ContactItem]?
}

public struct ContactItem: Codable, Identifiable, Hashable {
    public var id: String { "\(name)_\(extensionNumber)" }
    public let extensionNumber: String
    public let name: String
    public let role: String?
    /// Role in the app's language (built-in roles) or as named by the admin.
    public let roleName: String?
    public var status: String // "online", "busy", "offline"
    public let sipStatus: String?
    public let webrtcStatus: String?
    public let mobWebrtcStatus: String?

    public init(
        extensionNumber: String,
        name: String,
        role: String? = nil,
        roleName: String? = nil,
        status: String = "offline",
        sipStatus: String? = nil,
        webrtcStatus: String? = nil,
        mobWebrtcStatus: String? = nil
    ) {
        self.extensionNumber = extensionNumber
        self.name = name
        self.role = role
        self.roleName = roleName
        self.status = status
        self.sipStatus = sipStatus
        self.webrtcStatus = webrtcStatus
        self.mobWebrtcStatus = mobWebrtcStatus
    }

    public var isOnline: Bool {
        return status.lowercased() == "online" ||
               status.lowercased() == "busy" ||
               (sipStatus?.lowercased() == "ok") ||
               (webrtcStatus?.lowercased() == "ok") ||
               (mobWebrtcStatus?.lowercased() == "ok")
    }

    enum CodingKeys: String, CodingKey {
        case extensionNumber = "extension"
        case name
        case role
        case roleName = "role_name"
        case status
        case sipStatus = "sip_status"
        case webrtcStatus = "webrtc_status"
        case mobWebrtcStatus = "mob_webrtc_status"
    }
}

// MARK: - Features / Settings Models

public struct FeaturesResponse: Codable {
    public let success: Bool
    public let message: String?
    public let features: FeatureSettings?
}

public struct VideoSettings: Codable, Equatable {
    public let enabled: Bool
    public let resolution: String?
    public let fps: Int?
}

public struct AgentQueueItem: Codable, Identifiable {
    public let id: Int
    public let queueName: String
    public let title: String
    public let assigned: Bool
    public let isStatic: Bool
    public let inQueue: Bool
    public let isPaused: Bool
    public let deviceOffline: Bool
    public let waitingCount: Int?

    enum CodingKeys: String, CodingKey {
        case id
        case queueName = "queue_name"
        case title
        case assigned
        case isStatic = "is_static"
        case inQueue = "in_queue"
        case isPaused = "is_paused"
        case deviceOffline = "device_offline"
        case waitingCount = "waiting_count"
    }
}

public struct AgentStatusResponse: Codable {
    public let success: Bool
    public let canOperate: Bool
    public let agentExtension: String
    public let isLoggedIn: Bool
    public let isPaused: Bool
    public let pauseReason: String?
    public let pauseDuration: Int
    public let queues: [AgentQueueItem]
    public let reasons: [String]
    public let reasonIcons: [String: String]?
    public let message: String?
    public let error: String?

    enum CodingKeys: String, CodingKey {
        case success
        case canOperate = "can_operate"
        case agentExtension = "agent_extension"
        case isLoggedIn = "is_logged_in"
        case isPaused = "is_paused"
        case pauseReason = "pause_reason"
        case pauseDuration = "pause_duration"
        case queues
        case reasons
        case reasonIcons = "reason_icons"
        case message
        case error
    }
}

public struct FeatureSettings: Codable {
    public let extensionNumber: String
    public var dndEnabled: Bool
    public var callForwardNumber: String?
    public var cfBusyNumber: String?
    public var cfNoAnswerNumber: String?
    public var cfNoAnswerTimeout: Int?
    public var allowedPhoneMode: String?
    public var video: VideoSettings?
    public var chatCalls: Bool?
    public var chatDeleteWindowMinutes: Int?
    public var externalChannels: [ExternalChannelInfo]?

    enum CodingKeys: String, CodingKey {
        case extensionNumber = "extension"
        case dndEnabled = "dnd_enabled"
        case callForwardNumber = "call_forward_number"
        case cfBusyNumber = "cf_busy_number"
        case cfNoAnswerNumber = "cf_noanswer_number"
        case cfNoAnswerTimeout = "cf_noanswer_timeout"
        case allowedPhoneMode = "allowed_phone_mode"
        case video
        case chatCalls = "chat_calls"
        case chatDeleteWindowMinutes = "chat_delete_window_minutes"
        case externalChannels = "external_channels"
    }
}

// MARK: - External Inbox Models (WhatsApp, Telegram, Messenger, SMS, ...)

private func decodeFlexibleString<K: CodingKey>(
    from container: KeyedDecodingContainer<K>,
    forKey key: K
) -> String? {
    if let str = try? container.decodeIfPresent(String.self, forKey: key) {
        return str
    }
    if let intVal = try? container.decodeIfPresent(Int64.self, forKey: key) {
        return String(intVal)
    }
    return nil
}

public struct ExternalChannelAccount: Codable, Identifiable, Hashable {
    public let id: String
    public let label: String
    public let address: String

    public init(id: String, label: String, address: String = "") {
        self.id = id
        self.label = label
        self.address = address
    }

    enum CodingKeys: String, CodingKey {
        case id
        case label
        case address
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = decodeFlexibleString(from: c, forKey: .id) ?? ""
        self.label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? ""
        self.address = (try? c.decodeIfPresent(String.self, forKey: .address)) ?? ""
    }
}

public struct ExternalChannelInfo: Codable, Identifiable, Hashable {
    public var id: String { slug }
    public let slug: String
    public let label: String
    public let icon: String
    public let color: String
    public let capabilities: [String]
    public let accounts: [ExternalChannelAccount]

    public func supports(_ capability: String) -> Bool {
        capabilities.contains(capability)
    }

    public init(
        slug: String,
        label: String,
        icon: String = "chat",
        color: String = "#2563EB",
        capabilities: [String] = [],
        accounts: [ExternalChannelAccount] = []
    ) {
        self.slug = slug
        self.label = label
        self.icon = icon
        self.color = color
        self.capabilities = capabilities
        self.accounts = accounts
    }

    enum CodingKeys: String, CodingKey {
        case slug
        case label
        case icon
        case color
        case capabilities
        case accounts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.slug = (try? c.decode(String.self, forKey: .slug)) ?? ""
        self.label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? slug
        self.icon = (try? c.decodeIfPresent(String.self, forKey: .icon)) ?? "chat"
        self.color = (try? c.decodeIfPresent(String.self, forKey: .color)) ?? "#2563EB"
        self.capabilities = (try? c.decodeIfPresent([String].self, forKey: .capabilities)) ?? []
        self.accounts = (try? c.decodeIfPresent([ExternalChannelAccount].self, forKey: .accounts)) ?? []
    }
}

public struct ExternalAgent: Codable, Identifiable, Hashable {
    public let id: Int
    public let name: String

    public init(id: Int, name: String) {
        self.id = id
        self.name = name
    }
}

public struct ExternalThread: Codable, Identifiable, Hashable {
    public var id: String { "\(channel):\(threadId)" }
    public let channel: String
    public let channelLabel: String
    public let channelIcon: String
    public let channelColor: String
    public let threadId: String
    public let accountId: String
    public let accountLabel: String
    public let peerId: String
    public let peerName: String
    public let status: String
    public let assignedUserId: Int?
    public let lastMessageAt: String
    public let lastPreview: String
    public let unreadCount: Int
    public let windowOpen: Bool
    public let agents: [ExternalAgent]

    public var displayPeerName: String {
        let trimmed = peerName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? peerId : trimmed
    }

    public var assignedAgentName: String? {
        guard let uid = assignedUserId else { return nil }
        return agents.first(where: { $0.id == uid })?.name
    }

    public init(
        channel: String,
        channelLabel: String = "",
        channelIcon: String = "chat",
        channelColor: String = "#2563EB",
        threadId: String,
        accountId: String = "",
        accountLabel: String = "",
        peerId: String,
        peerName: String = "",
        status: String = "assigned",
        assignedUserId: Int? = nil,
        lastMessageAt: String = "",
        lastPreview: String = "",
        unreadCount: Int = 0,
        windowOpen: Bool = true,
        agents: [ExternalAgent] = []
    ) {
        self.channel = channel
        self.channelLabel = channelLabel
        self.channelIcon = channelIcon
        self.channelColor = channelColor
        self.threadId = threadId
        self.accountId = accountId
        self.accountLabel = accountLabel
        self.peerId = peerId
        self.peerName = peerName
        self.status = status
        self.assignedUserId = assignedUserId
        self.lastMessageAt = lastMessageAt
        self.lastPreview = lastPreview
        self.unreadCount = unreadCount
        self.windowOpen = windowOpen
        self.agents = agents
    }

    enum CodingKeys: String, CodingKey {
        case channel
        case channelLabel = "channel_label"
        case channelIcon = "channel_icon"
        case channelColor = "channel_color"
        case threadId = "thread_id"
        case accountId = "account_id"
        case accountLabel = "account_label"
        case peerId = "peer_id"
        case peerName = "peer_name"
        case status
        case assignedUserId = "assigned_user_id"
        case lastMessageAt = "last_message_at"
        case lastPreview = "last_preview"
        case unreadCount = "unread_count"
        case windowOpen = "window_open"
        case agents
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.channel = (try? c.decodeIfPresent(String.self, forKey: .channel)) ?? ""
        self.channelLabel = (try? c.decodeIfPresent(String.self, forKey: .channelLabel)) ?? ""
        self.channelIcon = (try? c.decodeIfPresent(String.self, forKey: .channelIcon)) ?? "chat"
        self.channelColor = (try? c.decodeIfPresent(String.self, forKey: .channelColor)) ?? "#2563EB"
        self.threadId = decodeFlexibleString(from: c, forKey: .threadId) ?? ""
        self.accountId = decodeFlexibleString(from: c, forKey: .accountId) ?? ""
        self.accountLabel = (try? c.decodeIfPresent(String.self, forKey: .accountLabel)) ?? ""
        self.peerId = decodeFlexibleString(from: c, forKey: .peerId) ?? ""
        self.peerName = (try? c.decodeIfPresent(String.self, forKey: .peerName)) ?? ""
        self.status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? "assigned"
        self.assignedUserId = try? c.decodeIfPresent(Int.self, forKey: .assignedUserId)
        self.lastMessageAt = (try? c.decodeIfPresent(String.self, forKey: .lastMessageAt)) ?? ""
        self.lastPreview = (try? c.decodeIfPresent(String.self, forKey: .lastPreview)) ?? ""
        self.unreadCount = (try? c.decodeIfPresent(Int.self, forKey: .unreadCount)) ?? 0
        self.windowOpen = (try? c.decodeIfPresent(Bool.self, forKey: .windowOpen)) ?? true
        self.agents = (try? c.decodeIfPresent([ExternalAgent].self, forKey: .agents)) ?? []
    }
}

public struct ExternalMessage: Codable, Identifiable, Hashable {
    public let id: String
    public let direction: String
    public let sender: String
    public let msgType: String
    public let body: String
    public let filename: String
    public let hasMedia: Bool
    public let mediaId: String
    public let status: String
    public let errorDetail: String
    public let createdAt: String

    public var isOutgoing: Bool {
        direction.lowercased() == "out"
    }

    public init(
        id: String,
        direction: String = "in",
        sender: String = "",
        msgType: String = "text",
        body: String = "",
        filename: String = "",
        hasMedia: Bool = false,
        mediaId: String = "",
        status: String = "sent",
        errorDetail: String = "",
        createdAt: String = ""
    ) {
        self.id = id
        self.direction = direction
        self.sender = sender
        self.msgType = msgType
        self.body = body
        self.filename = filename
        self.hasMedia = hasMedia
        self.mediaId = mediaId
        self.status = status
        self.errorDetail = errorDetail
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case direction
        case sender
        case msgType = "msg_type"
        case body
        case filename
        case hasMedia = "has_media"
        case mediaId = "media_id"
        case status
        case errorDetail = "error_detail"
        case createdAt = "created_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = decodeFlexibleString(from: c, forKey: .id) ?? ""
        self.direction = (try? c.decodeIfPresent(String.self, forKey: .direction)) ?? "in"
        self.sender = (try? c.decodeIfPresent(String.self, forKey: .sender)) ?? ""
        self.msgType = (try? c.decodeIfPresent(String.self, forKey: .msgType)) ?? "text"
        self.body = (try? c.decodeIfPresent(String.self, forKey: .body)) ?? ""
        self.filename = (try? c.decodeIfPresent(String.self, forKey: .filename)) ?? ""
        self.hasMedia = (try? c.decodeIfPresent(Bool.self, forKey: .hasMedia)) ?? false
        self.mediaId = decodeFlexibleString(from: c, forKey: .mediaId) ?? ""
        self.status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? "sent"
        self.errorDetail = (try? c.decodeIfPresent(String.self, forKey: .errorDetail)) ?? ""
        self.createdAt = (try? c.decodeIfPresent(String.self, forKey: .createdAt)) ?? ""
    }
}

public struct ExternalEvent: Codable, Identifiable, Hashable {
    public let id: String
    public let eventType: String
    public let actor: String
    public let target: String
    public let note: String
    public let createdAt: String

    public init(
        id: String,
        eventType: String,
        actor: String = "",
        target: String = "",
        note: String = "",
        createdAt: String = ""
    ) {
        self.id = id
        self.eventType = eventType
        self.actor = actor
        self.target = target
        self.note = note
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case eventType = "event_type"
        case actor
        case target
        case note
        case createdAt = "created_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = decodeFlexibleString(from: c, forKey: .id) ?? ""
        self.eventType = (try? c.decodeIfPresent(String.self, forKey: .eventType)) ?? ""
        self.actor = (try? c.decodeIfPresent(String.self, forKey: .actor)) ?? ""
        self.target = (try? c.decodeIfPresent(String.self, forKey: .target)) ?? ""
        self.note = (try? c.decodeIfPresent(String.self, forKey: .note)) ?? ""
        self.createdAt = (try? c.decodeIfPresent(String.self, forKey: .createdAt)) ?? ""
    }
}

public struct ExternalTemplate: Codable, Identifiable, Hashable {
    public var id: String { "\(name)|\(language)" }
    public let name: String
    public let language: String
    public let header: String
    public let body: String

    public init(name: String, language: String = "", header: String = "", body: String = "") {
        self.name = name
        self.language = language
        self.header = header
        self.body = body
    }

    enum CodingKeys: String, CodingKey {
        case name
        case language
        case header
        case body
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        self.language = (try? c.decodeIfPresent(String.self, forKey: .language)) ?? ""
        self.header = (try? c.decodeIfPresent(String.self, forKey: .header)) ?? ""
        self.body = (try? c.decodeIfPresent(String.self, forKey: .body)) ?? ""
    }
}

public struct ExternalInboxListResponse: Codable {
    public let success: Bool
    public let error: String?
    public let channels: [ExternalChannelInfo]?
    public let threads: [ExternalThread]?
    public let totalUnread: Int?

    enum CodingKeys: String, CodingKey {
        case success
        case error
        case channels
        case threads
        case totalUnread = "total_unread"
    }
}

public struct ExternalThreadResponse: Codable {
    public let success: Bool
    public let error: String?
    public let channel: ExternalChannelInfo?
    public let thread: ExternalThread?
    public let messages: [ExternalMessage]?
    public let events: [ExternalEvent]?
}

public struct ExternalTemplatesResponse: Codable {
    public let success: Bool
    public let error: String?
    public let templates: [ExternalTemplate]?
}

public struct ExternalActionResponse: Codable {
    public let success: Bool
    public let error: String?
    public let threadId: String?
    public let unconfirmed: Bool

    enum CodingKeys: String, CodingKey {
        case success
        case error
        case threadId = "thread_id"
        case unconfirmed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.success = (try? c.decodeIfPresent(Bool.self, forKey: .success)) ?? false
        self.error = try? c.decodeIfPresent(String.self, forKey: .error)
        self.threadId = decodeFlexibleString(from: c, forKey: .threadId)
        self.unconfirmed = (try? c.decodeIfPresent(Bool.self, forKey: .unconfirmed)) ?? false
    }
}

public struct ExternalAttachmentData {
    public let data: Data
    public let mimeType: String
    public let fileName: String

    public init(data: Data, mimeType: String, fileName: String) {
        self.data = data
        self.mimeType = mimeType
        self.fileName = fileName
    }
}

// MARK: - Chat & Media Models

public struct ChatConversationsResponse: Codable {
    public let success: Bool
    public let conversations: [ChatConversation]?
}

public struct ChatConversation: Codable, Identifiable, Hashable {
    public let id: Int
    public let type: String // "direct" or "group"
    public let directKey: String?
    public var title: String?
    public var avatarUrl: String?
    public var descriptionText: String?
    public let createdBy: String?
    public var lastMessageText: String?
    public var lastMessageAt: String?
    public var lastSystemEvent: String? = nil
    public var lastSystemMeta: String? = nil
    public var unreadCount: Int
    public let targetExt: String?
    public let targetName: String?
    public var targetOnline: Bool?
    public var memberCount: Int?
    public var onlineCount: Int?
    public var myRole: String?
    public var participants: [ChatParticipant]?

    public var isGroup: Bool {
        return type.lowercased() == "group"
    }

    public var isAppNotice: Bool {
        return (directKey ?? "").hasPrefix("app:")
    }

    public var displayTitle: String {
        if isGroup {
            return title ?? L("Group Chat")
        }
        if let tName = targetName, !tName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return tName
        }
        if let tExt = targetExt, !tExt.isEmpty {
            return tExt
        }
        return title ?? L("Chat")
    }

    public var displayLastMessageText: String? {
        if let event = lastSystemEvent, !event.isEmpty {
            let formatted = ChatSystemEventFormatter.format(
                event: event,
                metaRaw: lastSystemMeta,
                fallback: lastMessageText,
                fallbackActor: nil
            )
            if !formatted.isEmpty {
                return formatted
            }
        }
        return lastMessageText
    }

    enum CodingKeys: String, CodingKey {
        case id
        case type
        case directKey = "direct_key"
        case title
        case avatarUrl = "avatar_url"
        case descriptionText = "description"
        case createdBy = "created_by"
        case lastMessageText = "last_message_text"
        case lastMessageAt = "last_message_at"
        case lastSystemEvent = "last_system_event"
        case lastSystemMeta = "last_system_meta"
        case unreadCount = "unread_count"
        case targetExt = "target_ext"
        case targetName = "target_name"
        case targetOnline = "target_online"
        case memberCount = "member_count"
        case onlineCount = "online_count"
        case myRole = "my_role"
        case participants
    }
}

public struct ChatParticipant: Codable, Identifiable, Hashable {
    public var id: String { "\(conversationId)_\(extensionNumber)" }
    public let conversationId: Int
    public let extensionNumber: String
    public let name: String?
    public var role: String // "admin", "member"
    public let joinedAt: String?
    public var isOnline: Bool?

    public var displayName: String {
        if let n = name, !n.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return n
        }
        return extensionNumber
    }

    enum CodingKeys: String, CodingKey {
        case conversationId = "conversation_id"
        case extensionNumber = "extension"
        case name
        case role
        case joinedAt = "joined_at"
        case isOnline = "is_online"
    }
}

public struct ChatMessagesResponse: Codable {
    public let success: Bool
    public let messages: [ChatMessage]?
}

public struct ChatMessage: Codable, Identifiable, Hashable {
    public let id: Int64
    public let conversationId: Int
    public let senderExt: String
    public let senderName: String
    public let msgType: String // "text", "image", "file", "system"
    public let message: String?
    public let attachmentUrl: String?
    public let fileName: String?
    public let fileSize: Int64?
    public let mimeType: String?
    public let createdAt: String
    public var isMe: Bool?
    public let systemEvent: String?
    public let systemMeta: String?
    /// The sender deleted it: the server keeps the row with its text cleared.
    public var isDeleted: Bool?
    /// Shown right after sending, before the server echoes the stored copy
    /// (its id is not a server id yet). Not part of the JSON.
    public var isLocal: Bool = false

    public var isSystem: Bool {
        return msgType.lowercased() == "system"
    }

    public var isAppNotice: Bool {
        return isSystem && systemEvent == "app_notice"
    }

    public var appNoticeSlug: String? {
        guard isAppNotice, let raw = systemMetaDict?["app"] as? String else { return nil }
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    public var appNoticeFocus: String? {
        guard isAppNotice, let raw = systemMetaDict?["focus"] as? String else { return nil }
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    public var isMobileInboxNotice: Bool {
        guard isAppNotice else { return false }
        return (systemMetaDict?["mobile_inbox"] as? String) == "1"
    }

    public var systemMetaDict: [String: Any]? {
        guard let raw = systemMeta, let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    public var displaySystemText: String {
        return ChatSystemEventFormatter.format(
            event: systemEvent,
            metaRaw: systemMeta,
            fallback: message,
            fallbackActor: senderName.isEmpty ? senderExt : senderName
        )
    }

    public var systemCallId: Int64? {
        guard let meta = systemMetaDict, let raw = meta["call_id"] else { return nil }
        if let s = raw as? String {
            return Int64(s.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let n = raw as? Int64 { return n }
        if let n = raw as? Int { return Int64(n) }
        if let n = raw as? NSNumber { return n.int64Value }
        return nil
    }

    public var systemCallIsVideo: Bool {
        guard let meta = systemMetaDict, let raw = meta["video"] else { return false }
        if let s = raw as? String {
            switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "1", "true", "yes":
                return true
            default:
                return false
            }
        }
        if let b = raw as? Bool { return b }
        if let n = raw as? Int { return n != 0 }
        if let n = raw as? NSNumber { return n.intValue != 0 }
        return false
    }

    enum CodingKeys: String, CodingKey {
        case id
        case conversationId = "conversation_id"
        case senderExt = "sender_ext"
        case senderName = "sender_name"
        case msgType = "msg_type"
        case message
        case attachmentUrl = "attachment_url"
        case fileName = "file_name"
        case fileSize = "file_size"
        case mimeType = "mime_type"
        case createdAt = "created_at"
        case isMe = "is_me"
        case systemEvent = "system_event"
        case systemMeta = "system_meta"
        case isDeleted = "is_deleted"
    }

    /// The same message after the sender deleted it.
    public func markedDeleted() -> ChatMessage {
        var m = ChatMessage(
            id: id, conversationId: conversationId, senderExt: senderExt, senderName: senderName,
            msgType: msgType, message: nil, attachmentUrl: nil, fileName: nil, fileSize: nil,
            mimeType: nil, createdAt: createdAt, isMe: isMe, systemEvent: systemEvent, systemMeta: systemMeta
        )
        m.isDeleted = true
        return m
    }
}

/// A "message_deleted" event from the chat service.
public struct ChatMessageDeletion {
    public let conversationId: Int
    public let messageId: Int64
}

/// Nested `call` object from POST /chat/api/conversations/call.
public struct ChatCallInfo: Codable {
    public let id: Int64
    public let conversationId: Int
    public let video: Bool
    public let startedBy: String?
    public let dial: String?

    enum CodingKeys: String, CodingKey {
        case id
        case conversationId = "conversation_id"
        case video
        case startedBy = "started_by"
        case dial
    }
}

/// Response from POST /chat/api/conversations/call (group voice/video call start or join).
public struct ChatCallResponse: Codable {
    public let success: Bool?
    public let created: Bool?
    public let call: ChatCallInfo?
    public let error: String?

    public var dial: String? { call?.dial }
    public var video: Bool? { call?.video }
    public var callId: Int64? { call?.id }
}

public struct ChatUploadResponse: Codable {
    public let success: Bool
    public let msgType: String?
    public let attachmentUrl: String?
    public let thumbUrl: String?
    public let fileName: String?
    public let fileSize: Int64?
    public let mimeType: String?
    public let error: String?

    enum CodingKeys: String, CodingKey {
        case success
        case msgType = "msg_type"
        case attachmentUrl = "attachment_url"
        case thumbUrl = "thumb_url"
        case fileName = "file_name"
        case fileSize = "file_size"
        case mimeType = "mime_type"
        case error
    }
}

public struct GroupChatResponse: Codable {
    public let success: Bool
    public let conversation: ChatConversation?
    public let error: String?
}

public struct DirectChatResponse: Codable {
    public let success: Bool
    public let conversation: ChatConversation?
    public let error: String?
}

public struct GenericActionResponse: Codable {
    public let success: Bool
    public let error: String?
    public let message: String?
}

public struct GroupMembersAddedResponse: Codable {
    public let success: Bool
    public let added: [String]?
    public let error: String?
}

/// Renders structured chat group system events in the user's active app language
/// (including legacy DB messages stored before client-side rendering).
public enum ChatSystemEventFormatter {
    public static func format(
        event: String?,
        metaRaw: String?,
        fallback: String?,
        fallbackActor: String?
    ) -> String {
        guard let event = event?.trimmingCharacters(in: .whitespacesAndNewlines), !event.isEmpty else {
            return fallback ?? ""
        }
        var meta: [String: Any] = [:]
        if let raw = metaRaw, let data = raw.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            meta = obj
        }
        func str(_ key: String) -> String {
            (meta[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        let actorRaw = str("actor_name")
        let fallbackActorClean = fallbackActor?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let actor = !actorRaw.isEmpty ? actorRaw : (!fallbackActorClean.isEmpty ? fallbackActorClean : str("actor"))
        let targetRaw = str("target_name")
        let target = !targetRaw.isEmpty ? targetRaw : str("target")
        let value = str("value")

        switch event {
        case "group_created":
            if !actor.isEmpty && !value.isEmpty {
                return L("%@ created the group \"%@\"", actor, value)
            }
        case "member_added":
            if !actor.isEmpty && !target.isEmpty {
                return L("%@ added %@ to the group", actor, target)
            }
        case "member_removed":
            if !actor.isEmpty && !target.isEmpty {
                return L("%@ removed %@ from the group", actor, target)
            }
        case "member_left":
            if !actor.isEmpty {
                return L("%@ left the group", actor)
            }
        case "group_updated":
            if !actor.isEmpty {
                return L("%@ updated the group info", actor)
            }
        default:
            break
        }
        return fallback ?? ""
    }
}
