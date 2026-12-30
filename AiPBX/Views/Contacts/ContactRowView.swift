import SwiftUI

public struct ContactRowView: View {
    public let contact: ContactItem
    public let onCall: () -> Void
    public let onVideoCall: (() -> Void)?
    public let onChat: () -> Void

    public init(contact: ContactItem, onCall: @escaping () -> Void, onVideoCall: (() -> Void)? = nil, onChat: @escaping () -> Void) {
        self.contact = contact
        self.onCall = onCall
        self.onVideoCall = onVideoCall
        self.onChat = onChat
    }

    private var isDeviceContact: Bool {
        contact.role == "device"
    }

    public var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                AvatarView(name: contact.name, size: 42)

                if !isDeviceContact {
                    Circle()
                        .fill(contact.isOnline ? AppTheme.callGreen : Color.secondary.opacity(0.45))
                        .frame(width: 11, height: 11)
                        .overlay(Circle().stroke(AppTheme.cardSurface, lineWidth: 2))
                        .offset(x: 1, y: 1)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(contact.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)

                    if let role = contact.role, !role.isEmpty, !isDeviceContact {
                        RoleBadgeView(role: role, name: contact.roleName)
                    }
                }

                if isDeviceContact {
                    Text(contact.extensionNumber)
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                } else {
                    HStack(spacing: 5) {
                        Text(contact.extensionNumber)
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.secondary)
                            .lineLimit(1)

                        Text("·")
                            .font(.caption2)
                            .foregroundColor(.secondary.opacity(0.7))

                        Text(contact.isOnline ? L("Online") : L("Offline"))
                            .font(.caption.weight(contact.isOnline ? .medium : .regular))
                            .foregroundColor(contact.isOnline ? AppTheme.callGreen : .secondary.opacity(0.8))
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 7) {
                if !isDeviceContact {
                    AppCircleActionButton(
                        systemName: "bubble.left.fill",
                        tone: .brand,
                        accessibilityText: L("Chat"),
                        action: onChat
                    )
                }

                if let onVideoCall = onVideoCall {
                    AppCircleActionButton(
                        systemName: "video.fill",
                        tone: .brand,
                        accessibilityText: L("Video call"),
                        action: onVideoCall
                    )
                }

                AppCircleActionButton(
                    systemName: "phone.fill",
                    tone: .callGreen,
                    accessibilityText: L("Call"),
                    action: onCall
                )
            }
            .fixedSize()
        }
        .padding(.vertical, 3)
    }
}
