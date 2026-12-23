import EffectSwift

struct CaretStage: Equatable, Sendable {
    var current: TextSpan?
    /// The caret follows the mouse or a finger, and has yet to be put anywhere.
    var isDragging = false
    /// Where the last move came from, which for all of a drag and its end is where that began.
    /// Nil once a rebuild has started over.
    var previous: TextSpan?

    /// `dragCancelled` leaves the caret where it is, since neither AppKit nor UIKit ends every drag it began.
    func receiving(
        dragCancelled: Bool, edited: TextSpan?, rebuilt: TextSpan?, selected: SelectionChange?,
    ) -> Self {
        // The same text in another style is still under the finger.
        if let rebuilt { return Self(current: rebuilt, isDragging: isDragging, previous: isDragging ? previous : nil) }
        if let selected {
            return Self(
                current: selected.selection,
                isDragging: selected.interaction == .drag,
                previous: isDragging ? previous : current,
            )
        }
        if let edited { return Self(current: edited, previous: current) }
        return dragCancelled ? Self(current: current, previous: previous) : self
    }
}

extension CaretStage: PipeStageOwnership {
    var owns: String { "The latest move of the selection." }
}
