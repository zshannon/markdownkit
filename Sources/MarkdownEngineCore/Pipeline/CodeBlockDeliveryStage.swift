import EffectSwift

enum CodeBlockDelivery: Equatable, Sendable {
    case deliver
    case measure(ensuresLayout: Bool)
}

struct CodeBlockDeliveryStage: Equatable, Sendable {
    enum Change: Equatable, Sendable {
        case attach
        case codeBlocksMeasured(changed: Bool, ensuredLayout: Bool)
        case detach
        case layoutEnsured
        case measure
        case replay
        case request
    }

    var didEnsureLayout = false
    var hasSubscriber = false
    var isPending = false
    var needsReplay = true

    func receiving(
        _ change: Change?,
        holdsUpdates: Bool,
        isDue: Bool,
        isUpdating: Bool,
        widthChanged: Bool,
    ) -> (Self, CodeBlockDelivery?) {
        var next = self
        if widthChanged {
            next.didEnsureLayout = false
            next.isPending = hasSubscriber
        }
        if isDue, isPending, !holdsUpdates { return measuring() }
        switch change {
        case .attach:
            return (Self(didEnsureLayout: didEnsureLayout, hasSubscriber: true, isPending: true), nil)
        case let .codeBlocksMeasured(changed, ensuredLayout):
            next.didEnsureLayout = didEnsureLayout || ensuredLayout
            guard needsReplay || changed else { break }
            next.needsReplay = false
            return (next, .deliver)
        case .detach:
            return (Self(didEnsureLayout: didEnsureLayout), nil)
        case .layoutEnsured:
            next.didEnsureLayout = true
        case .measure:
            // A view update can scroll too, and the subscriber must not hear of it until SwiftUI is done.
            guard holdsUpdates || isUpdating else { return measuring() }
            next.isPending = hasSubscriber
        case .replay:
            next.isPending = hasSubscriber
            next.needsReplay = true
        case .request:
            next.isPending = hasSubscriber
        case nil:
            break
        }
        return (next, nil)
    }

    /// Another document invalidates every measurement, but not the subscriber.
    func resetting() -> Self {
        Self(hasSubscriber: hasSubscriber)
    }

    private func measuring() -> (Self, CodeBlockDelivery?) {
        guard hasSubscriber else { return (self, nil) }
        var next = self
        next.isPending = false
        return (next, .measure(ensuresLayout: !didEnsureLayout))
    }
}

extension CodeBlockDeliveryStage: PipeStageOwnership {
    var owns: String { "What the code block subscriber has yet to hear." }
}
