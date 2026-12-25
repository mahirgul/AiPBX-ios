import SwiftUI

public struct ExternalThreadRowView: View {
    public let thread: ExternalThread

    public init(thread: ExternalThread) {
        self.thread = thread
    }

    private var badgeColor: Color {
        ExternalChannelUi.color(hex: thread.channelColor, iconKey: thread.channelIcon)
    }

    private var subtitleText: String {
        var parts: [String] = []
        let ch = (thread.channelLabel?.isEmpty == false) ? thread.channelLabel! : thread.channel
        if !ch.isEmpty { parts.append(ch) }
        if let acc = thread.accountLabel, !acc.isEmpty { parts.append(acc) }
        if let assigned = thread.assignedUserName, !assigned.isEmpty { parts.append(assigned) }
        return parts.joined(separator: " · ")
    }

    public var body: some View {
        HStack(spacing: 12) {
            // Peer avatar with colored provider icon badge
            ZStack(alignment: .bottomTrailing) {
                AvatarView(name: thread.displayPeerName, size: 48, isGroup: false)

                ZStack {
                    Circle()
                        .fill(badgeColor)
                        .frame(width: 20, height: 20)
                    Circle()
                        .stroke(Color(.systemBackground), lineWidth: 2)
                        .frame(width: 20, height: 20)
                    Image(systemName: ExternalChannelUi.symbolName(for: thread.channelIcon))
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(.white)
                }
                .offset(x: 2, y: 2)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(thread.displayPeerName)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    if thread.status == "unassigned" {
                        Text(L("Queue"))
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.18))
                            .foregroundColor(.orange)
                            .cornerRadius(4)
                    } else if thread.status == "closed" {
                        Text(L("Closed"))
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.18))
                            .foregroundColor(.secondary)
                            .cornerRadius(4)
                    }

                    Spacer()

                    let ts = ExternalChannelUi.shortTimestamp(thread.lastMessageAt)
                    if !ts.isEmpty {
                        Text(ts)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }

                if !subtitleText.isEmpty {
                    Text(subtitleText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                HStack {
                    Text((thread.lastPreview?.isEmpty == false) ? thread.lastPreview! : L("No messages yet"))
                        .font(.subheadline)
                        .foregroundColor(thread.unreadCount > 0 ? .primary : .secondary)
                        .fontWeight(thread.unreadCount > 0 ? .medium : .regular)
                        .lineLimit(1)

                    Spacer()

                    if thread.unreadCount > 0 {
                        Text("\(thread.unreadCount)")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(badgeColor)
                            .clipShape(Capsule())
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}
