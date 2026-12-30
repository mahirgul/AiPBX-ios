import SwiftUI

public struct ChatConversationRowView: View {
    public let conversation: ChatConversation

    public init(conversation: ChatConversation) {
        self.conversation = conversation
    }

    public var body: some View {
        HStack(spacing: 12) {
            AvatarView(name: conversation.displayTitle, size: 46, isGroup: conversation.isGroup)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(conversation.displayTitle)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    if conversation.isGroup {
                        Text(L("Group"))
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(AppTheme.brandSoft)
                            .foregroundColor(AppTheme.brand)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }

                    Spacer()

                    if let timeStr = conversation.lastMessageAt {
                        Text(formatDate(timeStr))
                            .font(.caption2.monospacedDigit())
                            .foregroundColor(.secondary)
                    }
                }

                HStack(spacing: 8) {
                    Text(conversation.displayLastMessageText ?? L("No messages yet"))
                        .font(.subheadline)
                        .foregroundColor(conversation.unreadCount > 0 ? .primary : .secondary)
                        .fontWeight(conversation.unreadCount > 0 ? .medium : .regular)
                        .lineLimit(1)

                    Spacer()

                    if conversation.unreadCount > 0 {
                        Text(conversation.unreadCount > 99 ? "99+" : "\(conversation.unreadCount)")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(AppTheme.brand)
                            .clipShape(Capsule())
                    }
                }
            }
        }
        .padding(.vertical, 3)
    }

    private func formatDate(_ raw: String) -> String {
        let parts = raw.split(separator: " ")
        if parts.count >= 2 {
            let timeParts = parts[1].split(separator: ":")
            if timeParts.count >= 2 {
                return "\(timeParts[0]):\(timeParts[1])"
            }
        }
        return raw
    }
}
