import EffectSwift

/// Which text to restyle, as compact facts. The shell resolves it to paragraphs
/// against live storage, or restyles everything if storage has moved on.
struct RestylePlan: Equatable, Sendable {
    enum Scope: Sendable {
        case document
        case edit
        case focus
        case selection
        case spans
    }

    let activeTokens: Set<Int>
    let caret: Int
    /// Table source that no longer shows as Markdown, and collapses back into its grid.
    var closedReveal: Int?
    var editedSpan: TextSpan?
    let previousActiveTokens: Set<Int>
    var previousCaret: Int?
    let scope: Scope
    /// A click that opened a formula or image selects its contents.
    var selectsOpenedToken = false
    let showsCaret: Bool
    var spans: [TextSpan] = []
    let storageGeneration: UInt64
}

/// What one turn restyles, and what the shell settles once it has.
struct RestyleStep: Equatable, Sendable {
    enum Settling: Equatable, Sendable {
        case edit
        case selection(previous: TextSpan?, revealsCaret: Bool)
    }

    var plan: RestylePlan?
    /// A closed table whose turn brought no facts to plan with.
    var refreshedTable: Int?
    var settling: Settling?
}

struct RestylePlanningStage: Equatable, Sendable {
    enum Change: Equatable, Sendable {
        case focus(facts: RestyleFacts, spans: [TextSpan])
        case refresh(facts: RestyleFacts, spans: [TextSpan])

        var facts: RestyleFacts {
            switch self {
            case let .focus(facts, _), let .refresh(facts, _): facts
            }
        }
    }

    /// What the stages above say about this turn.
    struct Context: Sendable {
        let closedReveal: Int?
        let platform: EditorPlatform
        let revealed: Int?
        let showsCaret: Bool
        let writingTools: WritingToolsStage

        /// The one place that decides whether a table's own tokens are active.
        func activeTokens(in facts: RestyleFacts) -> Set<Int> {
            guard showsCaret else { return [] }
            guard let table = facts.table, table.span.location == revealed else { return facts.activeTokens }
            return facts.activeTokens.union(table.tokens)
        }
    }

    var activeTokens: Set<Int> = []
    /// The fences last styled, nil until the document has been.
    var backticks: Int?
    /// The caret last styled as active, nil while the editor shows none.
    var caret: CaretContext?
    var hasStyledDocument: Bool { backticks != nil }
    var needsRestyleAfterDrag = false

    func finishing(_ edit: FinishedEdit, in context: Context) -> (Self, RestyleStep?) {
        let writingTools = context.writingTools
        // UIKit styles once the session ends, and proofreading animates untouched text.
        if writingTools.isActive, context.platform == .iOS || writingTools.mode == .proofread {
            return step(in: context, to: self)
        }
        var next = self
        next.show(edit.facts, in: context)
        next.backticks = edit.backticks
        next.needsRestyleAfterDrag = false
        return step(in: context, plan: RestylePlan(
            activeTokens: next.activeTokens,
            caret: edit.facts.caret.location,
            closedReveal: context.closedReveal,
            editedSpan: edit.prepared?.span ?? writingTools.initialSelection ?? edit.fallback,
            previousActiveTokens: edit.prepared?.activeTokens ?? activeTokens,
            previousCaret: caret?.location,
            scope: edit.backticks == backticks ? .edit : .document,
            showsCaret: context.showsCaret,
            storageGeneration: edit.facts.storageGeneration
        ), settling: .edit, to: next)
    }

    static func rebuilt(_ document: RebuiltDocument) -> Self {
        Self(activeTokens: document.activeTokens, backticks: document.backticks, caret: document.caret)
    }

    func receiving(_ change: Change?, in context: Context) -> (Self, RestyleStep?) {
        var next = self
        switch change {
        case let .focus(facts, spans):
            guard context.showsCaret || caret != nil || !activeTokens.isEmpty || !spans.isEmpty else { break }
            next.show(facts, in: context)
            return step(in: context, plan: plan(.focus, facts: facts, in: context, next: next, spans: spans), to: next)
        case let .refresh(facts, spans):
            next.activeTokens = context.activeTokens(in: facts)
            return step(in: context, plan: plan(.spans, facts: facts, in: context, next: next, spans: spans), to: next)
        case nil:
            break
        }
        return step(in: context, to: next)
    }

    func selecting(
        _ change: SelectionChange,
        enteredGrid: Bool,
        in context: Context,
        isEditPending: Bool,
        previousSelection: TextSpan?
    ) -> (Self, RestyleStep?) {
        let facts = change.facts
        let isDragging = change.interaction == .drag
        let settling: RestyleStep.Settling? = enteredGrid || change.followsLink ? nil : .selection(
            previous: previousSelection, revealsCaret: change.interaction.revealsCaret && !isEditPending
        )
        var next = self
        if enteredGrid || change.followsLink || isDragging || isEditPending {
            // Keep the last styled paragraph and tokens until the drag ends.
            if settling != nil { next.needsRestyleAfterDrag = isDragging && !isEditPending }
            guard context.closedReveal != nil else { return step(in: context, settling: settling, to: next) }
            next.activeTokens = context.activeTokens(in: facts)
            let plan = plan(.spans, facts: facts, in: context, next: next)
            return step(in: context, plan: plan, settling: settling, to: next)
        }
        next.needsRestyleAfterDrag = false
        next.show(facts, in: context)
        let caretChanged = next.caret == nil || caret == nil
            ? (next.caret == nil) != (caret == nil)
            : facts.caret.restyles(after: caret, platform: context.platform)
        guard caretChanged || needsRestyleAfterDrag || next.activeTokens != activeTokens
            || context.closedReveal != nil else { return step(in: context, settling: settling, to: next) }
        var plan = plan(.selection, facts: facts, in: context, next: next)
        plan.selectsOpenedToken = change.interaction == .click
        return step(in: context, plan: plan, settling: settling, to: next)
    }

    private func plan(
        _ scope: RestylePlan.Scope,
        facts: RestyleFacts,
        in context: Context,
        next: Self,
        spans: [TextSpan] = []
    ) -> RestylePlan {
        RestylePlan(
            activeTokens: next.activeTokens,
            caret: facts.caret.location,
            closedReveal: context.closedReveal,
            previousActiveTokens: activeTokens,
            previousCaret: caret?.location,
            scope: scope,
            showsCaret: context.showsCaret,
            spans: spans,
            storageGeneration: facts.storageGeneration
        )
    }

    private mutating func show(_ facts: RestyleFacts, in context: Context) {
        activeTokens = context.activeTokens(in: facts)
        caret = context.showsCaret ? facts.caret : nil
    }

    /// An open Writing Tools session keeps the caret and the scroll position to itself,
    /// so nothing settles until it ends.
    private func step(
        in context: Context, plan: RestylePlan? = nil, settling: RestyleStep.Settling? = nil, to next: Self
    ) -> (Self, RestyleStep?) {
        let step = RestyleStep(
            plan: plan,
            refreshedTable: plan == nil ? context.closedReveal : nil,
            settling: context.writingTools.isActive ? nil : settling
        )
        return (next, step == RestyleStep() ? nil : step)
    }
}

extension RestylePlanningStage: PipeStageOwnership {
    var owns: String { "The syntax last styled around the caret." }
}
