import XCTest
import Security
import UIKit
@testable import AiPBX

final class AiPBXCoreTests: XCTestCase {

    func testHttpsEndpointNormalizesValidUrls() {
        let url = ApiClient.shared.httpsEndpoint(
            baseUrl: "  HTTPS://PBX.Example.COM///  ",
            path: "api/mobile/login.php",
            queryItems: [URLQueryItem(name: "v", value: "1")]
        )
        XCTAssertEqual(url?.absoluteString, "https://pbx.example.com/api/mobile/login.php?v=1")
    }

    func testHttpsEndpointRejectsInsecureAndMalformedBaseUrls() {
        let invalidBases = [
            "",
            "http://pbx.example.com",
            "javascript:alert(1)",
            "https://user:pass@pbx.example.com",
            "https://pbx.example.com?foo=bar",
            "https://pbx.example.com#frag",
        ]
        for base in invalidBases {
            XCTAssertNil(
                ApiClient.shared.httpsEndpoint(baseUrl: base, path: "/api/mobile/info.php"),
                "Expected invalid baseUrl to be rejected: \(base)"
            )
        }
    }

    func testPinnedMediaUrlEnforcesHostAndPathConstraints() {
        let base = "https://pbx.example.com"

        let relative = ApiClient.shared.pinnedMediaUrl(from: "/chat/media/images/photo.jpg", baseUrl: base)
        XCTAssertEqual(relative?.absoluteString, "https://pbx.example.com/chat/media/images/photo.jpg")

        let sameHost = ApiClient.shared.pinnedMediaUrl(from: "https://PBX.EXAMPLE.COM/chat/media/a.png", baseUrl: base)
        XCTAssertEqual(sameHost?.absoluteString, "https://pbx.example.com/chat/media/a.png")

        let rejected = [
            "https://evil.example.com/chat/media/a.png",
            "http://pbx.example.com/chat/media/a.png",
            "/chat/media/../etc/passwd",
            "/chat/media/%2f..%2fsecret",
            "/api/mobile/login.php",
            "https://user:pass@pbx.example.com/chat/media/a.png",
        ]
        for candidate in rejected {
            XCTAssertNil(
                ApiClient.shared.pinnedMediaUrl(from: candidate, baseUrl: base),
                "Expected unsafe media URL to be rejected: \(candidate)"
            )
        }
    }

    func testUserProfileDisplayNameFallback() {
        let withFull = UserProfile(id: 1, username: "alice", fullName: "Alice Smith", extensionNumber: "1001", role: "user")
        XCTAssertEqual(withFull.displayName, "Alice Smith")

        let blankFull = UserProfile(id: 2, username: "bob", fullName: "   ", extensionNumber: "1002", role: "user")
        XCTAssertEqual(blankFull.displayName, "bob")

        let nilFull = UserProfile(id: 3, username: "carol", fullName: nil, extensionNumber: "1003", role: nil)
        XCTAssertEqual(nilFull.displayName, "carol")
    }

    func testLoginResponseDecodesSnakeCaseContract() throws {
        let json = """
        {
          "success": true,
          "token": "abc123",
          "otp_required": false,
          "user": {
            "id": 7,
            "username": "mahir",
            "full_name": "Mahir Test",
            "extension": "19000",
            "role": "admin"
          },
          "sip": {
            "extension": "19000",
            "sip_username": "19000",
            "sip_password": "secret",
            "domain": "pbx.example.com",
            "ws_url": "wss://pbx.example.com:8089/ws"
          }
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(LoginResponse.self, from: json)
        XCTAssertTrue(decoded.success)
        XCTAssertEqual(decoded.token, "abc123")
        XCTAssertEqual(decoded.otpRequired, false)
        XCTAssertEqual(decoded.user?.extensionNumber, "19000")
        XCTAssertEqual(decoded.user?.displayName, "Mahir Test")
        XCTAssertEqual(decoded.sip?.wsUrl, "wss://pbx.example.com:8089/ws")
    }

    func testChatCallResponseDecodesNestedCallContract() throws {
        let json = """
        {
          "success": true,
          "created": true,
          "call": {
            "id": 34,
            "conversation_id": 12,
            "video": true,
            "started_by": "1001",
            "dial": "cc123456789012"
          }
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(ChatCallResponse.self, from: json)
        XCTAssertEqual(decoded.success, true)
        XCTAssertEqual(decoded.created, true)
        XCTAssertEqual(decoded.call?.id, 34)
        XCTAssertEqual(decoded.call?.conversationId, 12)
        XCTAssertEqual(decoded.call?.video, true)
        XCTAssertEqual(decoded.call?.startedBy, "1001")
        XCTAssertEqual(decoded.call?.dial, "cc123456789012")
        XCTAssertEqual(decoded.dial, "cc123456789012")
        XCTAssertEqual(decoded.video, true)
        XCTAssertEqual(decoded.callId, 34)
    }

    func testChatMessageSystemCallMetaParsesStringAndNumericValues() throws {
        let stringMetaJson = #"""
        {
          "id": 100,
          "conversation_id": 12,
          "sender_ext": "1001",
          "sender_name": "Alice",
          "msg_type": "system",
          "message": "started a video call",
          "created_at": "2026-12-17 12:00:00",
          "system_event": "call_started",
          "system_meta": "{\"call_id\":\"42\",\"video\":\"1\",\"actor\":\"1001\"}"
        }
        """#.data(using: .utf8)!
        let stringMsg = try JSONDecoder().decode(ChatMessage.self, from: stringMetaJson)
        XCTAssertEqual(stringMsg.systemCallId, 42)
        XCTAssertTrue(stringMsg.systemCallIsVideo)

        let yesMetaJson = #"""
        {
          "id": 101,
          "conversation_id": 12,
          "sender_ext": "1001",
          "sender_name": "Alice",
          "msg_type": "system",
          "message": "started a video call",
          "created_at": "2026-12-17 12:00:01",
          "system_event": "call_started",
          "system_meta": "{\"call_id\":\"43\",\"video\":\"TRUE\"}"
        }
        """#.data(using: .utf8)!
        let yesMsg = try JSONDecoder().decode(ChatMessage.self, from: yesMetaJson)
        XCTAssertEqual(yesMsg.systemCallId, 43)
        XCTAssertTrue(yesMsg.systemCallIsVideo)

        let voiceMetaJson = #"""
        {
          "id": 102,
          "conversation_id": 12,
          "sender_ext": "1001",
          "sender_name": "Alice",
          "msg_type": "system",
          "message": "started a voice call",
          "created_at": "2026-12-17 12:00:02",
          "system_event": "call_started",
          "system_meta": "{\"call_id\":44,\"video\":\"0\"}"
        }
        """#.data(using: .utf8)!
        let voiceMsg = try JSONDecoder().decode(ChatMessage.self, from: voiceMetaJson)
        XCTAssertEqual(voiceMsg.systemCallId, 44)
        XCTAssertFalse(voiceMsg.systemCallIsVideo)
    }

    func testSipWebSocketUrlValidationRequiresWssWithoutCredentials() {
        XCTAssertTrue(SipWebRtcEngine.isValidWssUrl("wss://pbx.example.com:8089/ws"))
        XCTAssertTrue(SipWebRtcEngine.isValidWssUrl("WSS://pbx.example.com/ws"))
        XCTAssertFalse(SipWebRtcEngine.isValidWssUrl("ws://pbx.example.com:8088/ws"))
        XCTAssertFalse(SipWebRtcEngine.isValidWssUrl("https://pbx.example.com/ws"))
        XCTAssertFalse(SipWebRtcEngine.isValidWssUrl("wss://user:pass@pbx.example.com/ws"))
        XCTAssertFalse(SipWebRtcEngine.isValidWssUrl(""))
    }

    func testMultipartSanitizationStripsCrlfAndInvalidMimeTypes() {
        XCTAssertEqual(
            ApiClient.sanitizeMultipartFileName("evil.txt\"\r\nContent-Type: text/html\n"),
            "evil.txt_Content-Type: text/html"
        )
        XCTAssertEqual(ApiClient.sanitizeMultipartFileName("   "), "file")
        XCTAssertEqual(ApiClient.sanitizeMultipartMimeType("image/png"), "image/png")
        XCTAssertEqual(ApiClient.sanitizeMultipartMimeType("image/png\r\nX-Injected: 1"), "application/octet-stream")
    }

    func testCallKitDeclinedPushCorrelationDoesNotRejectUnrelatedCaller() {
        let future = Date().addingTimeInterval(30)
        XCTAssertTrue(
            CallKitManager.shouldRejectDeclinedInvite(declinedCaller: "+905551234567", incomingCaller: "05551234567", until: future)
        )
        XCTAssertFalse(
            CallKitManager.shouldRejectDeclinedInvite(declinedCaller: "1001", incomingCaller: "1002", until: future)
        )
        XCTAssertFalse(
            CallKitManager.shouldRejectDeclinedInvite(declinedCaller: "1001", incomingCaller: "1001", until: Date().addingTimeInterval(-1))
        )
    }

    func testIdleBackgroundAppGoesOfflineOnlyWhenPushCanWakeIt() {
        func offline(background: Bool = true, push: Bool = true, needsSip: Bool = false, status: CallStatus = .idle) -> Bool {
            SipWebRtcEngine.shouldStayOffline(
                inBackground: background, pushWakeAvailable: push, needsSipConnection: needsSip, callStatus: status)
        }
        XCTAssertTrue(offline())
        XCTAssertTrue(offline(status: .ended))
        XCTAssertFalse(offline(background: false))
        XCTAssertFalse(offline(push: false), "Without push the registration is the only way to get a call")
        XCTAssertFalse(offline(needsSip: true), "A pushed call is waiting for its INVITE")
        XCTAssertFalse(offline(status: .active))
        XCTAssertFalse(offline(status: .ringingIncoming))
    }

    func testPushPayloadNumericAndEmptyCallerExtraction() {
        XCTAssertEqual(PushRegistrationManager.extractString("1001"), "1001")
        XCTAssertEqual(PushRegistrationManager.extractString(NSNumber(value: 19000)), "19000")
        XCTAssertEqual(PushRegistrationManager.extractString(nil), "")
    }

    @MainActor
    func testDeepLinkValidationBlocksMismatchedStateAndSupportsCaseInsensitiveScheme() {
        let state = AppState.shared
        state.pendingLinkLogin = nil
        state.errorMessage = nil

        let flow = state.startExternalAuth(serverUrl: "https://pbx.example.com:8443/pbx")
        XCTAssertNotNil(flow)

        // Wrong OAuth state nonce must be rejected
        state.handleDeepLinkUrl(URL(string: "AIPBX://AUTH?success=1&code=abc&state=wrong-nonce")!)
        XCTAssertNil(state.pendingLinkLogin)

        // Matching state nonce populates pendingLinkLogin with host:port/path preserved
        let flow2 = state.startExternalAuth(serverUrl: "https://pbx.example.com:8443/pbx")!
        state.handleDeepLinkUrl(URL(string: "AIPBX://AUTH?success=1&code=validcode&state=\(flow2.stateNonce)")!)
        XCTAssertEqual(state.pendingLinkLogin?.token, "validcode")
        XCTAssertEqual(state.pendingLinkLogin?.host, "pbx.example.com:8443/pbx")
        state.pendingLinkLogin = nil
        state.errorMessage = nil
    }

    @MainActor
    func testQrPayloadParserSupportsJsonAndDeepLinkAndRejectsInsecureUrls() {
        let state = AppState.shared

        let jsonPayload = #"{"type":"aipbx_qr_login","v":1,"server":"https://SIP.AiPBX.bid/","qr_token":"tok123"}"#
        let parsedJson = state.parseScannedQrPayload(jsonPayload)
        XCTAssertEqual(parsedJson?.serverUrl, "https://sip.aipbx.bid")
        XCTAssertEqual(parsedJson?.qrToken, "tok123")

        let linkPayload = "aipbx://login?server=https%3A%2F%2Fsip.aipbx.bid&token=tok456"
        let parsedLink = state.parseScannedQrPayload(linkPayload)
        XCTAssertEqual(parsedLink?.serverUrl, "https://sip.aipbx.bid")
        XCTAssertEqual(parsedLink?.qrToken, "tok456")

        XCTAssertNil(state.parseScannedQrPayload(#"{"type":"aipbx_qr_login","server":"http://sip.aipbx.bid","qr_token":"tok"}"#))
        XCTAssertNil(state.parseScannedQrPayload(#"{"type":"other","server":"https://sip.aipbx.bid","qr_token":"tok"}"#))
        XCTAssertNil(state.parseScannedQrPayload("not-a-qr"))
    }

    @MainActor
    func testConfirmPendingLinkLoginAcceptsCapturedItemAfterBindingClears() {
        let state = AppState.shared
        let captured = AppState.PendingLinkLogin(serverUrl: "https://invalid.invalid", token: "tok789")
        // Simulate SwiftUI clearing $appState.pendingLinkLogin to nil before invoking the alert button action.
        state.pendingLinkLogin = nil
        state.isLoading = false
        let task = state.confirmPendingLinkLogin(captured)
        XCTAssertNotNil(task, "confirmPendingLinkLogin must proceed with captured item even after pendingLinkLogin is nil")
        XCTAssertTrue(state.isLoading)
        task?.cancel()
        state.isLoading = false
        state.errorMessage = nil
    }

    func testFreshInstallSentinelClearsOrphanedKeychainOnce() {
        let suite = "com.mhrgl.AiPBX.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertFalse(defaults.bool(forKey: "aipbx_has_launched_v1"))
        SessionStore.clearIfFreshInstall(defaults: defaults)
        XCTAssertTrue(defaults.bool(forKey: "aipbx_has_launched_v1"))
    }

    func testFeatureSettingsDecodesExternalChannelsAndHandlesLegacyPayload() throws {
        let legacyJson = """
        {
          "extension": "1001",
          "dnd_enabled": false
        }
        """.data(using: .utf8)!
        let legacy = try JSONDecoder().decode(FeatureSettings.self, from: legacyJson)
        XCTAssertNil(legacy.externalChannels)

        let fullJson = """
        {
          "extension": "1001",
          "dnd_enabled": true,
          "external_channels": [
            {
              "slug": "whatsapp",
              "label": "WhatsApp",
              "icon": "whatsapp",
              "color": "#25D366",
              "capabilities": ["attachments", "templates", "claim", "new_conversation"],
              "accounts": [
                { "id": 5, "label": "Support WA", "address": "+905551112233" }
              ]
            }
          ]
        }
        """.data(using: .utf8)!
        let full = try JSONDecoder().decode(FeatureSettings.self, from: fullJson)
        XCTAssertEqual(full.externalChannels?.count, 1)
        XCTAssertEqual(full.externalChannels?.first?.slug, "whatsapp")
        XCTAssertEqual(full.externalChannels?.first?.accounts.first?.id, "5")
        XCTAssertEqual(full.externalChannels?.first?.accounts.first?.address, "+905551112233")
        XCTAssertTrue(full.externalChannels?.first?.supports("templates") == true)
        XCTAssertFalse(full.externalChannels?.first?.supports("unknown") == true)
    }

    func testExternalInboxListAndThreadResponsesDecodeCleanly() throws {
        let listJson = """
        {
          "success": true,
          "total_unread": 3,
          "channels": [
            {
              "slug": "telegram",
              "label": "Telegram",
              "icon": "telegram",
              "color": "#0088CC",
              "capabilities": ["attachments", "claim", "close"],
              "accounts": [{ "id": "2", "label": "Sales Bot", "address": "@sales_bot" }]
            }
          ],
          "threads": [
            {
              "channel": "telegram",
              "channel_label": "Telegram",
              "channel_icon": "telegram",
              "channel_color": "#0088CC",
              "thread_id": "42",
              "account_id": "2",
              "account_label": "Sales Bot",
              "peer_id": "998877",
              "peer_name": "Jane Doe",
              "status": "unassigned",
              "assigned_user_id": null,
              "unread_count": 3,
              "last_preview": "Hello support",
              "last_message_at": "2026-12-25 14:30:00",
              "window_open": true
            }
          ]
        }
        """.data(using: .utf8)!
        let list = try JSONDecoder().decode(ExternalInboxListResponse.self, from: listJson)
        XCTAssertTrue(list.success)
        XCTAssertEqual(list.totalUnread, 3)
        XCTAssertEqual(list.threads?.first?.id, "telegram:42")
        XCTAssertEqual(list.threads?.first?.displayPeerName, "Jane Doe")
        XCTAssertEqual(list.threads?.first?.status, "unassigned")

        let threadJson = """
        {
          "success": true,
          "thread": {
            "channel": "whatsapp",
            "thread_id": 77,
            "account_id": 5,
            "peer_id": "+905551234567",
            "status": "assigned",
            "assigned_user_id": 7,
            "window_open": false,
            "agents": [
              { "id": 7, "name": "Alice" }
            ]
          },
          "messages": [
            {
              "id": 9001,
              "direction": "in",
              "sender": "Customer",
              "msg_type": "image",
              "body": "Receipt",
              "filename": "receipt.jpg",
              "has_media": true,
              "media_id": "9001",
              "status": "delivered",
              "error_detail": "",
              "created_at": "2026-12-25 14:31:00"
            }
          ],
          "events": [
            {
              "id": 10,
              "event_type": "claimed",
              "actor": "Alice",
              "target": "",
              "note": "Claimed conversation",
              "created_at": "2026-12-25 14:32:00"
            }
          ]
        }
        """.data(using: .utf8)!
        let detail = try JSONDecoder().decode(ExternalThreadResponse.self, from: threadJson)
        XCTAssertTrue(detail.success)
        XCTAssertEqual(detail.thread?.threadId, "77")
        XCTAssertEqual(detail.thread?.status, "assigned")
        XCTAssertEqual(detail.thread?.assignedAgentName, "Alice")
        XCTAssertEqual(detail.thread?.windowOpen, false)
        XCTAssertEqual(detail.messages?.first?.id, "9001")
        XCTAssertEqual(detail.messages?.first?.mediaId, "9001")
        XCTAssertEqual(detail.messages?.first?.filename, "receipt.jpg")
        XCTAssertEqual(detail.messages?.first?.hasMedia, true)
        XCTAssertEqual(detail.events?.first?.actor, "Alice")
        XCTAssertEqual(detail.thread?.agents.first?.name, "Alice")
    }

    func testExternalChannelUiHelpers() {
        XCTAssertEqual(ExternalChannelUi.countTemplatePlaceholders("Hello {{1}}, order {{2}} ready ({{1}})"), 2)
        XCTAssertEqual(ExternalChannelUi.countTemplatePlaceholders("Plain message"), 0)
        XCTAssertEqual(ExternalChannelUi.shortTimestamp("2026-12-25 14:35:00"), "14:35")
        XCTAssertEqual(ExternalChannelUi.shortTimestamp("2026-12-25T09:05:12Z"), "09:05")
        XCTAssertEqual(ExternalChannelUi.newRequestNonce().count, 32)
        XCTAssertNotNil(ExternalChannelUi.parseHexColor("#25D366"))
        XCTAssertNil(ExternalChannelUi.parseHexColor("invalid"))
        XCTAssertTrue(ExternalChannelUi.isImageMedia(msgType: "image", filename: nil))
        XCTAssertTrue(ExternalChannelUi.isImageMedia(msgType: "media", filename: "photo.JPG"))
        XCTAssertFalse(ExternalChannelUi.isImageMedia(msgType: "document", filename: "invoice.pdf"))
        XCTAssertTrue(ExternalChannelUi.isAudioMedia(msgType: "audio", filename: nil))
        XCTAssertTrue(ExternalChannelUi.isAudioMedia(msgType: "media", filename: "note.m4a"))
        XCTAssertFalse(ExternalChannelUi.isAudioMedia(msgType: "image", filename: "pic.png"))
        XCTAssertEqual(ExternalChannelUi.formatRecordingDuration(65), "01:05")
        XCTAssertEqual(ExternalChannelUi.formatRecordingDuration(-2), "00:00")
    }

    @MainActor
    func testPresenceSnapshotBeforeContactsLoadIsPreserved() {
        let state = AppState.shared
        let prevContacts = state.contacts
        let prevProfile = state.userProfile
        let prevConn = state.connectionStatus
        defer {
            state.contacts = prevContacts
            state.userProfile = prevProfile
            state.connectionStatus = prevConn
        }

        state.contacts = []
        state.userProfile = UserProfile(id: 1, username: "mahir", fullName: "Mahir", extensionNumber: "19000", role: "admin")
        state.connectionStatus = .connected

        // Snapshot arrives before contacts finish loading
        state.recordPresenceEvent(extensionNumber: "19001", isOnline: true)
        state.recordPresenceEvent(extensionNumber: "19002", isOnline: false)

        // Contacts then arrive as offline from initial API snapshot
        state.contacts = [
            ContactItem(extensionNumber: "19000", name: "Mahir", role: "admin", status: "offline"),
            ContactItem(extensionNumber: "19001", name: "Alice", role: "user", status: "offline"),
            ContactItem(extensionNumber: "19002", name: "Bob", role: "user", status: "offline")
        ]
        state.applyKnownPresence()

        XCTAssertTrue(state.contacts[0].isOnline, "Own extension should appear online when SIP is connected")
        XCTAssertTrue(state.contacts[1].isOnline, "Peer from early presence_snapshot should remain online")
        XCTAssertFalse(state.contacts[2].isOnline, "Offline peer should remain offline")

        // Peer disconnects later
        state.recordPresenceEvent(extensionNumber: "19001", isOnline: false)
        XCTAssertFalse(state.contacts[1].isOnline)
    }

    func testDialerLogicRedialAndContactMatching() {
        let history = [
            CallRecord(id: 1, calldate: "2026-12-28 00:10:00", direction: "in", party: "19001", partyName: "Alice", duration: 30, billsec: 25, disposition: "ANSWERED", channel: nil, callKey: "k1"),
            CallRecord(id: 2, calldate: "2026-12-28 00:05:00", direction: "out", party: " 19000 ", partyName: "Mahir", duration: 15, billsec: 10, disposition: "ANSWERED", channel: nil, callKey: "k2")
        ]
        XCTAssertEqual(DialerLogic.lastRedialNumber(from: history), "19000")

        let incomingOnly = [
            CallRecord(id: 3, calldate: "2026-12-28 00:10:00", direction: "missed", party: "19005", partyName: nil, duration: 0, billsec: 0, disposition: "NO ANSWER", channel: nil, callKey: "k3")
        ]
        XCTAssertEqual(DialerLogic.lastRedialNumber(from: incomingOnly), "19005")
        XCTAssertNil(DialerLogic.lastRedialNumber(from: []))

        let contacts = [
            ContactItem(extensionNumber: "19000", name: "Mahir", role: "admin", status: "online"),
            ContactItem(extensionNumber: "1900", name: "Reception", role: "user", status: "offline")
        ]
        XCTAssertEqual(DialerLogic.matchingContact(for: "1900", in: contacts)?.name, "Reception")
        XCTAssertEqual(DialerLogic.matchingContact(for: "19000", in: contacts)?.name, "Mahir")
        XCTAssertEqual(DialerLogic.matchingContact(for: "19", in: contacts)?.extensionNumber, "19000")
        XCTAssertNil(DialerLogic.matchingContact(for: "999", in: contacts))
        XCTAssertNil(DialerLogic.matchingContact(for: "   ", in: contacts))
    }

    func testAppTabOrderHasExactlyFiveFixedTabs() {
        XCTAssertEqual(AppTab.allCases.count, 5)
        XCTAssertEqual(AppTab.allCases, [.keypad, .history, .contacts, .chat, .pbx])
    }

    func testAudioSessionManagerConfiguresWebRtcManualAudio() {
        XCTAssertTrue(AudioSessionManager.shared.isWebRtcManualAudioEnabled)
    }

    func testNativeWebRtcBridgeParsesIceServersAndMapsSdpAndStates() {
        let specs = NativeWebRtcBridge.extractIceServerSpecs(from: [
            ["urls": ["turn:turn.example.com:3478?transport=udp", "turns:turn.example.com:5349?transport=tcp"], "username": "u1", "credential": "c1"],
            ["urls": "stun:stun.l.google.com:19302"],
            ["urls": "   "],
        ])
        XCTAssertEqual(specs.count, 2)
        XCTAssertEqual(specs[0].urls, ["turn:turn.example.com:3478?transport=udp", "turns:turn.example.com:5349?transport=tcp"])
        XCTAssertEqual(specs[0].username, "u1")
        XCTAssertEqual(specs[0].credential, "c1")
        XCTAssertEqual(specs[1].urls, ["stun:stun.l.google.com:19302"])
        XCTAssertNil(specs[1].username)

        XCTAssertEqual(NativeWebRtcBridge.sdpTypeString(NativeWebRtcBridge.parseSdpType("offer")), "offer")
        XCTAssertEqual(NativeWebRtcBridge.sdpTypeString(NativeWebRtcBridge.parseSdpType("answer")), "answer")
        XCTAssertEqual(NativeWebRtcBridge.sdpTypeString(NativeWebRtcBridge.parseSdpType("pranswer")), "pranswer")
        XCTAssertEqual(NativeWebRtcBridge.sdpTypeString(NativeWebRtcBridge.parseSdpType("rollback")), "rollback")
    }

    @MainActor
    func testNativeWebRtcBridgeCreatesAudioTrackAndAudioOffer() async throws {
        let bridge = NativeWebRtcBridge.shared
        let prevResolver = bridge.onResolveRequest
        defer { bridge.onResolveRequest = prevResolver }

        final class Box {
            var continuations: [Int: CheckedContinuation<[String: Any], Error>] = [:]
        }
        let box = Box()
        bridge.onResolveRequest = { reqId, result, errorMessage, _ in
            guard let cont = box.continuations.removeValue(forKey: reqId) else { return }
            if let err = errorMessage, !err.isEmpty {
                cont.resume(throwing: NSError(domain: "NativeWebRtcBridgeTest", code: 1, userInfo: [NSLocalizedDescriptionKey: err]))
            } else if let dict = result as? [String: Any] {
                cont.resume(returning: dict)
            } else {
                cont.resume(returning: ["value": result ?? NSNull()])
            }
        }

        func request(_ reqId: Int, _ action: String, _ payload: [String: Any]) async throws -> [String: Any] {
            var body = payload
            body["reqId"] = reqId
            return try await withCheckedThrowingContinuation { cont in
                box.continuations[reqId] = cont
                bridge.handleBridgeMessage(action: action, body: body)
            }
        }

        let gum = try await request(9001, "rtc_getUserMedia", ["audio": true, "video": false])
        let tracks = try XCTUnwrap(gum["tracks"] as? [[String: Any]])
        XCTAssertEqual(tracks.count, 1)
        let trackId = try XCTUnwrap(tracks.first?["id"] as? String)
        XCTAssertTrue(trackId.hasPrefix("aud_"), "Expected aud_* track id, got: \(trackId)")

        let pcId = "pc_unit_test_audio"
        bridge.handleBridgeMessage(action: "rtc_pcCreate", body: [
            "pcId": pcId,
            "iceServers": [["urls": ["stun:stun.l.google.com:19302"]]],
        ])
        bridge.handleBridgeMessage(action: "rtc_pcAddTrack", body: [
            "pcId": pcId,
            "senderId": "snd_unit_1",
            "trackId": trackId,
            "streamIds": ["ms_unit_1"],
        ])
        defer {
            bridge.handleBridgeMessage(action: "rtc_pcClose", body: ["pcId": pcId])
            bridge.handleBridgeMessage(action: "rtc_trackStop", body: ["trackId": trackId])
        }

        let offer = try await request(9002, "rtc_pcCreateOffer", ["pcId": pcId, "options": [:]])
        XCTAssertEqual(offer["type"] as? String, "offer")
        let offerSdp = try XCTUnwrap(offer["sdp"] as? String)
        XCTAssertTrue(offerSdp.contains("m=audio "), "Offer SDP must contain m=audio media section")

        let sld = try await request(9003, "rtc_pcSetLocalDescription", [
            "pcId": pcId,
            "type": "offer",
            "sdp": offerSdp,
        ])
        let localDesc = try XCTUnwrap(sld["localDescription"] as? [String: Any])
        XCTAssertTrue((localDesc["sdp"] as? String ?? "").contains("m=audio "))
    }

    func testNativeWebSocketBridgeUrlValidationRejectsInsecureUrls() {
        XCTAssertNotNil(NativeWebSocketBridge.validateWssUrl("wss://sip.aipbx.bid/ws"))
        XCTAssertNotNil(NativeWebSocketBridge.validateWssUrl("WSS://pbx.example.com:8089/ws"))
        XCTAssertNil(NativeWebSocketBridge.validateWssUrl("ws://sip.aipbx.bid/ws"))
        XCTAssertNil(NativeWebSocketBridge.validateWssUrl("https://sip.aipbx.bid/ws"))
        XCTAssertNil(NativeWebSocketBridge.validateWssUrl("wss://user:pass@sip.aipbx.bid/ws"))
        XCTAssertNil(NativeWebSocketBridge.validateWssUrl(""))
    }

    @MainActor
    func testInProcessJsContextPhoneEngineHooksGetUserMediaWebSocketAndCreatesAudioOffer() async throws {
        let engine = SipWebRtcEngine.shared
        engine.prepareForVoipWake()
        let deadline = Date().addingTimeInterval(10)
        while !engine.isReady && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(engine.isReady, "In-process JavaScriptCore SIP runtime must boot within 10s")

        let script = """
        const gumHooked = !!(navigator.mediaDevices && navigator.mediaDevices.getUserMedia === window.__aipbxNativeGetUserMedia);
        const wsHooked = !!(window.__aipbxNativeWebSocket && typeof window.WebSocket === 'function' && window.WebSocket.OPEN === 1);
        const jssipLoaded = !!(window.JsSIP && typeof window.JsSIP.UA === 'function');
        const stream = await navigator.mediaDevices.getUserMedia({ audio: true, video: false });
        const tracks = stream.getAudioTracks();
        const trackId = tracks.length > 0 ? String(tracks[0].id) : '';
        const pc = new RTCPeerConnection({ iceServers: [{ urls: 'stun:stun.l.google.com:19302' }] });
        pc.addStream(stream);
        const offer = await pc.createOffer();
        await pc.setLocalDescription(offer);
        const localSdp = (pc.localDescription && pc.localDescription.sdp) || '';
        pc.close();
        stream.getTracks().forEach(t => t.stop());
        return JSON.stringify({
            gumHooked: gumHooked,
            wsHooked: wsHooked,
            jssipLoaded: jssipLoaded,
            trackCount: tracks.length,
            trackId: trackId,
            offerType: String(offer && offer.type ? offer.type : ''),
            hasAudioMedia: localSdp.indexOf('m=audio ') !== -1
        });
        """

        let jsonString: String = try await withCheckedThrowingContinuation { continuation in
            engine.evaluateAsyncJsForTesting(script) { value, error in
                if let error = error {
                    continuation.resume(throwing: NSError(
                        domain: "AiPBXCoreTests",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: error]
                    ))
                } else if let s = value as? String {
                    continuation.resume(returning: s)
                } else {
                    continuation.resume(throwing: NSError(
                        domain: "AiPBXCoreTests",
                        code: 2,
                        userInfo: [NSLocalizedDescriptionKey: "Unexpected JSContext result: \(String(describing: value))"]
                    ))
                }
            }
        }
        let data = try XCTUnwrap(jsonString.data(using: .utf8))
        let dict = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(dict["gumHooked"] as? Bool, true, "navigator.mediaDevices.getUserMedia must point to nativeGetUserMedia inside JSContext")
        XCTAssertEqual(dict["wsHooked"] as? Bool, true, "window.WebSocket must be backed by NativeWebSocketBridge inside JSContext")
        XCTAssertEqual(dict["jssipLoaded"] as? Bool, true, "JsSIP must be loaded inside JSContext")
        XCTAssertEqual(dict["trackCount"] as? Int, 1, "Expected 1 native audio track from getUserMedia")
        let trackId = dict["trackId"] as? String ?? ""
        XCTAssertTrue(trackId.hasPrefix("aud_"), "Expected NativeWebRtcBridge audio track id (aud_*), got: \(trackId)")
        XCTAssertEqual(dict["offerType"] as? String, "offer")
        XCTAssertEqual(dict["hasAudioMedia"] as? Bool, true, "Generated SDP offer must include m=audio media section")
    }

    func testExtractTurnsHostsParsesValidTurnsUrlsAndIgnoresTurnOrStun() {
        let urls = [
            "turns:sip.aipbx.bid:443?transport=tcp",
            "TURNS:SIP.AIPBX.BID:5349?transport=tcp",
            "turns:relay.example.org.",
            "turns:[2001:db8::1]:443?transport=tcp",
            "turn:sip.aipbx.bid:3478?transport=udp",
            "stun:stun.l.google.com:19302",
            "turns:",
            "turns:   ",
            "turns:bad:extra:colons:443",
        ]
        XCTAssertEqual(
            SystemTlsVerifier.extractTurnsHosts(from: urls),
            ["sip.aipbx.bid", "relay.example.org", "2001:db8::1"]
        )
    }

    func testSystemTlsVerifierFailsClosedOnInvalidOrUntrustedInputs() throws {
        // Real ECDSA P-256 self-signed X.509 DER fixture for CN/SAN=untrusted.test (not in Apple root store).
        let selfSignedBase64 = "MIIBojCCAUigAwIBAgIUO00p04usfju4vm9LcYiyhdQa4jkwCgYIKoZIzj0EAwIwGTEXMBUGA1UEAwwOdW50cnVzdGVkLnRlc3QwHhcNMjYxMjI4MTYyMzA0WhcNMzYxMjI1MTYyMzA0WjAZMRcwFQYDVQQDDA51bnRydXN0ZWQudGVzdDBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABGpDwF1IRTmd5r31KwOE7WLvO/el+aWo7hyFa/wAMBDsgWvBoAPYX8BjBcn1+T1dl6MWCaGPVuzVy7RKngilJRajbjBsMB0GA1UdDgQWBBRvHH8IrYmtxuEU91cIQvCKt1RrHjAfBgNVHSMEGDAWgBRvHH8IrYmtxuEU91cIQvCKt1RrHjAPBgNVHRMBAf8EBTADAQH/MBkGA1UdEQQSMBCCDnVudHJ1c3RlZC50ZXN0MAoGCCqGSM49BAMCA0gAMEUCIANuDfuQkI+l+PvSXWt0zcQeH5NyoMYIztaESrLVysCKAiEAsbXz/unyjM6CmPl2tjKZbJ0vmP8EqXFcnBi98VX/gJg="
        let selfSignedDer = try XCTUnwrap(Data(base64Encoded: selfSignedBase64))

        // Empty certificate chain must fail closed.
        XCTAssertFalse(
            SystemTlsVerifier.verify(
                derCertificateChain: [],
                allowedHosts: ["untrusted.test"],
                allowNetworkFetch: false
            ).trusted
        )

        // Malformed DER bytes must fail closed.
        XCTAssertFalse(
            SystemTlsVerifier.verify(
                derCertificateChain: [Data([0x01, 0x02, 0x03])],
                allowedHosts: ["untrusted.test"],
                allowNetworkFetch: false
            ).trusted
        )

        // Empty allowedHosts must fail closed.
        XCTAssertFalse(
            SystemTlsVerifier.verify(
                derCertificateChain: [selfSignedDer],
                allowedHosts: [],
                allowNetworkFetch: false
            ).trusted
        )

        // Self-signed cert must be rejected by Apple's system trust store even for matching hostname.
        let selfSignedResult = SystemTlsVerifier.verify(
            derCertificateChain: [selfSignedDer],
            allowedHosts: ["untrusted.test"],
            allowNetworkFetch: false
        )
        XCTAssertFalse(selfSignedResult.trusted)
        XCTAssertNil(selfSignedResult.matchedHost)

        // TlsIntermediateCache records, normalizes, deduplicates, and clears cleanly.
        let cert = try XCTUnwrap(SecCertificateCreateWithData(nil, selfSignedDer as CFData))
        let cache = TlsIntermediateCache.shared
        cache.clear()
        cache.recordIntermediates([cert, cert], forHost: "SIP.AIPBX.BID.")
        XCTAssertEqual(cache.intermediates(forHosts: ["sip.aipbx.bid"]).count, 1)
        cache.clear()
        XCTAssertEqual(cache.intermediates(forHosts: ["sip.aipbx.bid"]).count, 0)
    }

    @MainActor
    func testNativeWebRtcBridgeCreatesPeerConnectionWithTurnsVerifier() async throws {
        let bridge = NativeWebRtcBridge.shared
        let prevResolve = bridge.onResolveRequest
        let prevEvent = bridge.onPeerEvent

        var waiters: [Int: CheckedContinuation<[String: Any], Error>] = [:]
        bridge.onResolveRequest = { reqId, result, errorMessage, errorName in
            guard let cont = waiters.removeValue(forKey: reqId) else { return }
            if let err = errorMessage, !err.isEmpty {
                cont.resume(throwing: NSError(
                    domain: errorName ?? "NativeWebRTC",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: err]
                ))
            } else {
                cont.resume(returning: (result as? [String: Any]) ?? [:])
            }
        }
        bridge.onPeerEvent = { _ in }

        defer {
            bridge.handleBridgeMessage(action: "rtc_pcClose", body: ["pcId": "pc_unit_turns"])
            bridge.onResolveRequest = prevResolve
            bridge.onPeerEvent = prevEvent
        }

        func request(_ reqId: Int, _ action: String, _ body: [String: Any]) async throws -> [String: Any] {
            try await withCheckedThrowingContinuation { cont in
                waiters[reqId] = cont
                var payload = body
                payload["reqId"] = reqId
                bridge.handleBridgeMessage(action: action, body: payload)
            }
        }

        let media = try await request(9101, "rtc_getUserMedia", ["audio": true, "video": false])
        let tracks = try XCTUnwrap(media["tracks"] as? [[String: Any]])
        let trackId = try XCTUnwrap(tracks.first?["id"] as? String)
        defer { bridge.handleBridgeMessage(action: "rtc_trackStop", body: ["trackId": trackId]) }

        let pcId = "pc_unit_turns"
        let turnsServers: [[String: Any]] = [[
            "urls": [
                "turns:sip.aipbx.bid:443?transport=tcp",
                "turn:sip.aipbx.bid:3478?transport=udp",
            ],
            "username": "1900000000:test",
            "credential": "dummy-turn-cred",
        ]]
        bridge.handleBridgeMessage(action: "rtc_pcCreate", body: [
            "pcId": pcId,
            "iceServers": turnsServers,
        ])
        bridge.handleBridgeMessage(action: "rtc_pcAddTrack", body: [
            "pcId": pcId,
            "senderId": "snd_unit_turns",
            "trackId": trackId,
            "streamIds": ["ms_unit_turns"],
        ])
        bridge.handleBridgeMessage(action: "rtc_pcSetConfiguration", body: [
            "pcId": pcId,
            "iceServers": turnsServers,
        ])

        let offer = try await request(9102, "rtc_pcCreateOffer", ["pcId": pcId, "options": [:]])
        XCTAssertEqual(offer["type"] as? String, "offer")
        let offerSdp = try XCTUnwrap(offer["sdp"] as? String)
        XCTAssertTrue(offerSdp.contains("m=audio "))
    }

    func testChatWebSocketSplitsBatchedNewlineFrames() {
        let batched = """
        {"event":"new_message","data":{"id":1}}
        {"event":"receipts","conversation_id":7}

        """
        let lines = ChatWebSocketManager.splitFrameLines(batched)
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains("new_message"))
        XCTAssertTrue(lines[1].contains("receipts"))
    }

    func testNotificationTargetParsesExternalAndInternalPayloads() {
        let extNotice: [AnyHashable: Any] = [
            "action": "new_message",
            "conversation_id": 42,
            "system_event": "app_notice",
            "external_channel": "whatsapp",
            "external_thread_id": "17"
        ]
        XCTAssertEqual(
            ChatNotifications.parseNotificationTarget(from: extNotice),
            .externalThread(channel: "whatsapp", threadId: "17")
        )

        let directExt: [AnyHashable: Any] = [
            "action": "external_message",
            "channel": "sms",
            "thread_id": "1:15552223333"
        ]
        XCTAssertEqual(
            ChatNotifications.parseNotificationTarget(from: directExt),
            .externalThread(channel: "sms", threadId: "1:15552223333")
        )

        let internalChat: [AnyHashable: Any] = [
            "action": "new_message",
            "conversation_id": "88"
        ]
        XCTAssertEqual(
            ChatNotifications.parseNotificationTarget(from: internalChat),
            .chat(conversationId: 88)
        )

        let voicemailPush: [AnyHashable: Any] = [
            "action": "voicemail",
            "caller": "19001",
            "new_count": 2
        ]
        XCTAssertEqual(
            ChatNotifications.parseNotificationTarget(from: voicemailPush),
            .voicemail
        )

        XCTAssertEqual(
            AppState.canonicalExternalThreadKey(channel: "SMS", threadId: "1:+15552223333"),
            AppState.canonicalExternalThreadKey(channel: "sms", threadId: "1:15552223333")
        )
    }

    func testChatImageNormalizationDownscalesAndEncodesJpeg() {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1.0
        let oversized = UIGraphicsImageRenderer(size: CGSize(width: 3200, height: 2400), format: format).image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 3200, height: 2400))
        }
        guard let prepared = ChatAttachmentLoader.normalizeImageForUpload(oversized, timestamp: 1798551200) else {
            XCTFail("Expected normalizeImageForUpload to return JPEG attachment")
            return
        }
        XCTAssertEqual(prepared.fileName, "photo_1798551200.jpg")
        XCTAssertEqual(prepared.mimeType, "image/jpeg")
        XCTAssertLessThanOrEqual(prepared.data.count, ChatAttachmentLoader.maxImageUploadBytes)
        // JPEG SOI magic bytes 0xFF 0xD8
        XCTAssertGreaterThan(prepared.data.count, 4)
        XCTAssertEqual(prepared.data[0], 0xFF)
        XCTAssertEqual(prepared.data[1], 0xD8)

        guard let decoded = UIImage(data: prepared.data) else {
            XCTFail("Expected valid UIImage from normalized JPEG bytes")
            return
        }
        let maxDim = max(decoded.size.width * decoded.scale, decoded.size.height * decoded.scale)
        XCTAssertEqual(maxDim, 1920, accuracy: 1.0)
    }

    @MainActor
    func testAnswerVideoResolutionRespectsExplicitAudioOnlyChoice() throws {
        let state = AppState.shared
        let prevFeatures = state.features
        defer { state.features = prevFeatures }

        let customVideo = VideoSettings(enabled: true, resolution: "640x480", fps: 15)
        let featuresJson = """
        {
          "extension": "1001",
          "dnd_enabled": false,
          "video": { "enabled": true, "resolution": "640x480", "fps": 15 }
        }
        """.data(using: .utf8)!
        state.features = try JSONDecoder().decode(FeatureSettings.self, from: featuresJson)

        // Explicit in-app audio-only answer on an incoming video call must keep camera off (nil).
        XCTAssertNil(
            state.resolvedVideoSettingsForAnswer(
                choice: .audioOnly,
                incomingHasVideo: true,
                videoCallsEnabled: true
            )
        )

        // Explicit in-app video answer honors the chosen settings.
        XCTAssertEqual(
            state.resolvedVideoSettingsForAnswer(
                choice: .video(customVideo),
                incomingHasVideo: true,
                videoCallsEnabled: true
            ),
            customVideo
        )

        // Lock-screen / CallKit-direct answer (choice == nil) keeps video when incoming has video and video is enabled.
        XCTAssertEqual(
            state.resolvedVideoSettingsForAnswer(
                choice: nil,
                incomingHasVideo: true,
                videoCallsEnabled: true
            ),
            customVideo
        )

        // Lock-screen / CallKit-direct answer stays audio-only when incoming has no video or feature is disabled.
        XCTAssertNil(
            state.resolvedVideoSettingsForAnswer(
                choice: nil,
                incomingHasVideo: false,
                videoCallsEnabled: true
            )
        )
        XCTAssertNil(
            state.resolvedVideoSettingsForAnswer(
                choice: nil,
                incomingHasVideo: true,
                videoCallsEnabled: false
            )
        )
    }

    func testExternalThreadAccessGuardsLoadingOwnershipAndClaimVisibility() {
        let waChannel = ExternalChannelInfo(
            slug: "whatsapp",
            label: "WhatsApp",
            capabilities: ["attachments", "templates", "claim", "transfer", "release", "close"]
        )
        let smsChannel = ExternalChannelInfo(
            slug: "sms",
            label: "SMS",
            capabilities: ["attachments", "new_conversation"]
        )

        let unassigned = ExternalThread(channel: "whatsapp", threadId: "1", peerId: "+1", status: "unassigned", assignedUserId: nil, windowOpen: true)
        let mine = ExternalThread(channel: "whatsapp", threadId: "2", peerId: "+1", status: "assigned", assignedUserId: 7, windowOpen: true)
        let other = ExternalThread(channel: "whatsapp", threadId: "3", peerId: "+1", status: "assigned", assignedUserId: 9, windowOpen: true)
        let closed = ExternalThread(channel: "whatsapp", threadId: "4", peerId: "+1", status: "closed", assignedUserId: 7, windowOpen: true)
        let smsThread = ExternalThread(channel: "sms", threadId: "5", peerId: "+1", status: "assigned", assignedUserId: nil, windowOpen: true)

        // Before channelInfo finishes loading, composer and claim remain hidden even with initialThread.
        let loading = ExternalChannelUi.threadAccess(readOnly: false, channelInfo: nil, thread: unassigned, myUserId: 7)
        XCTAssertFalse(loading.canWrite)
        XCTAssertFalse(loading.canClaim)

        // Queue channel: unassigned -> cannot write, can claim.
        let unassignedAccess = ExternalChannelUi.threadAccess(readOnly: false, channelInfo: waChannel, thread: unassigned, myUserId: 7)
        XCTAssertFalse(unassignedAccess.canWrite)
        XCTAssertTrue(unassignedAccess.canClaim)

        // Queue channel: assigned to me -> can write, cannot claim.
        let mineAccess = ExternalChannelUi.threadAccess(readOnly: false, channelInfo: waChannel, thread: mine, myUserId: 7)
        XCTAssertTrue(mineAccess.canWrite)
        XCTAssertFalse(mineAccess.canClaim)

        // Queue channel: assigned to another agent -> cannot write, cannot claim.
        let otherAccess = ExternalChannelUi.threadAccess(readOnly: false, channelInfo: waChannel, thread: other, myUserId: 7)
        XCTAssertFalse(otherAccess.canWrite)
        XCTAssertFalse(otherAccess.canClaim)

        // Queue channel: closed -> cannot write, cannot claim.
        let closedAccess = ExternalChannelUi.threadAccess(readOnly: false, channelInfo: waChannel, thread: closed, myUserId: 7)
        XCTAssertFalse(closedAccess.canWrite)
        XCTAssertFalse(closedAccess.canClaim)

        // Direct channel without queue capabilities (SMS) -> can write once loaded, no claim button.
        let smsAccess = ExternalChannelUi.threadAccess(readOnly: false, channelInfo: smsChannel, thread: smsThread, myUserId: 7)
        XCTAssertTrue(smsAccess.canWrite)
        XCTAssertFalse(smsAccess.canClaim)

        // Read-only admin -> never writable or claimable.
        let roAccess = ExternalChannelUi.threadAccess(readOnly: true, channelInfo: waChannel, thread: unassigned, myUserId: 7)
        XCTAssertFalse(roAccess.canWrite)
        XCTAssertFalse(roAccess.canClaim)
    }

    func testExternalEventFormattingLocalizesKnownEvents() {
        let claimed = ExternalEvent(id: "1", eventType: "claimed", actor: "Alice", createdAt: "2026-12-31 14:30:00")
        XCTAssertEqual(ExternalChannelUi.formatEventText(claimed), "Alice claimed the conversation · 14:30")

        let transferred = ExternalEvent(id: "2", eventType: "transferred", actor: "Alice", target: "Bob", createdAt: "2026-12-31 14:31:00")
        XCTAssertEqual(ExternalChannelUi.formatEventText(transferred), "Alice transferred to Bob · 14:31")

        let released = ExternalEvent(id: "3", eventType: "released", actor: "Alice", createdAt: "2026-12-31 14:32:00")
        XCTAssertEqual(ExternalChannelUi.formatEventText(released), "Alice released to queue · 14:32")

        let closed = ExternalEvent(id: "4", eventType: "closed", actor: "Alice", createdAt: "2026-12-31 14:33:00")
        XCTAssertEqual(ExternalChannelUi.formatEventText(closed), "Alice closed the conversation · 14:33")

        let reopened = ExternalEvent(id: "5", eventType: "reopened", createdAt: "2026-12-31 14:34:00")
        XCTAssertEqual(ExternalChannelUi.formatEventText(reopened), "Conversation reopened · 14:34")
    }
}
