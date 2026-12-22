import Foundation

@MainActor
extension PlatformEditorCoordinator {
    private var showsTableGrids: Bool {
        MarkdownStyler.tableGridSupported && configuration.renderingMode == .formatted
    }

    /// The tokens to style as active when the shell styles text itself, with `revealed` as Markdown.
    func activeIndices(
        in text: NSString, revealed: Int?, selection: NSRange, tokens: [MarkdownToken]
    ) -> Set<Int> {
        MarkdownDetection.computeActiveTokenIndices(
            selectionRange: selection, tokens: tokens, in: text,
            tableReveal: showsTableGrids ? .only(revealed) : .caret
        )
    }

    /// Reads a closed table's source again, wherever its turn left the caret.
    func refreshTable(at location: Int, in view: PlatformTextView) {
        restyleParagraphs([documentTokens(in: view).tableRange(at: location)], in: view)
    }

    func restyleFacts(in view: PlatformTextView, selection: NSRange, tokens: [MarkdownToken]) -> RestyleFacts {
        let string = view.string
        let text = string as NSString
        return RestyleFacts(
            activeTokens: activeIndices(in: text, revealed: nil, selection: selection, tokens: tokens),
            caret: CaretContext(location: min(selection.location, text.length), string: string),
            storageGeneration: storageGeneration(of: view),
            table: caretTable(at: selection.location, tokens: tokens)
        )
    }

    /// Restyles `ranges` with the tokens the live selection activates.
    func restyleParagraphs(_ ranges: [NSRange], in view: PlatformTextView) {
        observe(view)
        runtime.send(.refresh(
            facts: restyleFacts(in: view, selection: view.mdSelectedRange, tokens: documentTokens(in: view)),
            spans: ranges.map(TextSpan.init)
        ))
    }

    func selectionChange(
        followsLink: Bool = false,
        in view: PlatformEditorTextView,
        interaction: SelectionChange.Interaction = .other,
        tokens: [MarkdownToken]
    ) -> SelectionChange {
        let selection = view.mdSelectedRange
        return SelectionChange(
            facts: restyleFacts(in: view, selection: selection, tokens: tokens),
            followsLink: followsLink,
            interaction: interaction,
            selection: TextSpan(selection)
        )
    }

    /// The plan names spans of the storage it was made for. If an edit from another
    /// callback got there first, restyle everything instead of the wrong paragraphs.
    func restyle(_ plan: RestylePlan, in view: PlatformEditorTextView) {
        let text = view.string as NSString
        let tokens = documentTokens(in: view)
        guard plan.storageGeneration == storageGeneration(of: view) else {
            applyRestyle(
                activeTokens: plan.showsCaret ? activeIndices(
                    in: text, revealed: session.table.revealed, selection: view.mdSelectedRange, tokens: tokens
                ) : [],
                paragraphs: [NSRange(location: 0, length: text.length)],
                showsCaret: plan.showsCaret,
                tokens: tokens,
                to: view
            )
            return
        }
        applyRestyle(
            activeTokens: plan.activeTokens,
            paragraphs: restyledParagraphs(in: text, plan: plan, platform: .current, tokens: tokens),
            showsCaret: plan.showsCaret,
            tokens: tokens,
            to: view
        )
        guard plan.selectsOpenedToken, view.mdSelectedRange.length == 0 else { return }
        let opened = plan.activeTokens.subtracting(plan.previousActiveTokens).map { tokens[$0] }
        let content = opened.first {
            [.blockLatex, .imageLink, .inlineLatex].contains($0.kind) && $0.contentRange.length > 0
        }?.contentRange
        if let content { view.setSelectedRange(content) }
    }

    private func caretTable(at location: Int, tokens: [MarkdownToken]) -> CaretTable? {
        guard showsTableGrids, let table = tokens.table(containing: location)?.range else { return nil }
        return CaretTable(
            gridRows: editorView?.grid(at: table.location)?.info.table.rowCount,
            span: TextSpan(table),
            tokens: Set(tokens.indices.filter {
                tokens[$0].range.location >= table.location && NSMaxRange(tokens[$0].range) <= NSMaxRange(table)
            })
        )
    }
}

extension [MarkdownToken] {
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
            task: MarkdownStyler.taskSyntaxRange(at: location, in: string).map(TextSpan.init)
        )
    }
}

/// The paragraphs whose presentation `plan` can change, including adjacent lines
/// an edit may have joined or split. Only a fence change widens it to the document.
func restyledParagraphs(
    in text: NSString, plan: RestylePlan, platform: EditorPlatform, tokens: [MarkdownToken]
) -> [NSRange] {
    func clamped(_ span: TextSpan) -> NSRange {
        let location = min(span.location, text.length)
        return NSRange(location: location, length: min(span.length, text.length - location))
    }
    func paragraph(at location: Int) -> NSRange {
        text.paragraphRange(for: clamped(TextSpan(location: location)))
    }

    let affected = paragraphs(in: text, indices: plan.activeTokens.union(plan.previousActiveTokens), of: tokens)
    let spans = (plan.spans + (plan.closedReveal.map { [TextSpan(tokens.tableRange(at: $0))] } ?? []))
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
            && (NSIntersectionRange(token.range, edited).length > 0 || NSLocationInRange(edited.location, token.range)) {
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
            && NSIntersectionRange(token.range, crossed).length > 0 {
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
