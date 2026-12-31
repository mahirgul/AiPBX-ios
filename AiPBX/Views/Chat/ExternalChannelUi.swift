import SwiftUI
import Foundation

/// Maps canonical external channel icon keywords and hex colors to iOS SF Symbols and SwiftUI Colors.
public enum ExternalChannelUi {

    public static func symbolName(for iconKey: String?) -> String {
        switch (iconKey ?? "").lowercased() {
        case "whatsapp":
            return "phone.bubble.left.fill"
        case "telegram":
            return "paperplane.fill"
        case "messenger":
            return "bolt.horizontal.circle.fill"
        case "sms":
            return "text.bubble.fill"
        default:
            return "bubble.left.fill"
        }
    }

    public static func color(hex: String?, iconKey: String? = nil) -> Color {
        if let hex = hex, let parsed = parseHexColor(hex) {
            return parsed
        }
        switch (iconKey ?? "").lowercased() {
        case "whatsapp":
            return Color(red: 0.145, green: 0.827, blue: 0.400) // #25D366
        case "telegram":
            return Color(red: 0.000, green: 0.533, blue: 0.800) // #0088CC
        case "messenger":
            return Color(red: 0.000, green: 0.518, blue: 1.000) // #0084FF
        case "sms":
            return Color(red: 0.055, green: 0.647, blue: 0.643) // #0EA5A4
        default:
            return Color(red: 0.145, green: 0.388, blue: 0.922) // #2563EB
        }
    }

    public static func parseHexColor(_ raw: String) -> Color? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return nil
        }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }

    public static func newRequestNonce() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    public static func shortTimestamp(_ raw: String?) -> String {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return ""
        }
        if trimmed.count >= 16 {
            let idx10 = trimmed.index(trimmed.startIndex, offsetBy: 10)
            let sep = trimmed[idx10]
            if sep == " " || sep == "T" {
                let start = trimmed.index(trimmed.startIndex, offsetBy: 11)
                let end = trimmed.index(trimmed.startIndex, offsetBy: 16)
                return String(trimmed[start..<end])
            }
        }
        return String(trimmed.prefix(16))
    }

    public static func countTemplatePlaceholders(_ body: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: #"\{\{(\d+)\}\}"#) else {
            return 0
        }
        let range = NSRange(body.startIndex..., in: body)
        var highest = 0
        for match in regex.matches(in: body, range: range) {
            if match.numberOfRanges >= 2,
               let r = Range(match.range(at: 1), in: body),
               let n = Int(body[r]), n > highest {
                highest = n
            }
        }
        return highest
    }

    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "gif"]
    private static let audioExtensions: Set<String> = ["ogg", "oga", "mp3", "m4a", "aac", "opus", "wav"]

    public static func isImageMedia(msgType: String?, filename: String?) -> Bool {
        let kind = (msgType ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if kind == "image" || kind == "sticker" { return true }
        let ext = (filename as NSString?)?.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return !ext.isEmpty && imageExtensions.contains(ext)
    }

    public static func isAudioMedia(msgType: String?, filename: String?) -> Bool {
        let kind = (msgType ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if kind == "audio" || kind == "voice" { return true }
        let ext = (filename as NSString?)?.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return !ext.isEmpty && audioExtensions.contains(ext)
    }

    public static func formatRecordingDuration(_ totalSeconds: Int) -> String {
        let safe = max(0, totalSeconds)
        return String(format: "%02d:%02d", safe / 60, safe % 60)
    }

    public struct ThreadAccess: Equatable {
        public let supportsQueue: Bool
        public let isMine: Bool
        public let isUnassigned: Bool
        public let isClosed: Bool
        public let canWrite: Bool
        public let canClaim: Bool
    }

    /// Computes external-thread ownership and composer/claim permissions without exposing
    /// write or claim controls before channel capabilities and thread state are loaded.
    public static func threadAccess(
        readOnly: Bool,
        channelInfo: ExternalChannelInfo?,
        thread: ExternalThread?,
        myUserId: Int
    ) -> ThreadAccess {
        guard let ch = channelInfo else {
            return ThreadAccess(
                supportsQueue: false,
                isMine: false,
                isUnassigned: false,
                isClosed: false,
                canWrite: false,
                canClaim: false
            )
        }
        let supportsQueue = ch.supports("claim")
            || ch.supports("transfer")
            || ch.supports("release")
            || ch.supports("close")
        guard let t = thread else {
            return ThreadAccess(
                supportsQueue: supportsQueue,
                isMine: false,
                isUnassigned: false,
                isClosed: false,
                canWrite: false,
                canClaim: false
            )
        }
        let isMine = !supportsQueue || (t.status == "assigned" && (myUserId <= 0 || t.assignedUserId == myUserId))
        let isUnassigned = supportsQueue && t.status == "unassigned"
        let isClosed = supportsQueue && t.status == "closed"
        let canWrite = !readOnly && isMine && !isClosed && t.windowOpen
        let canClaim = !readOnly && ch.supports("claim") && isUnassigned
        return ThreadAccess(
            supportsQueue: supportsQueue,
            isMine: isMine,
            isUnassigned: isUnassigned,
            isClosed: isClosed,
            canWrite: canWrite,
            canClaim: canClaim
        )
    }

    public static func formatEventText(_ evt: ExternalEvent) -> String {
        let actor = evt.actor.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = evt.target.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackActor = actor.isEmpty ? L("Agent") : actor
        let base: String
        switch evt.eventType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "claimed":
            base = L("%@ claimed the conversation", fallbackActor)
        case "transferred":
            let fallbackTarget = target.isEmpty ? L("Agent") : target
            base = L("%@ transferred to %@", fallbackActor, fallbackTarget)
        case "released":
            base = L("%@ released to queue", fallbackActor)
        case "closed":
            base = L("%@ closed the conversation", fallbackActor)
        case "reopened":
            base = L("Conversation reopened")
        default:
            var parts: [String] = []
            if !actor.isEmpty { parts.append(actor) }
            if !evt.eventType.isEmpty { parts.append(evt.eventType.replacingOccurrences(of: "_", with: " ")) }
            if !target.isEmpty { parts.append("→ \(target)") }
            base = parts.joined(separator: " · ")
        }
        let ts = shortTimestamp(evt.createdAt)
        if !ts.isEmpty && !base.isEmpty {
            return "\(base) · \(ts)"
        }
        return base.isEmpty ? ts : base
    }
}
