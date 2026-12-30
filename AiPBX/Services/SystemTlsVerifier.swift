import Foundation
import Security

/// L1 thread-safe cache of intermediate TLS certificates observed during normal
/// HTTPS handshakes (`ApiClient`). Stored certificates are NEVER elevated to
/// trust anchors; they are supplied solely as chain-building candidates to
/// Apple's `SecTrustEvaluateWithError` so `turns:` TLS handshakes succeed
/// immediately even when a WebRTC callback supplies only the leaf certificate
/// and outbound HTTP AIA fetching is blocked by a strict firewall.
public final class TlsIntermediateCache {
    public static let shared = TlsIntermediateCache()

    private let lock = NSLock()
    private var intermediatesByHost: [String: [SecCertificate]] = [:]
    private var hostOrder: [String] = []
    private let maxHosts = 16
    private let maxIntermediatesPerHost = 8

    private init() {}

    /// Extracts non-leaf certificates (`chain[1...]`) from a `SecTrust` presented
    /// during a standard `URLSession` TLS handshake for `host`.
    public func recordIntermediates(from trust: SecTrust, forHost host: String) {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              chain.count > 1 else {
            return
        }
        recordIntermediates(Array(chain.dropFirst()), forHost: host)
    }

    public func recordIntermediates(_ intermediates: [SecCertificate], forHost host: String) {
        let key = SystemTlsVerifier.normalizeHost(host)
        guard !key.isEmpty, !intermediates.isEmpty else { return }
        let capped = Array(intermediates.prefix(maxIntermediatesPerHost))

        lock.lock()
        defer { lock.unlock() }
        intermediatesByHost[key] = capped
        if let idx = hostOrder.firstIndex(of: key) {
            hostOrder.remove(at: idx)
        }
        hostOrder.append(key)
        while hostOrder.count > maxHosts {
            let oldest = hostOrder.removeFirst()
            intermediatesByHost.removeValue(forKey: oldest)
        }
    }

    public func intermediates(forHosts hosts: [String]) -> [SecCertificate] {
        let keys = hosts.map { SystemTlsVerifier.normalizeHost($0) }.filter { !$0.isEmpty }
        guard !keys.isEmpty else { return [] }

        lock.lock()
        let collected: [SecCertificate] = keys.flatMap { intermediatesByHost[$0] ?? [] }
        lock.unlock()

        var seen = Set<Data>()
        var unique: [SecCertificate] = []
        for cert in collected {
            let der = SecCertificateCopyData(cert) as Data
            if seen.insert(der).inserted {
                unique.append(cert)
            }
        }
        return unique
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        intermediatesByHost.removeAll()
        hostOrder.removeAll()
    }
}

/// L1 pure Security.framework TLS certificate verifier for native WebRTC `turns:`
/// connections. Bridges libwebrtc's BoringSSL `OpenSSLAdapter` (whose static
/// `ssl_roots.h` bundle does not track Apple's OS trust store or newer Let's
/// Encrypt / enterprise CAs) to Apple's strict `SecTrustEvaluateWithError` with
/// `SecPolicyCreateSSL(true, host)` hostname enforcement.
public enum SystemTlsVerifier {
    public struct VerificationResult: Equatable {
        public let trusted: Bool
        public let matchedHost: String?
        public let errorSummary: String?

        public init(trusted: Bool, matchedHost: String?, errorSummary: String?) {
            self.trusted = trusted
            self.matchedHost = matchedHost
            self.errorSummary = errorSummary
        }
    }

    public static func normalizeHost(_ raw: String) -> String {
        var h = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if h.hasPrefix("[") && h.hasSuffix("]") && h.count > 2 {
            h = String(h.dropFirst().dropLast())
        }
        while h.hasSuffix(".") {
            h.removeLast()
        }
        return h
    }

    /// Extracts deduplicated, lowercased hostnames from RFC 7065 `turns:` URIs
    /// (ignoring `turn:`, `stun:`, `stuns:`, and malformed entries).
    public static func extractTurnsHosts(from urls: [String]) -> [String] {
        var seen = Set<String>()
        var hosts: [String] = []

        for rawUrl in urls {
            let trimmed = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.lowercased().hasPrefix("turns:") else { continue }
            var remainder = String(trimmed.dropFirst("turns:".count))
            if remainder.hasPrefix("//") {
                remainder = String(remainder.dropFirst(2))
            }
            if let qIdx = remainder.firstIndex(where: { $0 == "?" || $0 == "#" || $0 == "/" }) {
                remainder = String(remainder[..<qIdx])
            }
            if let atIdx = remainder.lastIndex(of: "@") {
                remainder = String(remainder[remainder.index(after: atIdx)...])
            }
            remainder = remainder.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !remainder.isEmpty else { continue }

            let hostCandidate: String
            if remainder.hasPrefix("[") {
                guard let closeIdx = remainder.firstIndex(of: "]") else { continue }
                hostCandidate = String(remainder[remainder.index(after: remainder.startIndex)..<closeIdx])
            } else {
                let colonCount = remainder.filter { $0 == ":" }.count
                if colonCount == 1, let colonIdx = remainder.firstIndex(of: ":") {
                    hostCandidate = String(remainder[..<colonIdx])
                } else if colonCount == 0 {
                    hostCandidate = remainder
                } else {
                    continue
                }
            }

            let normalized = normalizeHost(hostCandidate)
            guard !normalized.isEmpty,
                  !normalized.contains(where: { $0.isWhitespace }) else {
                continue
            }
            if seen.insert(normalized).inserted {
                hosts.append(normalized)
            }
        }
        return hosts
    }

    /// Strictly evaluates a DER-encoded X.509 certificate (or full chain, leaf first)
    /// against Apple's iOS trust store using `SecPolicyCreateSSL(true, host)`.
    /// Always fails closed on empty input, malformed DER, missing host, wrong
    /// hostname, expired cert, or untrusted CA.
    public static func verify(
        derCertificateChain: [Data],
        allowedHosts: [String],
        extraIntermediates: [SecCertificate] = [],
        allowNetworkFetch: Bool = true
    ) -> VerificationResult {
        guard let leafData = derCertificateChain.first, !leafData.isEmpty else {
            return VerificationResult(trusted: false, matchedHost: nil, errorSummary: "Empty certificate chain")
        }
        let normalizedHosts = allowedHosts.map { normalizeHost($0) }.filter { !$0.isEmpty }
        guard !normalizedHosts.isEmpty else {
            return VerificationResult(trusted: false, matchedHost: nil, errorSummary: "No allowed TURNS hostnames")
        }
        guard let leafCert = SecCertificateCreateWithData(nil, leafData as CFData) else {
            return VerificationResult(trusted: false, matchedHost: nil, errorSummary: "Invalid DER leaf certificate")
        }

        var seenDer = Set<Data>([leafData])
        var certArray: [SecCertificate] = [leafCert]

        for extraData in derCertificateChain.dropFirst() {
            guard !extraData.isEmpty,
                  seenDer.insert(extraData).inserted,
                  let cert = SecCertificateCreateWithData(nil, extraData as CFData) else {
                continue
            }
            certArray.append(cert)
        }
        for cert in extraIntermediates {
            let der = SecCertificateCopyData(cert) as Data
            if seenDer.insert(der).inserted {
                certArray.append(cert)
            }
        }

        var lastError = "Untrusted TLS certificate"
        for host in normalizedHosts {
            let policy = SecPolicyCreateSSL(true, host as CFString)
            var trust: SecTrust?
            let status = SecTrustCreateWithCertificates(certArray as CFArray, policy, &trust)
            guard status == errSecSuccess, let validTrust = trust else {
                lastError = "SecTrustCreateWithCertificates failed (\(status))"
                continue
            }
            _ = SecTrustSetNetworkFetchAllowed(validTrust, allowNetworkFetch)
            var cfError: CFError?
            if SecTrustEvaluateWithError(validTrust, &cfError) {
                return VerificationResult(trusted: true, matchedHost: host, errorSummary: nil)
            }
            if let err = cfError {
                lastError = (err as Error).localizedDescription
            }
        }

        return VerificationResult(trusted: false, matchedHost: nil, errorSummary: lastError)
    }
}
