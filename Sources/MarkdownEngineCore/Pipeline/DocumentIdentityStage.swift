import EffectSwift

struct DocumentIdentityStage: Equatable, Sendable {
    var documentId: String?

    /// Emits the document an update leaves behind. The editor shows a document
    /// from its first update, so only a later id is a switch.
    func receiving(_ change: DocumentChange?) -> (Self, String?) {
        guard case let .update(incoming, _, _) = change else { return (self, nil) }
        return (Self(documentId: incoming), documentId == incoming ? nil : documentId)
    }
}

extension DocumentIdentityStage: PipeStageOwnership {
    var owns: String { "The document on screen." }
}
