import EffectSwift

enum DocumentWrite: Equatable, Sendable {
    case adoptBaseline
    case cancel
    case deferPublish(UInt64)
    case finishWritingTools(WritingResult)
    case hold
    case keep
    case publish(UInt64)
    case replace
    case switchDocument(from: String)
}

/// A revision is the storage generation the shell buffered, so equal revisions
/// always name the same text and the pipe never needs a counter of its own.
struct DocumentSyncStage: Equatable, Sendable {
    var pendingRevision: UInt64?

    func receiving(
        _ change: DocumentChange?,
        holdsUpdates: Bool,
        isWritingToolsActive: Bool,
        outgoingDocument: String?,
        ready: UInt64?,
        result: WritingResult?,
    ) -> (Self, DocumentWrite?) {
        switch change {
        case .baseline, .beginWritingTools:
            return (Self(), .cancel)
        case .editWritingTools, .undoWritingTools:
            return (self, nil)
        case .endWritingTools:
            guard let result else { return (self, nil) }
            return (result == .external ? Self() : self, .finishWritingTools(result))
        case let .native(deferred, dirty, revision):
            guard !isWritingToolsActive else { return (self, .hold) }
            guard dirty else { return (Self(), .cancel) }
            guard deferred else { return (Self(), .publish(revision)) }
            return (Self(pendingRevision: revision), .deferPublish(revision))
        case let .update(_, externalChanged, matchesNative):
            if let outgoingDocument { return (Self(), .switchDocument(from: outgoingDocument)) }
            guard !holdsUpdates else { return (self, .hold) }
            guard externalChanged else { return (self, .keep) }
            return (Self(), matchesNative ? .adoptBaseline : .replace)
        case nil:
            guard let ready, ready == pendingRevision else { return (self, nil) }
            return (Self(), .publish(ready))
        }
    }
}

extension DocumentSyncStage: PipeStageOwnership {
    var owns: String { "The storage revision allowed to reach the binding." }
}
