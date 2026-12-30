import SwiftUI

public struct CallRecordRowView: View {
    public let call: CallRecord
    public let onCallBack: () -> Void
    public let onVideoCallBack: (() -> Void)?

    public init(call: CallRecord, onCallBack: @escaping () -> Void, onVideoCallBack: (() -> Void)? = nil) {
        self.call = call
        self.onCallBack = onCallBack
        self.onVideoCallBack = onVideoCallBack
    }

    private var directionStyle: (icon: String, fg: Color, bg: Color) {
        switch call.direction.lowercased() {
        case "missed":
            return ("phone.arrow.down.left.fill", AppTheme.dangerRed, AppTheme.dangerRedSoft)
        case "in":
            return ("phone.arrow.down.left", AppTheme.callGreen, AppTheme.callGreenSoft)
        case "out":
            return ("phone.arrow.up.right", AppTheme.brand, AppTheme.brandSoft)
        default:
            return ("phone.fill", .secondary, AppTheme.controlFill)
        }
    }

    public var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(directionStyle.bg)
                    .frame(width: 40, height: 40)

                Image(systemName: directionStyle.icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(directionStyle.fg)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(call.effectiveName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(call.direction.lowercased() == "missed" ? AppTheme.dangerRed : .primary)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Text(call.party)
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.secondary)
                        .lineLimit(1)

                    Text("·")
                        .font(.caption2)
                        .foregroundColor(.secondary)

                    Text(call.calldate)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)

                    if call.billsec > 0 {
                        Text("·")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Text(call.formattedDuration)
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 7) {
                if let onVideoCallBack = onVideoCallBack {
                    AppCircleActionButton(
                        systemName: "video.fill",
                        tone: .brand,
                        accessibilityText: L("Video call"),
                        action: onVideoCallBack
                    )
                }

                AppCircleActionButton(
                    systemName: "phone.fill",
                    tone: .callGreen,
                    accessibilityText: L("Call"),
                    action: onCallBack
                )
            }
            .fixedSize()
        }
        .padding(.vertical, 3)
    }
}
