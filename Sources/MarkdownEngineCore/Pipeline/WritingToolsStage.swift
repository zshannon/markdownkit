import EffectSwift

enum WritingResult: Equatable, Sendable {
    case external
    case native
    case undo
}

struct WritingToolsStage: Equatable, Sendable {
    enum Mode: Sendable {
        case proofread
        case rewrite
        case unknown
    }

    var initialSelection: TextSpan?
    var isActive: Bool { mode != nil }
    var mode: Mode?
    var undone = false

    func receiving(_ change: DocumentChange?) -> (Self, WritingResult?) {
        var next = self
        switch change {
        case .baseline, .native, .update, nil:
            break
        case let .beginWritingTools(selection):
            next = Self(initialSelection: selection.length > 0 ? selection : nil, mode: .unknown)
        case let .editWritingTools(length):
            guard mode == .unknown else { break }
            let threshold = initialSelection.map { max(10, $0.length * 3 / 5) } ?? 0
            next.mode = length >= threshold ? .rewrite : .proofread
        case let .endWritingTools(externalChanged):
            guard isActive else { break }
            return (Self(), externalChanged ? .external : undone ? .undo : .native)
        case .undoWritingTools:
            next.undone = isActive
        }
        return (next, nil)
    }
}

extension WritingToolsStage: PipeStageOwnership {
    var owns: String { "The open Writing Tools session." }
}
