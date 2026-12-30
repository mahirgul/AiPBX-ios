import SwiftUI

public struct KeypadButtonModel {
    public let digit: String
    public let letters: String
}

public enum DialKeypadStyle {
    case standard
    case darkOverlay
}

public struct DialKeypadView: View {
    public var buttonSize: CGFloat
    public var rowSpacing: CGFloat
    public var columnSpacing: CGFloat
    public var style: DialKeypadStyle
    public var onDigitTapped: (String) -> Void
    public var onZeroLongPress: (() -> Void)?

    private let keypadGrid: [[KeypadButtonModel]] = [
        [
            KeypadButtonModel(digit: "1", letters: ""),
            KeypadButtonModel(digit: "2", letters: "ABC"),
            KeypadButtonModel(digit: "3", letters: "DEF")
        ],
        [
            KeypadButtonModel(digit: "4", letters: "GHI"),
            KeypadButtonModel(digit: "5", letters: "JKL"),
            KeypadButtonModel(digit: "6", letters: "MNO")
        ],
        [
            KeypadButtonModel(digit: "7", letters: "PQRS"),
            KeypadButtonModel(digit: "8", letters: "TUV"),
            KeypadButtonModel(digit: "9", letters: "WXYZ")
        ],
        [
            KeypadButtonModel(digit: "*", letters: ""),
            KeypadButtonModel(digit: "0", letters: "+"),
            KeypadButtonModel(digit: "#", letters: "")
        ]
    ]

    public init(
        buttonSize: CGFloat = 70,
        rowSpacing: CGFloat = 14,
        columnSpacing: CGFloat = 24,
        style: DialKeypadStyle = .standard,
        onZeroLongPress: (() -> Void)? = nil,
        onDigitTapped: @escaping (String) -> Void
    ) {
        self.buttonSize = buttonSize
        self.rowSpacing = rowSpacing
        self.columnSpacing = columnSpacing
        self.style = style
        self.onZeroLongPress = onZeroLongPress
        self.onDigitTapped = onDigitTapped
    }

    private var digitFontSize: CGFloat {
        max(22, (buttonSize * 0.40).rounded())
    }

    private var lettersFontSize: CGFloat {
        max(9.5, (buttonSize * 0.14).rounded())
    }

    private var digitColor: Color {
        style == .darkOverlay ? .white : .primary
    }

    private var lettersColor: Color {
        style == .darkOverlay ? Color.white.opacity(0.68) : .secondary
    }

    public var body: some View {
        VStack(spacing: rowSpacing) {
            ForEach(0..<keypadGrid.count, id: \.self) { row in
                HStack(spacing: columnSpacing) {
                    ForEach(0..<self.keypadGrid[row].count, id: \.self) { col in
                        let item = self.keypadGrid[row][col]
                        keyButton(for: item)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func keyButton(for item: KeypadButtonModel) -> some View {
        let baseButton = Button(action: {
            AppTheme.lightHaptic()
            onDigitTapped(item.digit)
        }) {
            VStack(spacing: 1) {
                Text(item.digit)
                    .font(.system(size: digitFontSize, weight: .regular, design: .rounded))
                    .foregroundColor(digitColor)

                Text(item.letters.isEmpty ? " " : item.letters)
                    .font(.system(size: lettersFontSize, weight: .semibold))
                    .tracking(1.1)
                    .foregroundColor(lettersColor)
            }
            .frame(width: buttonSize, height: buttonSize)
        }
        .buttonStyle(KeypadButtonStyle(style: style))

        if item.digit == "0", let onZeroLongPress = onZeroLongPress {
            baseButton
                .highPriorityGesture(
                    LongPressGesture(minimumDuration: 0.45)
                        .onEnded { _ in
                            AppTheme.lightHaptic()
                            onZeroLongPress()
                        }
                )
        } else {
            baseButton
        }
    }
}

public struct KeypadButtonStyle: ButtonStyle {
    public var style: DialKeypadStyle

    public init(style: DialKeypadStyle = .standard) {
        self.style = style
    }

    public func makeBody(configuration: Configuration) -> some View {
        let fill: Color
        let border: Color
        switch style {
        case .standard:
            fill = configuration.isPressed ? AppTheme.keypadPressed : AppTheme.keypadFill
            border = AppTheme.keypadBorder
        case .darkOverlay:
            fill = configuration.isPressed ? Color.white.opacity(0.30) : Color.white.opacity(0.16)
            border = Color.white.opacity(0.14)
        }

        return configuration.label
            .background(
                Circle()
                    .fill(fill)
                    .shadow(
                        color: style == .standard ? AppTheme.cardShadow : .clear,
                        radius: configuration.isPressed ? 1 : 4,
                        y: configuration.isPressed ? 0.5 : 1.5
                    )
            )
            .overlay(Circle().stroke(border, lineWidth: 0.5))
            .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
            .animation(.easeOut(duration: 0.11), value: configuration.isPressed)
    }
}
