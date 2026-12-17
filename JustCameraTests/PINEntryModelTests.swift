import Foundation
import Testing
@testable import TestCamera

@MainActor
struct PINEntryModelTests {
    private func makeModel(allowsCancel: Bool = true, retry: Date? = nil) -> PINEntryModel {
        PINEntryModel(allowsCancel: allowsCancel, check: { _ in .rejected }, retryDate: { retry })
    }

    @Test func digitsAppendAndDelete() {
        let model = makeModel()
        model.append(1)
        model.append(2)
        model.deleteLast()
        #expect(model.entry == "1")
        #expect(model.phase == .entering)
    }

    @Test func fourthDigitStartsCheck() {
        let model = makeModel()
        [1, 2, 3, 4].forEach(model.append)
        #expect(model.entry == "1234")
        #expect(model.phase == .checking)
        model.append(5)
        model.deleteLast()
        #expect(model.entry == "1234")
    }

    @Test func throttleIgnoresInput() {
        let model = makeModel(retry: .now.addingTimeInterval(60))
        model.append(1)
        #expect(model.entry.isEmpty)
        #expect(model.isThrottled(at: .now))
    }

    @Test func cancelOnlyWhenAllowedAndEmpty() {
        var cancels = 0
        let model = makeModel()
        model.onCancel = { cancels += 1 }
        model.append(1)
        model.cancel()
        model.deleteLast()
        model.cancel()
        #expect(cancels == 1)

        let locked = makeModel(allowsCancel: false)
        locked.onCancel = { cancels += 1 }
        locked.cancel()
        #expect(cancels == 1)
    }

    @Test func retryMessage() {
        #expect(PINEntryPrompt.retryMessage(secondsLeft: 0.2) == "Повторите через 1 с")
        #expect(PINEntryPrompt.retryMessage(secondsLeft: 41.5) == "Повторите через 42 с")
        #expect(PINEntryPrompt.retryMessage(secondsLeft: 60) == "Повторите через 1 мин")
        #expect(PINEntryPrompt.retryMessage(secondsLeft: 95) == "Повторите через 2 мин")
    }
}
