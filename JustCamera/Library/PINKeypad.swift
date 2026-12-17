import SwiftUI

/// Digit grid of the iOS passcode screen. The Cancel / Delete key is placed by `PINEntryView`.
struct PINKeypad: View {
    let model: PINEntryModel
    let keySize: CGFloat
    let rowSpacing: CGFloat
    let columnSpacing: CGFloat
    let isEnabled: Bool
    /// Landscape puts Cancel / Delete into the grid; portrait draws it lower, like the system.
    var includesTrailingKey = false

    private let digits: [[Int?]] = [[1, 2, 3], [4, 5, 6], [7, 8, 9], [nil, 0, nil]]

    var body: some View {
        VStack(spacing: rowSpacing) {
            ForEach(0..<4, id: \.self) { row in
                HStack(spacing: columnSpacing) {
                    ForEach(0..<3, id: \.self) { column in
                        cell(row: row, column: column).frame(width: keySize, height: keySize)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func cell(row: Int, column: Int) -> some View {
        if let digit = digits[row][column] {
            PINDigitKey(digit: digit, size: keySize, isEnabled: isEnabled) { model.append(digit) }
        } else if includesTrailingKey, row == 3, column == 2 {
            PINTrailingKey(model: model)
        } else {
            Color.clear.accessibilityHidden(true)
        }
    }
}

/// Cancel while nothing is typed, Delete after that, plain text without a circle.
struct PINTrailingKey: View {
    let model: PINEntryModel

    var body: some View {
        if !model.entry.isEmpty {
            key("Удалить") { model.deleteLast() }
        } else if model.allowsCancel {
            key("Отменить") { model.cancel() }
        } else {
            Color.clear.accessibilityHidden(true)
        }
    }

    private func key(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 20))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }
}

/// Translucent round key with the digit and its letters. It fires on touch down, lights up white
/// while held and fades back, like the system keypad.
private struct PINDigitKey: View {
    let digit: Int
    let size: CGFloat
    let isEnabled: Bool
    let action: () -> Void
    @State private var isPressed = false

    private static let letters = [
        2: ("АБВГ", "ABC"), 3: ("ДЕЖЗ", "DEF"), 4: ("ИЙКЛ", "GHI"), 5: ("МНОП", "JKL"),
        6: ("РСТУ", "MNO"), 7: ("ФХЦЧ", "PQRS"), 8: ("ШЩЪЫ", "TUV"), 9: ("ЬЭЮЯ", "WXYZ")
    ]

    var body: some View {
        let pair = Self.letters[digit]
        VStack(spacing: -size * 0.05) {
            Text(verbatim: "\(digit)")
                .font(.system(size: size * 0.46))
            VStack(spacing: -size * 0.03) {
                Text(verbatim: pair?.0 ?? " ")
                Text(verbatim: pair?.1 ?? " ")
            }
            .font(.system(size: size * 0.125, weight: .bold))
            .tracking(1.6)
        }
        .offset(y: 2)
        .foregroundStyle(isPressed ? .black : .white)
        .frame(width: size, height: size)
        .background {
            Circle().fill(.white.opacity(isPressed ? 0.85 : 0.13))
            Circle().fill(LinearGradient(colors: [.white.opacity(0.16), .clear],
                                         startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.6)))
        }
        .overlay(Circle().strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
        .contentShape(.circle)
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard !isPressed else { return }
                isPressed = true
                action()
            }
            .onEnded { _ in
                withAnimation(.easeOut(duration: 0.45)) { isPressed = false }
            })
        .allowsHitTesting(isEnabled)
        .dynamicTypeSize(.large)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(digit)"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }
}
