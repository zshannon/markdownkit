import Foundation

@MainActor
extension PlatformEditorCoordinator {
    private var showsTableGrids: Bool {
        MarkdownStyler.tableGridSupported && configuration.renderingMode == .formatted
    }

    /// The tokens to style as active when the shell styles text itself, with `revealed` as Markdown.
    func activeIndices(
        in text: NSString, revealed: RevealedSource, selection: NSRange, tokens: [MarkdownToken],
    ) -> Set<Int> {
        let indices = MarkdownDetection.computeActiveTokenIndices(
            selectionRange: selection, tokens: tokens, in: text,
            tableReveal: showsTableGrids ? .only(revealed.table) : .caret,
        )
        return indices.union(tokens.indices.filter {
            tokens[$0].kind.isDirective && tokens[$0].range.location == revealed.component
        })
    }

    /// Reads a switched directive's source again, wherever its turn left the caret.
    func refreshComponent(at location: Int, in view: PlatformTextView) {
        restyleParagraphs([documentTokens(in: view).directiveRange(at: location)], in: view)
    }

    /// Reads a closed table's source again, wherever its turn left the caret.
    func refreshTable(at location: Int, in view: PlatformTextView) {
        restyleParagraphs([documentTokens(in: view).tableRange(at: location)], in: view)
    }

    func restyleFacts(in view: PlatformTextView, selection: NSRange, tokens: [MarkdownToken]) -> RestyleFacts {
        let string = view.string
        let text = string as NSString
        return RestyleFacts(
            activeTokens: activeIndices(in: text, revealed: RevealedSource(), selection: selection, tokens: tokens),
            caret: CaretContext(location: min(selection.location, text.length), string: string),
            component: caretComponent(at: selection.location, in: text, tokens: tokens),
            storageGeneration: storageGeneration(of: view),
            table: caretTable(at: selection.location, tokens: tokens),
        )
    }

    /// Restyles `ranges` with the tokens the live selection activates. `keepsTopLine` is for text that
    /// takes another height without the user having touched it.
    func restyleParagraphs(_ ranges: [NSRange], in view: PlatformTextView, keepsTopLine: Bool = false) {
        observe(view)
        runtime.send(.refresh(
            facts: restyleFacts(in: view, selection: view.mdSelectedRange, tokens: documentTokens(in: view)),
            keepsTopLine: keepsTopLine,
            spans: ranges.map(TextSpan.init),
        ))
    }

    func selectionChange(
        followsLink: Bool = false,
        in view: PlatformEditorTextView,
        interaction: SelectionChange.Interaction = .other,
        tokens: [MarkdownToken],
    ) -> SelectionChange {
        let selection = view.mdSelectedRange
        return SelectionChange(
            facts: restyleFacts(in: view, selection: selection, tokens: tokens),
            followsLink: followsLink,
            interaction: interaction,
            selection: TextSpan(selection),
        )
    }

    /// What a rebuild styles around the caret, with `revealed` as Markdown. `held` is what a drag keeps.
    func styledCaret(
        held: StyledCaret?,
        in string: String,
        revealed: RevealedSource,
        selection: NSRange,
        showsCaret: Bool,
        tokens: [MarkdownToken],
    ) -> StyledCaret {
        guard showsCaret else { return StyledCaret() }
        return held ?? StyledCaret(
            activeTokens: activeIndices(
                in: string as NSString, revealed: revealed, selection: selection, tokens: tokens,
            ),
            context: CaretContext(location: selection.location, string: string),
        )
    }

    /// Where a scoped restyle takes the caret to be: a dragged one stays where it was last styled.
    func styledCaretLocation(in view: PlatformTextView, showsCaret: Bool) -> Int {
        guard showsCaret else { return -1 }
        guard let held = runtime.heldCaret else { return view.mdSelectedRange.location }
        return held.context?.location ?? -1
    }

    func restyle(_ plan: RestylePlan, in view: PlatformEditorTextView) {
        if plan.keepsTopLine {
            view.keepingTopLine {
                apply(plan, to: view)
                #if os(macOS)
                    if let scrollView = view.enclosingScrollView {
                        view.recalcOverscroll(for: scrollView, forceFullLayout: false)
                    }
                #endif
            }
        } else {
            apply(plan, to: view)
        }
        // The components show and move with the text at once, instead of with the next update.
        _ = view.componentOverlays.update(in: view)
    }

    /// The plan names spans of the storage it was made for. If an edit from another
    /// callback got there first, restyle everything instead of the wrong paragraphs.
    private func apply(_ plan: RestylePlan, to view: PlatformEditorTextView) {
        let text = view.string as NSString
        guard plan.storageGeneration == storageGeneration(of: view) else {
            return restyle([NSRange(location: 0, length: text.length)], in: view, showsCaret: plan.showsCaret)
        }
        let tokens = documentTokens(in: view)
        applyRestyle(
            activeTokens: plan.activeTokens,
            paragraphs: restyledParagraphs(in: text, plan: plan, platform: .current, tokens: tokens),
            showsCaret: plan.showsCaret,
            tokens: tokens,
            to: view,
        )
        guard plan.selectsOpenedToken, view.mdSelectedRange.length == 0 else { return }
        let opened = plan.activeTokens.subtracting(plan.previousActiveTokens).map { tokens[$0] }
        let content = opened.first {
            [.blockLatex, .imageLink, .inlineLatex].contains($0.kind) && $0.contentRange.length > 0
        }?.contentRange
        if let content { view.setSelectedRange(content) }
    }

    /// Restyles `paragraphs` with the tokens the live selection activates, for a plan whose own are outdated.
    private func restyle(_ paragraphs: [NSRange], in view: PlatformEditorTextView, showsCaret: Bool) {
        let tokens = documentTokens(in: view)
        applyRestyle(
            activeTokens: showsCaret ? activeIndices(
                in: view.string as NSString, revealed: session.revealed, selection: view.mdSelectedRange,
                tokens: tokens,
            ) : [],
            paragraphs: paragraphs,
            showsCaret: showsCaret,
            tokens: tokens,
            to: view,
        )
    }

    private func caretComponent(at location: Int, in text: NSString, tokens: [MarkdownToken]) -> CaretComponent? {
        guard let index = tokens.directiveIndex(containing: location),
              registeredComponent(at: index, in: text, tokens: tokens) != nil else { return nil }
        let token = tokens[index]
        let position: CaretComponent.Position = switch location {
        case NSMaxRange(token.range): .behind
        // A line of its own opens from its first character on, except where a note opens.
        case token.range.location where token.kind == .textDirective || location == 0: .before
        default: .inside
        }
        return CaretComponent(location: token.range.location, position: position, token: index)
    }

    private func caretTable(at location: Int, tokens: [MarkdownToken]) -> CaretTable? {
        guard showsTableGrids, let table = tokens.table(containing: location)?.range else { return nil }
        return CaretTable(
            gridRows: editorView?.grid(at: table.location)?.info.table.rowCount,
            span: TextSpan(table),
            tokens: Set(tokens.indices.filter {
                tokens[$0].range.location >= table.location && NSMaxRange(tokens[$0].range) <= NSMaxRange(table)
            }),
        )
    }
}

extension [MarkdownToken] {
    /// The directive whose source contains `location` (its end included).
    func directiveIndex(containing location: Int) -> Int? {
        firstIndex { $0.kind.isDirective && location >= $0.range.location && location <= NSMaxRange($0.range) }
    }

    /// The whole directive at `location`, or just the caret position if none is left there.
    func directiveRange(at location: Int) -> NSRange {
        directiveIndex(containing: location).map { self[$0].range } ?? NSRange(location: location, length: 0)
    }

    /// The table whose lines contain `location` (end of its last line included).
    func table(containing location: Int) -> MarkdownToken? {
        first { $0.kind == .table && location >= $0.range.location && location <= NSMaxRange($0.range) }
    }

    /// The whole table at `location`, or just the caret position if no table is left there.
    func tableRange(at location: Int) -> NSRange {
        table(containing: location)?.range ?? NSRange(location: location, length: 0)
    }
}

extension CaretContext {
    init(location: Int, string: String) {
        self.init(
            bullet: MarkdownStyler.bulletSyntaxRange(at: location, in: string).map(TextSpan.init),
            location: location,
            paragraph: TextSpan((string as NSString).paragraphRange(for: NSRange(location: location, length: 0))),
            rule: MarkdownStyler.hrLineRange(at: location, in: string).map(TextSpan.init),
            task: MarkdownStyler.taskSyntaxRange(at: location, in: string).map(TextSpan.init),
        )
    }
}

/// The paragraphs whose presentation `plan` can change, including adjacent lines
/// an edit may have joined or split. Only a fence change widens it to the document.
func restyledParagraphs(
    in text: NSString, plan: RestylePlan, platform: EditorPlatform, tokens: [MarkdownToken],
) -> [NSRange] {
    func clamped(_ span: TextSpan) -> NSRange {
        let location = min(span.location, text.length)
        return NSRange(location: location, length: min(span.length, text.length - location))
    }
    func paragraph(at location: Int) -> NSRange {
        text.paragraphRange(for: clamped(TextSpan(location: location)))
    }

    let affected = paragraphs(in: text, indices: plan.activeTokens.union(plan.previousActiveTokens), of: tokens)
    let closed = [plan.closedComponent.map(tokens.directiveRange), plan.closedReveal.map(tokens.tableRange)]
    let spans = (plan.spans + closed.compactMap { $0.map(TextSpan.init) })
        .map { text.paragraphRange(for: clamped($0)) }
    let current = paragraph(at: plan.caret)
    var result = spans
    switch plan.scope {
    case .document:
        return [NSRange(location: 0, length: text.length)]
    case .edit:
        let edited = clamped(plan.editedSpan ?? TextSpan(location: plan.caret))
        result.append(current)
        result += paragraphs(in: text, intersecting: edited)
        if current.location > 0 { result.append(paragraph(at: current.location - 1)) }
        if NSMaxRange(current) < text.length { result.append(paragraph(at: NSMaxRange(current))) }
        let overlays: Set<MarkdownTokenKind> = switch platform {
        case .iOS: [.blockLatex, .imageLink, .inlineLatex, .table]
        case .macOS: [.blockLatex, .inlineLatex]
        }
        for token in tokens where overlays.contains(token.kind)
            && (NSIntersectionRange(token.range, edited).length > 0 || NSLocationInRange(
                edited.location,
                token.range,
            ))
        {
            result.append(text.paragraphRange(for: token.range))
            if token.kind == .table {
                result += MarkdownFormulas.dependentTableParagraphs(in: text as String, excluding: token.range)
            }
        }
    case .focus:
        result.append(current)
        if let previous = plan.previousCaret { result.append(paragraph(at: previous)) }
    case .selection:
        result.append(current)
        if let previous = plan.previousCaret.map(paragraph), previous != current { result.append(previous) }
        guard platform == .macOS else { break }
        if current.length == 0, plan.caret > 0 { result.append(paragraph(at: plan.caret - 1)) }
        // Keep formulas scoped to the paragraphs crossed by the caret.
        let crossed = result.reduce(current, NSUnionRange)
        for token in tokens where [.blockLatex, .inlineLatex].contains(token.kind)
            && NSIntersectionRange(token.range, crossed).length > 0
        {
            result.append(text.paragraphRange(for: token.range))
        }
    case .spans:
        return spans
    }
    return result + affected
}

private func paragraphs(in text: NSString, indices: Set<Int>, of tokens: [MarkdownToken]) -> [NSRange] {
    indices.filter(tokens.indices.contains).flatMap { index in
        let token = tokens[index]
        let markers = [.blockLatex, .codeBlock].contains(token.kind) ? token.markerRanges : []
        return ([token.range] + markers).map(text.paragraphRange)
    }
}

private func paragraphs(in text: NSString, intersecting range: NSRange) -> [NSRange] {
    guard text.length > 0 else { return [] }
    let start = min(range.location, text.length - 1)
    let end = min(NSMaxRange(range), text.length)
    guard end > start else { return [text.paragraphRange(for: NSRange(location: start, length: 0))] }
    var result: [NSRange] = []
    var cursor = start
    while cursor < end {
        let paragraph = text.paragraphRange(for: NSRange(location: cursor, length: 0))
        result.append(paragraph)
        guard NSMaxRange(paragraph) > cursor else { break }
        cursor = NSMaxRange(paragraph)
    }
    return result
}
