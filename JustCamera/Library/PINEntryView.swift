import SwiftUI

/// Copy of the iOS passcode screen on black. Portrait uses the system's proportions of the screen
/// height; landscape stacks the title over a smaller keypad at the bottom.
struct PINEntryView: View {
    let model: PINEntryModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            GeometryReader { geometry in
                let isEnabled = model.phase == .entering && !model.isThrottled(at: context.date)
                if geometry.size.width > geometry.size.height {
                    landscape(geometry, isEnabled: isEnabled, now: context.date)
                } else {
                    portrait(geometry, isEnabled: isEnabled, now: context.date)
                }
            }
            .ignoresSafeArea()
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .opacity(model.isRevealed ? 1 : 0)
        .animation(.easeOut(duration: 0.25), value: model.isRevealed)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.7), trigger: model.entry.count) { old, new in new > old }
        .sensoryFeedback(.error, trigger: model.rejections)
        .sensoryFeedback(.success, trigger: model.phase == .granted) { _, new in new }
    }

    /// Positions measured from the system passcode screen, as fractions of the screen height.
    private func portrait(_ geometry: GeometryProxy, isEnabled: Bool, now: Date) -> some View {
        let width = geometry.size.width
        let height = geometry.size.height
        let key = min(width * 0.2, 92)
        let row: CGFloat = 20
        let column: CGFloat = 24
        let keypadHeight = key * 4 + row * 3
        return ZStack {
            prompt(now: now)
                .position(x: width / 2, y: height * 0.224)
            PINKeypad(model: model, keySize: key, rowSpacing: row, columnSpacing: column, isEnabled: isEnabled)
                .position(x: width / 2, y: height * 0.354 + keypadHeight / 2)
            PINTrailingKey(model: model)
                .position(x: width / 2 + key + column, y: height * 0.91)
        }
    }

    private func landscape(_ geometry: GeometryProxy, isEnabled: Bool, now: Date) -> some View {
        VStack(spacing: 12) {
            prompt(now: now)
            PINKeypad(model: model, keySize: 56, rowSpacing: 10, columnSpacing: 14, isEnabled: isEnabled,
                      includesTrailingKey: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, geometry.safeAreaInsets.bottom + 8)
    }

    /// The title turns into a countdown while wrong codes are throttled.
    private func prompt(now: Date) -> some View {
        VStack(spacing: 18) {
            Group {
                if let retry = model.retryDate, retry > now {
                    Text(PINEntryPrompt.retryMessage(secondsLeft: retry.timeIntervalSince(now)))
                } else {
                    Text("Введите код-пароль")
                }
            }
            .font(.system(size: 21))
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(.horizontal, 24)
            .accessibilityAddTraits(.isHeader)
            PINDots(filled: model.entry.count)
                .modifier(Shake(travel: CGFloat(model.rejections)))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.42), value: model.rejections)
        }
    }
}

private struct PINDots: View {
    let filled: Int

    var body: some View {
        HStack(spacing: 24) {
            ForEach(0..<PINEntryModel.length, id: \.self) { index in
                Circle()
                    .strokeBorder(.white, lineWidth: 1.5)
                    .background(Circle().fill(index < filled ? .white : .clear))
                    .frame(width: 13, height: 13)
            }
        }
        .animation(.easeOut(duration: 0.1), value: filled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Код-пароль")
        .accessibilityValue("Введено \(filled) из \(PINEntryModel.length)")
    }
}

/// Side-to-side shake that fades out; one full shake per step of `travel`.
private struct Shake: GeometryEffect {
    var travel: CGFloat
    var animatableData: CGFloat {
        get { travel }
        set { travel = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let progress = travel - travel.rounded(.down)
        let offset = 16 * (1 - progress) * sin(travel * .pi * 6)
        return ProjectionTransform(CGAffineTransform(translationX: offset, y: 0))
    }
}

#if DEBUG
#Preview("Ввод") { PINEntryView(model: .preview(entry: "12")) }
#Preview("Пауза после ошибок") { PINEntryView(model: .preview(retryIn: 95, allowsCancel: false)) }
#Preview("Landscape", traits: .landscapeLeft) { PINEntryView(model: .preview(entry: "123")) }
#endif
