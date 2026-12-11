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
}
