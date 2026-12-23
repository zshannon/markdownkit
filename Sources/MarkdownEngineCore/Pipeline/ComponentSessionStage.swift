import EffectSwift

/// One request to show a directive's source, or its component again.
enum ComponentIntent: Equatable, Sendable {
    case conceal
    /// The shell has put the caret into the source, which starts at `source`.
    case reveal(source: Int)
}

/// The directives one turn switched between source and component, by where they start.
struct ComponentStep: Equatable, Sendable {
    var closedReveal: Int?
    var openedReveal: Int?
}

struct ComponentSessionStage: Equatable, Sendable {
    /// Where the directive shown as Markdown starts, in UTF-16 units. The caret is inside it.
    var revealed: Int?

    /// Focus can come back to a caret that was left in hidden source.
    func focusing(_ component: CaretComponent?, showsCaret: Bool) -> (Self, ComponentStep?) {
        guard showsCaret, let component, component.position == .inside else { return following(component) }
        return receiving(.reveal(source: component.location))
    }

    /// The caret's directive after an edit or a restyle. Text changed above a revealed
    /// directive moves it with its caret, until the caret is in no directive at all.
    func following(_ component: CaretComponent?) -> (Self, ComponentStep?) {
        guard revealed != nil else { return (self, nil) }
        guard let component else { return receiving(.conceal) }
        return (Self(revealed: component.location), nil)
    }

    func receiving(_ intent: ComponentIntent?) -> (Self, ComponentStep?) {
        let next: Int? = switch intent {
        case .conceal: nil
        case let .reveal(source): source
        case nil: revealed
        }
        guard next != revealed else { return (self, nil) }
        return (Self(revealed: next), ComponentStep(closedReveal: revealed, openedReveal: next))
    }

    /// Opens the source a caret moves into, and closes the one it has left. A drag does neither until it ends.
    func selecting(_ change: SelectionChange, isEditPending: Bool, showsCaret: Bool) -> (Self, ComponentStep?) {
        // The edit may have moved the revealed directive, which `typing` finds once it commits.
        guard !isEditPending, change.interaction != .drag else { return (self, nil) }
        let component = change.facts.component
        if change.interaction.opensComponents, change.selection.length == 0, component?.position == .inside {
            return focusing(component, showsCaret: showsCaret)
        }
        guard component?.location != revealed else { return (self, nil) }
        return receiving(.conceal)
    }

    /// Source written by hand stays source until the caret leaves it, however soon it is complete.
    func typing(_ edit: FinishedEdit) -> (Self, ComponentStep?) {
        // Neither undo nor the engine's own edits say what was active.
        guard let component = edit.facts.component, let typed = edit.prepared, typed.activeTokens != nil else {
            return following(edit.facts.component)
        }
        let isWritten = switch component.position {
        case .before: false
        // Deleting what follows a component only brings the caret there.
        case .behind: typed.span.length > 0
        case .inside: true
        }
        // The edit restyles its own directive, which is the revealed one if there was one.
        return isWritten ? (Self(revealed: component.location), nil) : following(component)
    }
}

extension ComponentSessionStage: PipeStageOwnership {
    var owns: String { "The directive whose source is showing." }
}
