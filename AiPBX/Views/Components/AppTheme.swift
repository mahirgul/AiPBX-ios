import SwiftUI
import UIKit

// MARK: - Design Tokens

/// Canonical AiPBX iOS visual system — one cohesive, minimalist softphone template shared
/// across every tab, list, modal, and subpage in both Light and Dark Mode.
public enum AppTheme {
    private static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }

    // Brand & Semantic Accents
    public static let brand = dynamic(
        light: UIColor(red: 0.133, green: 0.392, blue: 0.898, alpha: 1.0), // #2264E5
        dark: UIColor(red: 0.310, green: 0.569, blue: 1.000, alpha: 1.0)   // #4F91FF
    )
    public static let brandSoft = dynamic(
        light: UIColor(red: 0.133, green: 0.392, blue: 0.898, alpha: 0.11),
        dark: UIColor(red: 0.310, green: 0.569, blue: 1.000, alpha: 0.18)
    )
    public static let callGreen = dynamic(
        light: UIColor(red: 0.086, green: 0.639, blue: 0.290, alpha: 1.0), // #16A34A
        dark: UIColor(red: 0.133, green: 0.773, blue: 0.369, alpha: 1.0)   // #22C55E
    )
    public static let callGreenSoft = dynamic(
        light: UIColor(red: 0.086, green: 0.639, blue: 0.290, alpha: 0.12),
        dark: UIColor(red: 0.133, green: 0.773, blue: 0.369, alpha: 0.18)
    )
    public static let dangerRed = dynamic(
        light: UIColor(red: 0.863, green: 0.149, blue: 0.149, alpha: 1.0), // #DC2626
        dark: UIColor(red: 0.973, green: 0.443, blue: 0.443, alpha: 1.0)   // #F87171
    )
    public static let dangerRedSoft = dynamic(
        light: UIColor(red: 0.863, green: 0.149, blue: 0.149, alpha: 0.11),
        dark: UIColor(red: 0.973, green: 0.443, blue: 0.443, alpha: 0.18)
    )
    public static let warningAmber = dynamic(
        light: UIColor(red: 0.851, green: 0.467, blue: 0.024, alpha: 1.0), // #D97706
        dark: UIColor(red: 0.984, green: 0.749, blue: 0.141, alpha: 1.0)   // #FBBF24
    )
    public static let warningAmberSoft = dynamic(
        light: UIColor(red: 0.851, green: 0.467, blue: 0.024, alpha: 0.12),
        dark: UIColor(red: 0.984, green: 0.749, blue: 0.141, alpha: 0.18)
    )

    // Surfaces & Chrome
    public static let canvas = Color(.systemBackground)
    public static let groupedCanvas = dynamic(
        light: UIColor(red: 0.957, green: 0.965, blue: 0.980, alpha: 1.0), // #F4F6FA
        dark: UIColor(red: 0.059, green: 0.067, blue: 0.090, alpha: 1.0)   // #0F1117
    )
    public static let chromeSurface = dynamic(
        light: UIColor.systemBackground,
        dark: UIColor(red: 0.075, green: 0.086, blue: 0.118, alpha: 1.0)   // #13161E
    )
    public static let cardSurface = dynamic(
        light: UIColor.systemBackground,
        dark: UIColor(red: 0.110, green: 0.125, blue: 0.169, alpha: 1.0)   // #1C202B
    )
    public static let cardBorder = dynamic(
        light: UIColor(red: 0.882, green: 0.906, blue: 0.941, alpha: 1.0), // #E1E7F0
        dark: UIColor(white: 1.0, alpha: 0.09)
    )
    public static let cardShadow = dynamic(
        light: UIColor(red: 0.059, green: 0.090, blue: 0.165, alpha: 0.045),
        dark: UIColor(white: 0.0, alpha: 0.25)
    )
    public static let divider = dynamic(
        light: UIColor(red: 0.894, green: 0.914, blue: 0.945, alpha: 1.0), // #E4E9F1
        dark: UIColor(white: 1.0, alpha: 0.10)
    )

    // Inputs, Chips & Controls
    public static let controlFill = dynamic(
        light: UIColor(red: 0.941, green: 0.953, blue: 0.973, alpha: 1.0), // #F0F3F8
        dark: UIColor(red: 0.141, green: 0.161, blue: 0.212, alpha: 1.0)   // #242936
    )
    public static let segmentSelected = dynamic(
        light: UIColor.systemBackground,
        dark: UIColor(red: 0.204, green: 0.231, blue: 0.302, alpha: 1.0)   // #343B4D
    )

    // Tactile Circular Dial Keypad (elevated card surface on groupedCanvas)
    public static let keypadFill = cardSurface
    public static let keypadPressed = dynamic(
        light: UIColor(red: 0.890, green: 0.922, blue: 0.969, alpha: 1.0), // #E3EBF7
        dark: UIColor(red: 0.196, green: 0.227, blue: 0.306, alpha: 1.0)   // #323A4E
    )
    public static let keypadBorder = cardBorder

    // Layout Metrics
    public static let topBarHeight: CGFloat = 52
    public static let bottomBarHeight: CGFloat = 56
    public static let cardRadius: CGFloat = 14
    public static let horizontalPadding: CGFloat = 16

    public static func statusColor(for status: ConnectionStatus) -> Color {
        switch status {
        case .connected: return callGreen
        case .connecting: return warningAmber
        case .disconnected: return dangerRed
        }
    }

    public static func lightHaptic() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
    }
}

// MARK: - App Shell Tabs & Typed Navigation Routes

public enum AppTab: Int, CaseIterable, Identifiable {
    case keypad = 0
    case history = 1
    case contacts = 2
    case chat = 3
    case pbx = 4

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .keypad: return L("Keypad")
        case .history: return L("History")
        case .contacts: return L("Contacts")
        case .chat: return L("Chat")
        case .pbx: return L("PBX")
        }
    }

    public var icon: String {
        switch self {
        case .keypad: return "circle.grid.3x3"
        case .history: return "clock"
        case .contacts: return "person.2"
        case .chat: return "bubble.left.and.bubble.right"
        case .pbx: return "slider.horizontal.3"
        }
    }

    public var activeIcon: String {
        switch self {
        case .keypad: return "circle.grid.3x3.fill"
        case .history: return "clock.fill"
        case .contacts: return "person.2.fill"
        case .chat: return "bubble.left.and.bubble.right.fill"
        case .pbx: return "slider.horizontal.3"
        }
    }
}

public enum AppRoute: Hashable {
    case voicemail
    case chatRoom(ChatConversation)
    case externalThread(channel: String, threadId: String, initialThread: ExternalThread?)
    case agent
    case logs
}

// MARK: - Pure Dialer Helpers (Unit-Tested)

public enum DialerLogic {
    /// Returns the most recent dialable party from call history (preferring outgoing calls first)
    /// so tapping Call on an empty keypad behaves like native iOS Phone / Yeastar Linkus redial.
    public static func lastRedialNumber(from history: [CallRecord]) -> String? {
        if let lastOut = history.first(where: {
            $0.direction.lowercased() == "out" && !$0.party.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            return lastOut.party.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let anyRecent = history.first(where: {
            !$0.party.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            return anyRecent.party.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    /// Finds the closest matching company contact for the digits currently typed on the keypad.
    public static func matchingContact(for query: String, in contacts: [ContactItem]) -> ContactItem? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let exact = contacts.first(where: { $0.extensionNumber == trimmed }) {
            return exact
        }
        if let prefix = contacts.first(where: { $0.extensionNumber.hasPrefix(trimmed) }) {
            return prefix
        }
        return nil
    }
}

// MARK: - Shared Reusable UI Building Blocks

/// Canonical circular icon button used identically across Contacts, History, Voicemail,
/// Keypad side actions, Top Bar, and Chat rows so every screen shares the same tactile button style.
public struct AppCircleActionButton: View {
    public enum Tone {
        case brand
        case callGreen
        case danger
        case warning
        case neutral

        var foreground: Color {
            switch self {
            case .brand: return AppTheme.brand
            case .callGreen: return AppTheme.callGreen
            case .danger: return AppTheme.dangerRed
            case .warning: return AppTheme.warningAmber
            case .neutral: return .primary
            }
        }

        var background: Color {
            switch self {
            case .brand: return AppTheme.brandSoft
            case .callGreen: return AppTheme.callGreenSoft
            case .danger: return AppTheme.dangerRedSoft
            case .warning: return AppTheme.warningAmberSoft
            case .neutral: return AppTheme.controlFill
            }
        }

        var border: Color {
            switch self {
            case .brand: return AppTheme.brand.opacity(0.18)
            case .callGreen: return AppTheme.callGreen.opacity(0.18)
            case .danger: return AppTheme.dangerRed.opacity(0.18)
            case .warning: return AppTheme.warningAmber.opacity(0.22)
            case .neutral: return AppTheme.cardBorder
            }
        }
    }

    public let systemName: String
    public let tone: Tone
    public let size: CGFloat
    public let iconSize: CGFloat
    public let accessibilityText: String
    public let isDisabled: Bool
    public let action: () -> Void

    public init(
        systemName: String,
        tone: Tone = .brand,
        size: CGFloat = 34,
        iconSize: CGFloat = 14,
        accessibilityText: String,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.systemName = systemName
        self.tone = tone
        self.size = size
        self.iconSize = iconSize
        self.accessibilityText = accessibilityText
        self.isDisabled = isDisabled
        self.action = action
    }

    public var body: some View {
        Button(action: {
            AppTheme.lightHaptic()
            action()
        }) {
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundColor(isDisabled ? .secondary.opacity(0.45) : tone.foreground)
                .frame(width: size, height: size)
                .background(Circle().fill(isDisabled ? AppTheme.controlFill : tone.background))
                .overlay(Circle().stroke(isDisabled ? AppTheme.cardBorder : tone.border, lineWidth: 0.5))
        }
        .buttonStyle(.borderless)
        .disabled(isDisabled)
        .accessibilityLabel(accessibilityText)
    }
}

/// Unified elevated card container used on PBX, Agent, Login, and Status surfaces.
public struct AppCardSurface<Content: View>: View {
    public let padding: CGFloat
    private let content: Content

    public init(padding: CGFloat = 14, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    public var body: some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                    .fill(AppTheme.cardSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                            .stroke(AppTheme.cardBorder, lineWidth: 0.5)
                    )
                    .shadow(color: AppTheme.cardShadow, radius: 4, y: 1.5)
            )
    }
}

/// Pinned white filter/search band directly below `AppTopBar`, keeping History, Contacts,
/// Chat, and Logs visually unified with zero jumping between screens.
public struct AppSubheaderBar<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                content
            }
            .padding(.horizontal, AppTheme.horizontalPadding)
            .padding(.vertical, 10)
            .background(AppTheme.chromeSurface)

            Rectangle()
                .fill(AppTheme.divider)
                .frame(height: 0.5)
        }
    }
}

public struct SegmentedOption: Identifiable, Hashable {
    public let id: String
    public let title: String
    public let badge: Int

    public init(id: String, title: String, badge: Int = 0) {
        self.id = id
        self.title = title
        self.badge = badge
    }
}

/// Clean fixed segmented pill bar shared across History, Contacts, Chat, and Logs.
public struct SegmentedPillBar: View {
    public let options: [SegmentedOption]
    @Binding public var selection: String

    public init(options: [SegmentedOption], selection: Binding<String>) {
        self.options = options
        self._selection = selection
    }

    public var body: some View {
        HStack(spacing: 4) {
            ForEach(options) { option in
                let isSelected = selection == option.id
                Button(action: {
                    if selection != option.id {
                        AppTheme.lightHaptic()
                        withAnimation(.easeInOut(duration: 0.18)) {
                            selection = option.id
                        }
                    }
                }) {
                    HStack(spacing: 4) {
                        Text(option.title)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)

                        if option.badge > 0 {
                            Text(option.badge > 99 ? "99+" : "\(option.badge)")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(AppTheme.dangerRed)
                                .clipShape(Capsule())
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? AppTheme.segmentSelected : Color.clear)
                            .shadow(color: isSelected ? Color.black.opacity(0.06) : .clear, radius: 2, y: 1)
                    )
                    .foregroundColor(isSelected ? AppTheme.brand : .secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(AppTheme.controlFill)
        )
    }
}

/// Calm, consistent empty state medallion used across History, Contacts, Chat, Voicemail, and Logs.
public struct EmptyStateView: View {
    public let icon: String
    public let title: String
    public let subtitle: String?

    public init(icon: String, title: String, subtitle: String? = nil) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
    }

    public var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(AppTheme.cardSurface)
                    .frame(width: 68, height: 68)
                    .overlay(Circle().stroke(AppTheme.cardBorder, lineWidth: 0.5))
                    .shadow(color: AppTheme.cardShadow, radius: 4, y: 1.5)
                Image(systemName: icon)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundColor(.secondary.opacity(0.75))
            }

            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            if let subtitle = subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.footnote)
                    .foregroundColor(.secondary.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 24)
    }
}
