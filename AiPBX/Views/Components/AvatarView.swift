import SwiftUI

public struct AvatarView: View {
    public let name: String
    public let size: CGFloat
    public var isGroup: Bool = false

    /// Calm, cohesive enterprise palette (no jarring neon tones).
    private static let palette: [Color] = [
        Color(red: 0.16, green: 0.45, blue: 0.88), // Royal Blue
        Color(red: 0.08, green: 0.62, blue: 0.58), // Teal
        Color(red: 0.36, green: 0.42, blue: 0.84), // Indigo
        Color(red: 0.16, green: 0.60, blue: 0.38), // Emerald
        Color(red: 0.80, green: 0.46, blue: 0.16), // Warm Amber
        Color(red: 0.78, green: 0.31, blue: 0.39)  // Rose Slate
    ]

    public init(name: String, size: CGFloat = 40, isGroup: Bool = false) {
        self.name = name
        self.size = size
        self.isGroup = isGroup
    }

    private var initials: String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { return "?" }
        let parts = clean.split(separator: " ")
        if parts.count >= 2, let first = parts[0].first, let second = parts[1].first {
            return "\(first)\(second)".uppercased()
        }
        return String(clean.prefix(1)).uppercased()
    }

    private var backgroundColor: Color {
        if isGroup {
            return Color(red: 0.27, green: 0.39, blue: 0.84)
        }
        // Deterministic DJB2-style hash so avatar colors stay consistent across app launches
        var hash: UInt64 = 5381
        for byte in name.lowercased().utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return Self.palette[Int(hash % UInt64(Self.palette.count))]
    }

    public var body: some View {
        ZStack {
            Circle()
                .fill(backgroundColor.gradient)
                .frame(width: size, height: size)

            if isGroup {
                Image(systemName: "person.2.fill")
                    .font(.system(size: size * 0.38, weight: .semibold))
                    .foregroundColor(.white)
            } else {
                Text(initials)
                    .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
            }
        }
    }
}
