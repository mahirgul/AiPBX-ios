import SwiftUI

public struct DialerTabView: View {
    @EnvironmentObject private var appState: AppState
    @State private var dialedNumber: String = ""

    public let onOpenRoute: (AppRoute) -> Void
    public let onStatusTap: () -> Void

    public init(
        onOpenRoute: @escaping (AppRoute) -> Void = { _ in },
        onStatusTap: @escaping () -> Void = {}
    ) {
        self.onOpenRoute = onOpenRoute
        self.onStatusTap = onStatusTap
    }

    private var matchedContact: ContactItem? {
        DialerLogic.matchingContact(for: dialedNumber, in: appState.contacts)
    }

    private var isDndOn: Bool {
        appState.features?.dndEnabled ?? false
    }

    public var body: some View {
        VStack(spacing: 0) {
            AppTopBar(title: L("Keypad"), onStatusTap: onStatusTap) {
                TopBarIconButton(
                    systemName: "recordingtape",
                    tint: appState.newVoicemailCount > 0 ? AppTheme.brand : .primary,
                    background: appState.newVoicemailCount > 0 ? AppTheme.brandSoft : AppTheme.controlFill,
                    badgeCount: appState.newVoicemailCount,
                    accessibilityText: L("Voicemail")
                ) {
                    onOpenRoute(.voicemail)
                }
            }

            GeometryReader { geo in
                let h = geo.size.height
                let w = geo.size.width
                let isCompact = h < 580
                let keySize: CGFloat = min(74, max(52, floor((h - 210) / 5.0)))
                let rowSpacing: CGFloat = isCompact ? 11 : 15
                let colSpacing: CGFloat = min(28, max(18, floor((w - keySize * 3) / 4.2)))
                let callBtnSize: CGFloat = keySize
                let sideBtnSize: CGFloat = max(46, (keySize * 0.76).rounded())

                VStack(spacing: 0) {
                    Spacer(minLength: isCompact ? 6 : 14)

                    // Centered Dialed Number Display + Reserved Contact Match / DND Slot
                    VStack(spacing: 6) {
                        Text(dialedNumber.isEmpty ? L("Dial a Number") : dialedNumber)
                            .font(
                                dialedNumber.isEmpty
                                    ? Font.system(size: isCompact ? 20 : 22, weight: .regular)
                                    : Font.system(size: isCompact ? 30 : 34, weight: .medium, design: .rounded).monospacedDigit()
                            )
                            .foregroundColor(dialedNumber.isEmpty ? .secondary.opacity(0.5) : .primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.55)
                            .frame(maxWidth: .infinity)
                            .frame(height: isCompact ? 38 : 44)
                            .padding(.horizontal, 24)

                        // Fixed-height hint slot so the keypad never jumps vertically
                        ZStack {
                            if let contact = matchedContact {
                                Button(action: {
                                    AppTheme.lightHaptic()
                                    dialedNumber = contact.extensionNumber
                                }) {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(contact.isOnline ? AppTheme.callGreen : Color.secondary.opacity(0.5))
                                            .frame(width: 7, height: 7)
                                        Text(contact.name)
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(AppTheme.brand)
                                            .lineLimit(1)
                                        Text("· \(contact.extensionNumber)")
                                            .font(.caption.monospacedDigit())
                                            .foregroundColor(AppTheme.brand.opacity(0.8))
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 4)
                                    .background(Capsule().fill(AppTheme.brandSoft))
                                }
                                .buttonStyle(.plain)
                            } else if dialedNumber.isEmpty && isDndOn {
                                Button(action: onStatusTap) {
                                    HStack(spacing: 5) {
                                        Image(systemName: "moon.fill")
                                            .font(.system(size: 10, weight: .bold))
                                        Text(L("Do Not Disturb (DND)"))
                                            .font(.caption.weight(.semibold))
                                    }
                                    .foregroundColor(AppTheme.warningAmber)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 4)
                                    .background(Capsule().fill(AppTheme.warningAmberSoft))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .frame(height: 26)
                    }

                    Spacer(minLength: isCompact ? 8 : 14)

                    // Tactile Dial Keypad Matrix
                    DialKeypadView(
                        buttonSize: keySize,
                        rowSpacing: rowSpacing,
                        columnSpacing: colSpacing,
                        style: .standard,
                        onZeroLongPress: {
                            dialedNumber.append("+")
                        }
                    ) { digit in
                        dialedNumber.append(digit)
                    }

                    Spacer(minLength: isCompact ? 14 : 20)

                    // Perfectly Symmetric 3-Column Action Row Aligned Under *, 0, #
                    HStack(spacing: colSpacing) {
                        // Left Column: Video Call (when enabled)
                        Group {
                            if appState.isVideoCallsEnabled {
                                Button(action: {
                                    triggerVideoCall()
                                }) {
                                    ZStack {
                                        Circle()
                                            .fill(dialedNumber.isEmpty ? AppTheme.cardSurface : AppTheme.brandSoft)
                                            .frame(width: sideBtnSize, height: sideBtnSize)
                                            .shadow(color: AppTheme.cardShadow, radius: 4, y: 1.5)
                                            .overlay(
                                                Circle()
                                                    .stroke(dialedNumber.isEmpty ? AppTheme.cardBorder : AppTheme.brand.opacity(0.22), lineWidth: 0.5)
                                            )

                                        Image(systemName: "video.fill")
                                            .font(.system(size: isCompact ? 18 : 20, weight: .semibold))
                                            .foregroundColor(dialedNumber.isEmpty ? .secondary.opacity(0.45) : AppTheme.brand)
                                    }
                                }
                                .buttonStyle(.plain)
                                .disabled(dialedNumber.isEmpty)
                                .accessibilityLabel(L("Video call"))
                            } else {
                                Color.clear
                            }
                        }
                        .frame(width: keySize, height: callBtnSize)

                        // Center Column: Emerald Voice Call (redials last number if empty)
                        Button(action: {
                            triggerVoiceCall()
                        }) {
                            ZStack {
                                Circle()
                                    .fill(AppTheme.callGreen)
                                    .frame(width: callBtnSize, height: callBtnSize)
                                    .shadow(color: AppTheme.callGreen.opacity(0.32), radius: 10, y: 4)

                                Image(systemName: "phone.fill")
                                    .font(.system(size: isCompact ? 24 : 28, weight: .semibold))
                                    .foregroundColor(.white)
                            }
                        }
                        .buttonStyle(CallButtonPressStyle())
                        .frame(width: keySize, height: callBtnSize)
                        .accessibilityLabel(L("Call"))

                        // Right Column: Backspace (tap removes last digit, long-press clears all)
                        Group {
                            if !dialedNumber.isEmpty {
                                Button(action: {
                                    AppTheme.lightHaptic()
                                    if !dialedNumber.isEmpty {
                                        dialedNumber.removeLast()
                                    }
                                }) {
                                    ZStack {
                                        Circle()
                                            .fill(AppTheme.cardSurface)
                                            .frame(width: sideBtnSize, height: sideBtnSize)
                                            .shadow(color: AppTheme.cardShadow, radius: 4, y: 1.5)
                                            .overlay(Circle().stroke(AppTheme.cardBorder, lineWidth: 0.5))

                                        Image(systemName: "delete.left.fill")
                                            .font(.system(size: isCompact ? 18 : 20, weight: .medium))
                                            .foregroundColor(.secondary)
                                    }
                                }
                                .buttonStyle(.plain)
                                .highPriorityGesture(
                                    LongPressGesture(minimumDuration: 0.45)
                                        .onEnded { _ in
                                            AppTheme.lightHaptic()
                                            dialedNumber = ""
                                        }
                                )
                                .accessibilityLabel(L("Delete"))
                            } else {
                                Color.clear
                            }
                        }
                        .frame(width: keySize, height: callBtnSize)
                    }

                    Spacer(minLength: isCompact ? 14 : 22)
                }
                .frame(width: w, height: h)
            }
            .background(AppTheme.groupedCanvas)
        }
        .background(AppTheme.groupedCanvas)
    }

    private func triggerVoiceCall() {
        AppTheme.lightHaptic()
        let cleaned = dialedNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty {
            appState.makeCall(to: cleaned, withVideo: false)
        } else if let redial = DialerLogic.lastRedialNumber(from: appState.callHistory) {
            dialedNumber = redial
        }
    }

    private func triggerVideoCall() {
        AppTheme.lightHaptic()
        let cleaned = dialedNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        appState.makeCall(to: cleaned, withVideo: true)
    }
}

private struct CallButtonPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1.0)
            .opacity(configuration.isPressed ? 0.9 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
