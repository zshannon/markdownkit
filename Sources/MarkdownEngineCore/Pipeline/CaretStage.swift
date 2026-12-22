import EffectSwift

struct CaretStage: Equatable, Sendable {
    var current: TextSpan?
    /// Where the last move came from. Nil once a rebuild has started over.
    var previous: TextSpan?

    func receiving(moved: TextSpan?, rebuilt: TextSpan?) -> Self {
        if let rebuilt { return Self(current: rebuilt) }
        guard let moved else { return self }
        return Self(current: moved, previous: current)
    }
}

extension CaretStage: PipeStageOwnership {
    var owns: String { "The latest move of the selection." }
}
