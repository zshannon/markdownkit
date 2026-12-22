import EffectSwift

/// What the shell knew about an edit before it reached storage.
struct PreparedEdit: Equatable, Sendable {
    let activeTokens: Set<Int>?
    let span: TextSpan
}

/// An edit that reached storage.
struct FinishedEdit: Equatable, Sendable {
    let facts: RestyleFacts
    /// Where storage says the edit was, for edits nobody prepared.
    let fallback: TextSpan
    let fences: FenceCensus
    let prepared: PreparedEdit?
    var selection: TextSpan { TextSpan(location: facts.caret.location) }
}

struct PendingEditStage: Equatable, Sendable {
    enum Change: Equatable, Sendable {
        case cancel
        case commit(facts: RestyleFacts, fallback: TextSpan, fences: FenceCensus)
        case prepare(activeTokens: Set<Int>?, span: TextSpan)
    }

    var isPending: Bool { prepared != nil }
    var prepared: PreparedEdit?

    /// A rebuild styles whatever the edit would have.
    func receiving(_ change: Change?, isRebuilt: Bool) -> (Self, FinishedEdit?) {
        if isRebuilt { return (Self(), nil) }
        switch change {
        case .cancel:
            return (Self(), nil)
        case let .commit(facts, fallback, fences):
            return (Self(), FinishedEdit(facts: facts, fallback: fallback, fences: fences, prepared: prepared))
        case let .prepare(activeTokens, span):
            return (Self(prepared: PreparedEdit(activeTokens: activeTokens, span: span)), nil)
        case nil:
            return (self, nil)
        }
    }
}

extension PendingEditStage: PipeStageOwnership {
    var owns: String { "The announced edit that has yet to reach storage." }
}
