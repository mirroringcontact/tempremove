import Foundation
import Observation

/// State of the PIN screen: typed digits, the check in flight, rejections and the throttle pause.
@MainActor @Observable
final class PINEntryModel {
    enum Phase: Equatable {
        case entering
        case checking
        case rejected
        case granted
    }

    static let length = 4

    private(set) var entry = ""
    private(set) var phase: Phase = .entering
    private(set) var retryDate: Date?
    /// Grows with every wrong code; the view shakes the dots on each change.
    private(set) var rejections = 0
    private(set) var showsError = false
    /// Keys and title are on screen. Set by the host once the layout has settled.
    var isRevealed = false
    let allowsCancel: Bool
    @ObservationIgnored var onGranted: ((ProfileID) -> Void)?
    @ObservationIgnored var onCancel: (() -> Void)?

    @ObservationIgnored private let check: (String) async -> AccessSession.Attempt
    @ObservationIgnored private let currentRetryDate: () -> Date?

    init(allowsCancel: Bool,
         check: @escaping (String) async -> AccessSession.Attempt,
         retryDate: @escaping () -> Date?) {
        self.allowsCancel = allowsCancel
        self.check = check
        self.currentRetryDate = retryDate
        self.retryDate = retryDate()
    }

    convenience init(access: AccessSession, allowsCancel: Bool) {
        self.init(allowsCancel: allowsCancel,
                  check: { [weak access] pin in await access?.submit(pin: pin) ?? .rejected },
                  retryDate: { [weak access] in access?.retryDate() })
    }

    func isThrottled(at date: Date) -> Bool {
        retryDate.map { $0 > date } ?? false
    }

    func append(_ digit: Int) {
        retryDate = currentRetryDate()
        guard phase == .entering, !isThrottled(at: .now), entry.count < Self.length else { return }
        showsError = false
        entry.append(String(digit))
        guard entry.count == Self.length else { return }
        submit(entry)
    }

    func deleteLast() {
        guard phase == .entering, !entry.isEmpty else { return }
        entry.removeLast()
    }

    func cancel() {
        guard allowsCancel, phase == .entering, entry.isEmpty else { return }
        onCancel?()
    }

    private func submit(_ pin: String) {
        phase = .checking
        Task { [weak self] in
            guard let self else { return }
            switch await check(pin) {
            case .granted(let profile):
                grant(profile)
            case .rejected:
                reject()
            case .throttled(let until):
                reject()
                retryDate = until
            }
        }
    }

    private func reject() {
        retryDate = currentRetryDate()
        phase = .rejected
        rejections += 1
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.45))
            guard let self, phase == .rejected else { return }
            entry = ""
            showsError = true
            phase = .entering
        }
    }

    /// Dots turn green, keys drop away, then the host closes the screen.
    private func grant(_ profile: ProfileID) {
        phase = .granted
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.35))
            self?.isRevealed = false
            try? await Task.sleep(for: .seconds(0.45))
            self?.onGranted?(profile)
        }
    }
}

#if DEBUG
extension PINEntryModel {
    static func preview(entry: String = "", showsError: Bool = false, retryIn: TimeInterval? = nil,
                        allowsCancel: Bool = true) -> PINEntryModel {
        let retry = retryIn.map { Date.now.addingTimeInterval($0) }
        let model = PINEntryModel(allowsCancel: allowsCancel, check: { _ in .rejected },
                                  retryDate: { retry.flatMap { $0 > .now ? $0 : nil } })
        model.entry = entry
        model.showsError = showsError
        model.isRevealed = true
        return model
    }
}
#endif
