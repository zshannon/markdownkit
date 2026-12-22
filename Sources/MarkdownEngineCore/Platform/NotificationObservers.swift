import Foundation

/// Block-based notification observers, removed once nothing holds this. An owner on the main actor can't
/// remove them in its own `deinit`, which runs anywhere, because their tokens aren't `Sendable`.
final class NotificationObservers {
    private let tokens: [any NSObjectProtocol]

    init(_ tokens: [any NSObjectProtocol]) {
        self.tokens = tokens
    }

    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
}
