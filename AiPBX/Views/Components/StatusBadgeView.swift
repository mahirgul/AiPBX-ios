import SwiftUI

public struct StatusBadgeView: View {
    public let isOnline: Bool
    public var showText: Bool = false

    public init(isOnline: Bool, showText: Bool = false) {
        self.isOnline = isOnline
        self.showText = showText
    }

    public var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(isOnline ? AppTheme.callGreen : Color.secondary.opacity(0.45))
                .frame(width: 8, height: 8)

            if showText {
                Text(isOnline ? L("Online") : L("Offline"))
                    .font(.caption2.weight(.medium))
                    .foregroundColor(isOnline ? AppTheme.callGreen : .secondary)
            }
        }
    }
}

public struct RoleBadgeView: View {
    public let role: String
    /// Display name from the server (role_name); the key is mapped when it is missing.
    public let name: String?

    public init(role: String, name: String? = nil) {
        self.role = role
        self.name = name
    }

    private var displayRole: String {
        if let name = name, !name.isEmpty { return name }
        switch role.lowercased() {
        case "admin": return L("Admin")
        case "cc_agent": return L("Agent")
        case "standard_user": return L("Standard")
        case "user": return L("User")
        default: return role.capitalized
        }
    }

    private var badgeColor: Color {
        switch role.lowercased() {
        case "admin": return AppTheme.brand
        case "cc_agent": return Color(red: 0.36, green: 0.42, blue: 0.84)
        default: return Color(.secondaryLabel)
        }
    }

    private var badgeFill: Color {
        switch role.lowercased() {
        case "admin": return AppTheme.brandSoft
        case "cc_agent": return Color(red: 0.36, green: 0.42, blue: 0.84).opacity(0.12)
        default: return AppTheme.controlFill
        }
    }

    public var body: some View {
        Text(displayRole)
            .font(.system(size: 10, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(badgeFill)
            .foregroundColor(badgeColor)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}
