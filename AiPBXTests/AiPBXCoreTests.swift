import XCTest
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
    }
}
