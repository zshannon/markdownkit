import EffectSwift

/// Views to bring up to date with the committed session.
struct PresentationWork: Equatable, Sendable {
    /// Which annotation overlays to put back over their text.
    enum Annotations: Sendable {
        case all
        case none
        case visible

        func merging(_ other: Self) -> Self {
            switch (self, other) {
            case (.all, _), (_, .all): .all
            case (.none, .none): .none
            case (.visible, _), (_, .visible): .visible
            }
        }
    }

    var annotations = Annotations.none
    /// The views registered directives show in place of their source.
    var components = false
    var controller = false
    var isEmpty: Bool { self == Self() }
    var tables = false

    func merging(_ other: Self) -> Self {
        Self(
            annotations: annotations.merging(other.annotations),
            components: components || other.components,
            controller: controller || other.controller,
            tables: tables || other.tables,
        )
    }
}

/// One main-actor turn delivers everything invalidated during a view update.
struct PresentationFlushStage: Equatable, Sendable {
    var pending = PresentationWork()

    /// The controller hears of a changed session at once, unless SwiftUI is updating the editor.
    func receiving(
        _ work: PresentationWork?,
        contentReset: Bool,
        isDue: Bool,
        isUpdating: Bool,
        sessionChanged: Bool,
    ) -> (Self, PresentationWork?) {
        // The incoming document invalidates its own overlays. The controller has to
        // hear that the outgoing one took its session with it.
        var next = (contentReset ? PresentationWork(controller: true) : pending)
            .merging(work ?? PresentationWork())
            .merging(PresentationWork(controller: sessionChanged))
        if isDue { return (Self(), next.isEmpty ? nil : next) }
        guard sessionChanged, !isUpdating else { return (Self(pending: next), nil) }
        next.controller = false
        return (Self(pending: next), PresentationWork(controller: true))
    }
}

extension PresentationFlushStage: PipeStageOwnership {
    var owns: String { "The views that lag behind the committed session." }
}
