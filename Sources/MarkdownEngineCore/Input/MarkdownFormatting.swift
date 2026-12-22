//
//  MarkdownFormatting.swift
//  MarkdownEngine
//
//  Formatting commands (bold, headings, lists, tables…) as pure edits of
//  the markdown source: given the text and the selection, each returns the
//  range to replace, the replacement, and the selection afterwards. Shared
//  by both platforms and by `MarkdownEditorController`, so toolbars and
//  menus behave the same everywhere.
//

import Foundation

/// One edit to the source: replace `range` with `replacement`, then select `selection`.
public struct MarkdownFormattingEdit: Equatable, Sendable {
    public var range: NSRange
    public var replacement: String
    public var selection: NSRange
}

public enum MarkdownFormatting {
    /// Inline styles that wrap text in a marker.
    public enum InlineStyle: String, CaseIterable, Sendable {
        case bold, italic, strikethrough, code, mark

        public var marker: String {
            switch self {
            case .bold: "**"
            case .italic: "*"
            case .strikethrough: "~~"
            case .code: "`"
            case .mark: "=="
            }
        }
    }

    /// What a line is: plain text, a heading, a list item or a quote.
    public enum BlockStyle: String, CaseIterable, Sendable {
        case body, title, heading, subheading, bullet, numbered, task, quote

        /// The prefix this style gives a line (numbered lists get their number elsewhere).
        var prefix: String {
            switch self {
            case .body: ""
            case .title: "# "
            case .heading: "## "
            case .subheading: "### "
            case .bullet: "- "
            case .numbered: "1. "
            case .task: "- [ ] "
            case .quote: "> "
            }
        }
    }

    // MARK: Inline

    /// Inline styles active at `selection` in `text`.
    public static func inlineStyles(for selection: NSRange, in text: String) -> Set<InlineStyle> {
        inlineStyles(for: selection, in: text, tokensProvider: { nil })
    }

    /// Inline styles active at `selection` within a single-line inline string (e.g. a table cell).
    static func inlineStyles(for selection: NSRange, inInlineText text: String) -> Set<InlineStyle> {
        let ns = text as NSString
        guard let clamped = clampedSelection(selection, length: ns.length), hasInlineMarkerCandidate(
            in: ns,
            range: NSRange(location: 0, length: ns.length),
        ) else { return [] }

        var styles: Set<InlineStyle> = []
        var insideOpaqueLeaf = false
        collectInlineStyles(
            from: InlineParser.parse(text),
            selection: clamped,
            in: ns,
            styles: &styles,
            insideOpaqueLeaf: &insideOpaqueLeaf,
        )
        if clamped.length == 0, !insideOpaqueLeaf {
            styles.formUnion(emptyPairStyles(at: clamped.location, in: ns))
        }
        return styles
    }

    /// Cached-token fast path matching `inlineStyles(for:in:)` for live editors.
    static func inlineStyles(for selection: NSRange, in text: String, tokens: [MarkdownToken]) -> Set<InlineStyle> {
        inlineStyles(for: selection, in: text, tokensProvider: { tokens })
    }

    /// Shared entry point that avoids requesting cached tokens on plain prose.
    static func inlineStyles(
        for selection: NSRange,
        in text: String,
        tokensProvider: () -> [MarkdownToken]?,
    ) -> Set<InlineStyle> {
        let ns = text as NSString
        guard let clamped = clampedSelection(selection, length: ns.length) else { return [] }
        let paragraphRange = ns.paragraphRange(for: clamped)
        let scopeRange = hasInlineMarkerCandidate(in: ns, range: paragraphRange)
            ? paragraphRange
            : backtickSearchRange(around: paragraphRange, in: ns)
        guard let scopeRange else { return [] }
        guard let tokens = tokensProvider() else {
            return inlineStylesViaAST(selection: clamped, text: text, ns: ns, scopeRange: scopeRange)
        }
        if rangeHasBlockLatexLine(in: ns, range: paragraphRange) {
            return inlineStylesViaAST(selection: clamped, text: text, ns: ns, scopeRange: scopeRange)
        }
        let isListParagraph = rangeHasListItem(in: ns, range: paragraphRange)
        var styles: Set<InlineStyle> = []
        var insideOpaqueLeaf = false
        for token in tokens {
            let tokenRange = token.range
            switch token.kind {
            case .codeBlock, .frontmatter, .blockLatex, .table, .containerDirective, .leafDirective:
                if selectionTouchesOpaqueBlock(clamped, blockRange: tokenRange, documentLength: ns.length) {
                    return []
                }
            case .bold:
                recordStyledSpan([.bold], selection: clamped, outer: tokenRange, inner: token.contentRange,
                                 styles: &styles, insideOpaqueLeaf: &insideOpaqueLeaf)
            case .italic:
                recordStyledSpan([.italic], selection: clamped, outer: tokenRange, inner: token.contentRange,
                                 styles: &styles, insideOpaqueLeaf: &insideOpaqueLeaf)
            case .boldItalic:
                recordStyledSpan([.bold, .italic], selection: clamped, outer: tokenRange, inner: token.contentRange,
                                 styles: &styles, insideOpaqueLeaf: &insideOpaqueLeaf)
            case .strikethrough:
                recordStyledSpan([.strikethrough], selection: clamped, outer: tokenRange, inner: token.contentRange,
                                 styles: &styles, insideOpaqueLeaf: &insideOpaqueLeaf)
            case .mark:
                recordStyledSpan([.mark], selection: clamped, outer: tokenRange, inner: token.contentRange,
                                 styles: &styles, insideOpaqueLeaf: &insideOpaqueLeaf)
            case .inlineCode:
                if isListParagraph,
                   NSIntersectionRange(tokenRange, paragraphRange).length > 0,
                   ns.range(of: "\n", options: [], range: tokenRange).location != NSNotFound
                {
                    return inlineStylesViaAST(selection: clamped, text: text, ns: ns, scopeRange: scopeRange)
                }
                let inner = codeInnerRange(outer: tokenRange, in: ns)
                if matchesInlineSpan(clamped, outer: tokenRange, inner: inner) {
                    styles.insert(.code)
                }
                if clamped.length == 0, touchesOpaqueLeaf(clamped.location, range: tokenRange) {
                    insideOpaqueLeaf = true
                }
            case .inlineLatex, .imageLink, .backslashEscape, .textDirective:
                if clamped.length == 0, touchesOpaqueLeaf(clamped.location, range: tokenRange) {
                    insideOpaqueLeaf = true
                }
            case .link:
                if clamped.length == 0,
                   clamped.location > NSMaxRange(token.contentRange),
                   clamped.location < NSMaxRange(tokenRange)
                {
                    insideOpaqueLeaf = true
                }
            case .heading, .blockquote:
                break
            }
        }
        if clamped.length == 0, !insideOpaqueLeaf {
            let empty = emptyPairStyles(at: clamped.location, in: ns)
            if !empty.isEmpty {
                let blocks = DocumentAST.parse(text, scopedRanges: [paragraphRange])
                if let block = coveringBlock(for: clamped, in: blocks, documentLength: ns.length),
                   inlineNodes(in: block, for: clamped, documentLength: ns.length) != nil
                {
                    styles.formUnion(empty)
                }
            }
        }
        return styles
    }

    private static func inlineStylesViaAST(
        selection clamped: NSRange,
        text: String,
        ns: NSString,
        scopeRange: NSRange,
    ) -> Set<InlineStyle> {
        let blocks = DocumentAST.parse(text, scopedRanges: [scopeRange])
        guard let block = coveringBlock(for: clamped, in: blocks, documentLength: ns.length),
              let inlines = inlineNodes(in: block, for: clamped, documentLength: ns.length)
        else {
            return []
        }
        var styles: Set<InlineStyle> = []
        var insideOpaqueLeaf = false
        collectInlineStyles(
            from: inlines,
            selection: clamped,
            in: ns,
            styles: &styles,
            insideOpaqueLeaf: &insideOpaqueLeaf,
        )
        if clamped.length == 0, !insideOpaqueLeaf {
            styles.formUnion(emptyPairStyles(at: clamped.location, in: ns))
        }
        return styles
    }

    private static func clampedSelection(_ selection: NSRange, length: Int) -> NSRange? {
        guard selection.location != NSNotFound else { return nil }
        let start = min(max(selection.location, 0), length)
        let (rawEnd, overflowed) = selection.location.addingReportingOverflow(selection.length)
        let end = min(max(overflowed ? Int.max : rawEnd, start), length)
        return NSRange(location: start, length: end - start)
    }

    private static func hasInlineMarkerCandidate(in ns: NSString, range: NSRange) -> Bool {
        rangeContainsUTF16(in: ns, range: range) { ch in
            ch == 0x2A || ch == 0x5F || ch == 0x7E || ch == 0x3D || ch == 0x60
        }
    }

    private static func rangeContainsUTF16(in ns: NSString, range: NSRange, matching: (unichar) -> Bool) -> Bool {
        guard range.length > 0 else { return false }
        var buf = [unichar](repeating: 0, count: range.length)
        ns.getCharacters(&buf, range: range)
        return buf.contains(where: matching)
    }

    /// Expands a plain line to surrounding contiguous paragraph lines when an
    /// enclosing multi-line inline code span may cover it; nil if none has `` ` ``.
    private static func backtickSearchRange(around paragraphRange: NSRange, in ns: NSString) -> NSRange? {
        guard paragraphRange.length > 0, ns.length > 0 else { return nil }
        func isParagraphLine(_ lineRange: NSRange) -> Bool {
            let line = ns.substring(with: lineRange)
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !line.hasPrefix("```"),
                  !trimmed.hasPrefix("$$"),
                  !BlockParser.isListItem(line) else { return false }
            var rest = Substring(trimmed)
            var hashes = 0
            while rest.first == "#" { hashes += 1; rest = rest.dropFirst() }
            if (1 ... 6).contains(hashes), rest.first == " " { return false }
            if trimmed.count >= 3, let first = trimmed.first,
               first == "-" || first == "*" || first == "_",
               trimmed.allSatisfy({ $0 == first }) { return false }
            return true
        }
        guard isParagraphLine(paragraphRange) else { return nil }
        var start = paragraphRange.location
        var end = NSMaxRange(paragraphRange)
        while start > 0 {
            let prev = ns.lineRange(for: NSRange(location: start - 1, length: 0))
            guard isParagraphLine(prev) else { break }
            start = prev.location
        }
        while end < ns.length {
            let next = ns.lineRange(for: NSRange(location: end, length: 0))
            guard isParagraphLine(next) else { break }
            end = NSMaxRange(next)
        }
        let expanded = NSRange(location: start, length: end - start)
        return rangeContainsUTF16(in: ns, range: expanded) { $0 == 0x60 } ? expanded : nil
    }

    private static func forEachLine(in ns: NSString, range: NSRange, matching: (String) -> Bool) -> Bool {
        var cursor = range.location
        let end = NSMaxRange(range)
        while cursor < end {
            let line = ns.lineRange(for: NSRange(location: cursor, length: 0))
            if matching(ns.substring(with: line)) { return true }
            let next = NSMaxRange(line)
            guard next > cursor else { break }
            cursor = next
        }
        return false
    }

    private static func rangeHasBlockLatexLine(in ns: NSString, range: NSRange) -> Bool {
        forEachLine(in: ns, range: range) { $0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("$$") }
    }

    private static func rangeHasListItem(in ns: NSString, range: NSRange) -> Bool {
        forEachLine(in: ns, range: range) { BlockParser.isListItem($0) }
    }

    private static func rangeContains(_ range: NSRange, selection: NSRange, documentLength: Int) -> Bool {
        if selection.length > 0 {
            return selection.location >= range.location && NSMaxRange(selection) <= NSMaxRange(range)
        }
        let loc = selection.location
        return loc >= range.location
            && (loc < NSMaxRange(range) || (loc == documentLength && NSMaxRange(range) == documentLength))
    }

    private static func coveringBlock(for selection: NSRange, in blocks: [BlockNode],
                                      documentLength: Int) -> BlockNode?
    {
        blocks.first { rangeContains($0.range, selection: selection, documentLength: documentLength) }
    }

    private static func inlineNodes(in block: BlockNode, for selection: NSRange, documentLength: Int) -> [InlineNode]? {
        switch block {
        case let .paragraph(_, inlines), let .heading(_, _, _, inlines), let .blockquote(_, inlines):
            inlines
        case let .list(_, items):
            items.first { rangeContains($0.range, selection: selection, documentLength: documentLength) }?.inlines
        case .codeBlock, .blockLatex, .table, .thematicBreak, .blank, .frontmatter, .containerDirective, .leafDirective:
            nil
        }
    }

    private static func selectionTouchesOpaqueBlock(_ selection: NSRange, blockRange: NSRange,
                                                    documentLength: Int) -> Bool
    {
        if selection.length == 0 {
            return rangeContains(blockRange, selection: selection, documentLength: documentLength)
        }
        return NSIntersectionRange(selection, blockRange).length > 0
    }

    private static func touchesMarker(_ location: Int, outer: NSRange, inner: NSRange) -> Bool {
        (location >= outer.location && location <= inner.location)
            || (location >= NSMaxRange(inner) && location <= NSMaxRange(outer))
    }

    private static func touchesOpaqueLeaf(_ location: Int, range: NSRange) -> Bool {
        location >= range.location && location <= NSMaxRange(range)
    }

    private static func matchesInlineSpan(_ selection: NSRange, outer: NSRange, inner: NSRange) -> Bool {
        if selection.length == 0 {
            return selection.location >= inner.location && selection.location <= NSMaxRange(inner)
        }
        return selection.location >= outer.location && NSMaxRange(selection) <= NSMaxRange(outer)
    }

    private static func recordStyledSpan(
        _ matchedStyles: [InlineStyle],
        selection: NSRange,
        outer: NSRange,
        inner: NSRange,
        styles: inout Set<InlineStyle>,
        insideOpaqueLeaf: inout Bool,
    ) {
        if matchesInlineSpan(selection, outer: outer, inner: inner) {
            styles.formUnion(matchedStyles)
        }
        if selection.length == 0, touchesMarker(selection.location, outer: outer, inner: inner) {
            insideOpaqueLeaf = true
        }
    }

    private static func codeInnerRange(outer: NSRange, in ns: NSString) -> NSRange {
        let maxEnd = NSMaxRange(outer)
        var btLen = 0
        var i = outer.location
        while i < maxEnd, ns.character(at: i) == 0x60 {
            btLen += 1
            i += 1
        }
        return NSRange(location: outer.location + btLen, length: max(0, outer.length - 2 * btLen))
    }

    private static func collectInlineStyles(
        from nodes: [InlineNode],
        selection: NSRange,
        in ns: NSString,
        styles: inout Set<InlineStyle>,
        insideOpaqueLeaf: inout Bool,
    ) {
        for node in nodes {
            switch node {
            case .text:
                break
            case let .emphasis(kind, range, markers, children):
                if markers.count >= 2 {
                    let innerStart = NSMaxRange(markers[0])
                    let inner = NSRange(location: innerStart, length: max(0, markers[1].location - innerStart))
                    let matched: [InlineStyle] = switch kind {
                    case .bold: [.bold]
                    case .italic: [.italic]
                    case .boldItalic: [.bold, .italic]
                    }
                    recordStyledSpan(matched, selection: selection, outer: range, inner: inner,
                                     styles: &styles, insideOpaqueLeaf: &insideOpaqueLeaf)
                }
                collectInlineStyles(
                    from: children,
                    selection: selection,
                    in: ns,
                    styles: &styles,
                    insideOpaqueLeaf: &insideOpaqueLeaf,
                )
            case let .strikethrough(range, markers, children):
                if markers.count >= 2 {
                    let innerStart = NSMaxRange(markers[0])
                    let inner = NSRange(location: innerStart, length: max(0, markers[1].location - innerStart))
                    recordStyledSpan([.strikethrough], selection: selection, outer: range, inner: inner,
                                     styles: &styles, insideOpaqueLeaf: &insideOpaqueLeaf)
                }
                collectInlineStyles(
                    from: children,
                    selection: selection,
                    in: ns,
                    styles: &styles,
                    insideOpaqueLeaf: &insideOpaqueLeaf,
                )
            case let .mark(range, markers, children):
                if markers.count >= 2 {
                    let innerStart = NSMaxRange(markers[0])
                    let inner = NSRange(location: innerStart, length: max(0, markers[1].location - innerStart))
                    recordStyledSpan([.mark], selection: selection, outer: range, inner: inner,
                                     styles: &styles, insideOpaqueLeaf: &insideOpaqueLeaf)
                }
                collectInlineStyles(
                    from: children,
                    selection: selection,
                    in: ns,
                    styles: &styles,
                    insideOpaqueLeaf: &insideOpaqueLeaf,
                )
            case let .code(range, _):
                let inner = codeInnerRange(outer: range, in: ns)
                if matchesInlineSpan(selection, outer: range, inner: inner) {
                    styles.insert(.code)
                }
                if selection.length == 0, touchesOpaqueLeaf(selection.location, range: range) {
                    insideOpaqueLeaf = true
                }
            case let .inlineLatex(range, _, _), let .image(range, _, _, _), let .escape(range, _, _),
                 let .textDirective(_, range):
                if selection.length == 0, touchesOpaqueLeaf(selection.location, range: range) {
                    insideOpaqueLeaf = true
                }
            case let .link(range, textRange, _, _, children):
                if selection.length == 0 {
                    if selection.location > NSMaxRange(textRange), selection.location < NSMaxRange(range) {
                        insideOpaqueLeaf = true
                    }
                    if selection.location >= range.location, selection.location <= NSMaxRange(range) {
                        collectInlineStyles(
                            from: children,
                            selection: selection,
                            in: ns,
                            styles: &styles,
                            insideOpaqueLeaf: &insideOpaqueLeaf,
                        )
                    }
                } else {
                    collectInlineStyles(
                        from: children,
                        selection: selection,
                        in: ns,
                        styles: &styles,
                        insideOpaqueLeaf: &insideOpaqueLeaf,
                    )
                }
            }
        }
    }

    private static func emptyPairStyles(at location: Int, in ns: NSString) -> Set<InlineStyle> {
        guard ns.length > 0 else { return [] }
        let line = ns.lineRange(for: NSRange(location: location, length: 0))
        let lineStart = line.location
        var lineEnd = NSMaxRange(line)
        while lineEnd > lineStart {
            let ch = ns.character(at: lineEnd - 1)
            if ch == 0x0A || ch == 0x0D { lineEnd -= 1 } else { break }
        }
        guard location >= lineStart, location <= lineEnd else { return [] }

        func runCounts(of target: unichar) -> (left: Int, right: Int) {
            var left = 0
            var i = location
            while i > lineStart, ns.character(at: i - 1) == target {
                left += 1
                i -= 1
            }
            var right = 0
            var j = location
            while j < lineEnd, ns.character(at: j) == target {
                right += 1
                j += 1
            }
            return (left, right)
        }

        let stars = runCounts(of: 0x2A)
        if stars.left > 0, stars.left == stars.right {
            switch stars.left {
            case 3: return [.bold, .italic]
            case 2: return [.bold]
            case 1: return [.italic]
            default: break
            }
        }
        let tildes = runCounts(of: 0x7E)
        if tildes.left == 2, tildes.right == 2 { return [.strikethrough] }
        let equals = runCounts(of: 0x3D)
        if equals.left == 2, equals.right == 2 { return [.mark] }
        let backticks = runCounts(of: 0x60)
        if backticks.left >= 1, backticks.left == backticks.right { return [.code] }
        return []
    }

    /// Wraps the selection in the style's marker, or unwraps it when it's
    /// already wrapped (markers inside or right outside the selection). With
    /// no selection, a word under the caret is wrapped; elsewhere an empty
    /// pair is inserted with the caret between.
    public static func toggle(_ style: InlineStyle, in text: String, selection: NSRange) -> MarkdownFormattingEdit {
        let ns = text as NSString
        let marker = style.marker
        let m = (marker as NSString).length
        var range = selection

        if range.length == 0, let word = wordRange(at: range.location, in: ns) {
            range = word
        }

        // Markers just outside the selection: **|text|**
        if range.location >= m, NSMaxRange(range) + m <= ns.length,
           ns.substring(with: NSRange(location: range.location - m, length: m)) == marker,
           ns.substring(with: NSRange(location: NSMaxRange(range), length: m)) == marker,
           !isPartOfLongerMarker(style, ns: ns, before: range.location - m, after: NSMaxRange(range) + m)
        {
            let outer = NSRange(location: range.location - m, length: range.length + 2 * m)
            let inner = ns.substring(with: range)
            return MarkdownFormattingEdit(range: outer, replacement: inner,
                                          selection: shifted(selection, by: -m, within: range))
        }
        // Markers inside the selection: |**text**|
        let selected = ns.substring(with: range)
        if range.length >= 2 * m, selected.hasPrefix(marker), selected.hasSuffix(marker),
           !(style == .italic && selected.hasPrefix("**") && !selected.hasPrefix("***"))
        {
            let inner = String(selected.dropFirst(marker.count).dropLast(marker.count))
            return MarkdownFormattingEdit(range: range, replacement: inner,
                                          selection: NSRange(
                                              location: range.location,
                                              length: (inner as NSString).length,
                                          ))
        }
        // Wrap.
        let replacement = marker + selected + marker
        let newSelection = range.length == 0
            ? NSRange(location: range.location + m, length: 0)
            : (selection.length == 0
                ? NSRange(location: selection.location + m, length: 0)
                : NSRange(location: range.location + m, length: range.length))
        return MarkdownFormattingEdit(range: range, replacement: replacement, selection: newSelection)
    }

    /// `*` next to another `*` is bold, not italic.
    private static func isPartOfLongerMarker(_ style: InlineStyle, ns: NSString, before: Int, after: Int) -> Bool {
        guard style == .italic else { return false }
        let charBefore = before > 0 ? ns.substring(with: NSRange(location: before - 1, length: 1)) : ""
        let charAfter = after < ns.length ? ns.substring(with: NSRange(location: after, length: 1)) : ""
        return charBefore == "*" || charAfter == "*"
    }

    private static func shifted(_ selection: NSRange, by delta: Int, within range: NSRange) -> NSRange {
        NSRange(location: max(range.location + delta, selection.location + delta), length: selection.length)
    }

    /// The word (letters, digits, `_`) containing or touching `location`.
    static func wordRange(at location: Int, in ns: NSString) -> NSRange? {
        func isWord(_ i: Int) -> Bool {
            guard i >= 0, i < ns.length, let scalar = UnicodeScalar(ns.character(at: i)) else { return false }
            return CharacterSet.alphanumerics.contains(scalar) || scalar == "_"
        }
        guard isWord(location) || isWord(location - 1) else { return nil }
        var start = location, end = location
        while isWord(start - 1) { start -= 1 }
        while isWord(end) { end += 1 }
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    // MARK: Blocks

    private static let blockPrefix = try? NSRegularExpression(
        pattern: #"^([ \t]*)(#{1,6}[ \t]+|>[ \t]?|[-*+][ \t]+\[[ xX]\][ \t]+|[-*+][ \t]+|\d{1,9}[.)][ \t]+)?"#,
    )

    /// The style of the line containing `location`.
    public static func blockStyle(at location: Int, in text: String) -> BlockStyle {
        let ns = text as NSString
        let line = ns.lineRange(for: NSRange(location: min(location, ns.length), length: 0))
        return parseLine(ns.substring(with: line)).style
    }

    private static func parseLine(_ line: String) -> (indent: String, prefixLength: Int, style: BlockStyle) {
        let ns = line as NSString
        guard let match = blockPrefix?.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
            return ("", 0, .body)
        }
        let indent = ns.substring(with: match.range(at: 1))
        let prefixRange = match.range(at: 2)
        guard prefixRange.location != NSNotFound else { return (indent, 0, .body) }
        let prefix = ns.substring(with: prefixRange).trimmingCharacters(in: .whitespaces)
        let style: BlockStyle = if prefix.hasPrefix("#") {
            switch prefix.count {
            case 1: .title
            case 2: .heading
            default: .subheading
            }
        } else if prefix.hasPrefix(">") {
            .quote
        } else if prefix.contains("[") {
            .task
        } else if prefix.first?.isNumber == true {
            .numbered
        } else {
            .bullet
        }
        return (indent, prefixRange.length, style)
    }

    /// Gives every line of the selection `style`, replacing heading, list
    /// and quote prefixes. If they all have it already, they become body
    /// text. Numbered lines are numbered from 1.
    public static func setBlock(_ style: BlockStyle, in text: String, selection: NSRange) -> MarkdownFormattingEdit {
        let ns = text as NSString
        let linesRange = ns.lineRange(for: selection)
        let block = ns.substring(with: linesRange)
        var lines = block.components(separatedBy: "\n")
        let trailingNewline = block.hasSuffix("\n")
        if trailingNewline { lines.removeLast() }
        if lines.isEmpty { lines = [""] }

        let parsed = lines.map(parseLine)
        let target: BlockStyle = parsed.allSatisfy { $0.style == style } && style != .body ? .body : style

        var newLines: [String] = []
        var caretShift = 0
        for (i, (line, info)) in zip(lines, parsed).enumerated() {
            let ns = line as NSString
            let content = ns.substring(from: (info.indent as NSString).length + info.prefixLength)
            // Headings don't keep list indentation.
            let indent = [.title, .heading, .subheading].contains(target) ? "" : info.indent
            let prefix = target == .numbered ? "\(i + 1). " : target.prefix
            let newLine = indent + prefix + content
            if i == 0 { caretShift = (newLine as NSString).length - ns.length }
            newLines.append(newLine)
        }
        let replacement = newLines.joined(separator: "\n") + (trailingNewline ? "\n" : "")
        let newSelection = if selection.length == 0 {
            NSRange(location: max(linesRange.location, selection.location + caretShift), length: 0)
        } else {
            NSRange(location: linesRange.location,
                    length: (replacement as NSString).length - (trailingNewline ? 1 : 0))
        }
        return MarkdownFormattingEdit(range: linesRange, replacement: replacement, selection: newSelection)
    }

    /// Indents (one tab) or outdents the selected lines.
    public static func indent(_ deeper: Bool, in text: String, selection: NSRange) -> MarkdownFormattingEdit {
        let ns = text as NSString
        let linesRange = ns.lineRange(for: selection)
        let block = ns.substring(with: linesRange)
        var lines = block.components(separatedBy: "\n")
        let trailingNewline = block.hasSuffix("\n")
        if trailingNewline { lines.removeLast() }
        var firstShift = 0
        let newLines = lines.enumerated().map { i, line -> String in
            let result: String
            if deeper {
                result = "\t" + line
            } else if line.hasPrefix("\t") {
                result = String(line.dropFirst())
            } else {
                let spaces = line.prefix(4).prefix { $0 == " " }.count
                result = String(line.dropFirst(spaces))
            }
            if i == 0 { firstShift = (result as NSString).length - (line as NSString).length }
            return result
        }
        let replacement = newLines.joined(separator: "\n") + (trailingNewline ? "\n" : "")
        let newSelection = selection.length == 0
            ? NSRange(location: max(linesRange.location, selection.location + firstShift), length: 0)
            : NSRange(
                location: linesRange.location,
                length: (replacement as NSString).length - (trailingNewline ? 1 : 0),
            )
        return MarkdownFormattingEdit(range: linesRange, replacement: replacement, selection: newSelection)
    }

    /// An empty table with a header row, on lines of its own, with the caret in the first header cell.
    public static func insertTable(columns: Int = 2, rows: Int = 2, in text: String,
                                   selection: NSRange) -> MarkdownFormattingEdit
    {
        let ns = text as NSString
        let columns = max(1, columns), rows = max(1, rows)
        func row(_ cells: [String]) -> String { "| " + cells.joined(separator: " | ") + " |" }
        let header = row((1 ... columns).map { _ in "   " })
        let delimiter = "|" + Array(repeating: "-----", count: columns).joined(separator: "|") + "|"
        let body = (0 ..< rows).map { _ in row((1 ... columns).map { _ in "   " }) }
        var table = ([header, delimiter] + body).joined(separator: "\n")

        // Blank line before and after unless already at a block boundary.
        let start = selection.location
        let end = NSMaxRange(selection)
        let before = start > 0 ? ns.substring(with: NSRange(location: 0, length: start)) : ""
        let after = end < ns.length ? ns.substring(from: end) : ""
        var lead = ""
        if !before.isEmpty {
            if !before.hasSuffix("\n") { lead = "\n\n" } else if !before.hasSuffix("\n\n") { lead = "\n" }
        }
        let trail = after.hasPrefix("\n\n") ? "" : (after.hasPrefix("\n") ? "\n" : "\n\n")
        table = lead + table + trail
        let caret = selection.location + (lead as NSString).length + 2
        return MarkdownFormattingEdit(
            range: selection,
            replacement: table,
            selection: NSRange(location: caret, length: 0),
        )
    }
}

// MARK: - Checklists

extension MarkdownFormatting {
    /// What to do with a checklist.
    public enum ChecklistAction: Sendable {
        /// Checks the selected items (unchecks them when they're all checked);
        /// lines that aren't items yet become unchecked items.
        case toggleChecked
        case checkAll, uncheckAll
        case moveCheckedToBottom
        case deleteChecked
    }

    private static let taskLine = try? NSRegularExpression(pattern: #"^([ \t]*)([-*+]|\d{1,9}[.)])([ \t]+)\[([ xX])\]"#)

    /// `(indent width, checked)` when `line` is a task item.
    static func taskInfo(_ line: String) -> (indent: Int, checked: Bool, box: NSRange)? {
        let ns = line as NSString
        guard let m = taskLine?.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let indent = ns.substring(with: m.range(at: 1)).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let mark = ns.substring(with: m.range(at: 4))
        let box = NSRange(location: m.range(at: 4).location - 1, length: 3)
        return (indent, mark != " ", box)
    }

    /// Applies `action` to the checklist at the selection (the consecutive
    /// task lines around it, nested items included).
    public static func checklist(_ action: ChecklistAction, in text: String,
                                 selection: NSRange) -> MarkdownFormattingEdit?
    {
        let ns = text as NSString
        if case .toggleChecked = action {
            return toggleChecked(in: text, selection: selection)
        }
        guard let block = checklistBlock(in: ns, at: selection.location) else { return nil }
        var lines = ns.substring(with: block).components(separatedBy: "\n")
        let trailingNewline = lines.last == ""
        if trailingNewline { lines.removeLast() }

        switch action {
        case .checkAll, .uncheckAll:
            lines = lines.map { setChecked(action == .checkAll, line: $0) }
        case .moveCheckedToBottom:
            lines = sortedCheckedLast(lines)
        case .deleteChecked:
            lines = groups(lines).filter { !($0.checked) }.flatMap(\.lines)
        case .toggleChecked:
            break
        }
        let replacement = lines.joined(separator: "\n") + (trailingNewline && !lines.isEmpty ? "\n" : "")
        let caret = min(selection.location, block.location + (replacement as NSString).length)
        return MarkdownFormattingEdit(
            range: block,
            replacement: replacement,
            selection: NSRange(location: caret, length: 0),
        )
    }

    /// The checkbox at `boxLocation` toggled; with `moveCheckedToBottom`, a
    /// newly checked item also moves below its unchecked siblings. One edit.
    public static func toggleCheckbox(at boxLocation: Int, in text: String,
                                      moveCheckedToBottom: Bool) -> MarkdownFormattingEdit?
    {
        let ns = text as NSString
        let lineRange = ns.lineRange(for: NSRange(location: boxLocation, length: 0))
        let line = ns.substring(with: lineRange).trimmingCharacters(in: .newlines)
        guard let info = taskInfo(line) else { return nil }
        let toggled = setChecked(!info.checked, line: line)
        guard moveCheckedToBottom, !info.checked, let block = checklistBlock(in: ns, at: boxLocation) else {
            let range = NSRange(location: lineRange.location, length: (line as NSString).length)
            return MarkdownFormattingEdit(
                range: range,
                replacement: toggled,
                selection: NSRange(location: lineRange.location, length: 0),
            )
        }
        var lines = ns.substring(with: block).components(separatedBy: "\n")
        let trailingNewline = lines.last == ""
        if trailingNewline { lines.removeLast() }
        let index = ns.substring(with: NSRange(location: block.location, length: lineRange.location - block.location))
            .components(separatedBy: "\n").count - 1
        guard lines.indices.contains(index) else { return nil }
        lines[index] = toggled
        let sorted = sortedCheckedLast(lines)
        let replacement = sorted.joined(separator: "\n") + (trailingNewline ? "\n" : "")
        return MarkdownFormattingEdit(
            range: block,
            replacement: replacement,
            selection: NSRange(location: block.location, length: 0),
        )
    }

    private static func toggleChecked(in text: String, selection: NSRange) -> MarkdownFormattingEdit {
        let ns = text as NSString
        let linesRange = ns.lineRange(for: selection)
        let block = ns.substring(with: linesRange)
        var lines = block.components(separatedBy: "\n")
        let trailingNewline = block.hasSuffix("\n")
        if trailingNewline { lines.removeLast() }
        let infos = lines.map(taskInfo)
        if infos.allSatisfy({ $0 == nil }) {
            return setBlock(.task, in: text, selection: selection)
        }
        let check = infos.contains { $0 != nil && $0!.checked == false }
        let newLines = lines.map { taskInfo($0) == nil ? $0 : setChecked(check, line: $0) }
        let replacement = newLines.joined(separator: "\n") + (trailingNewline ? "\n" : "")
        return MarkdownFormattingEdit(range: linesRange, replacement: replacement, selection: selection)
    }

    private static func setChecked(_ checked: Bool, line: String) -> String {
        guard let info = taskInfo(line) else { return line }
        return (line as NSString).replacingCharacters(in: info.box, with: checked ? "[x]" : "[ ]")
    }

    /// Consecutive lines that are task items or nested under one.
    static func checklistBlock(in ns: NSString, at location: Int) -> NSRange? {
        let here = ns.lineRange(for: NSRange(location: min(location, ns.length), length: 0))
        func isPart(_ range: NSRange) -> Bool {
            let line = ns.substring(with: range).trimmingCharacters(in: .newlines)
            if taskInfo(line) != nil { return true }
            // A continuation nested under an item (indented, not blank).
            return !line.trimmingCharacters(in: .whitespaces).isEmpty && (line.hasPrefix("  ") || line.hasPrefix("\t"))
        }
        guard taskInfo(ns.substring(with: here).trimmingCharacters(in: .newlines)) != nil || isPart(here)
        else { return nil }
        var start = here.location
        while start > 0 {
            let prev = ns.lineRange(for: NSRange(location: start - 1, length: 0))
            guard isPart(prev) else { break }
            start = prev.location
        }
        var end = NSMaxRange(here)
        while end < ns.length {
            let next = ns.lineRange(for: NSRange(location: end, length: 0))
            guard isPart(next) else { break }
            end = NSMaxRange(next)
        }
        // Don't take a trailing blank line.
        return NSRange(location: start, length: end - start)
    }

    /// Items with the lines nested under them; lines before the first item stay first.
    private static func groups(_ lines: [String]) -> [(lines: [String], checked: Bool)] {
        var result: [(lines: [String], checked: Bool)] = []
        var baseIndent: Int?
        for line in lines {
            if let info = taskInfo(line), info.indent <= (baseIndent ?? info.indent) {
                baseIndent = baseIndent ?? info.indent
                result.append(([line], info.checked))
            } else if result.isEmpty {
                result.append(([line], false))
            } else {
                result[result.count - 1].lines.append(line)
            }
        }
        return result
    }

    private static func sortedCheckedLast(_ lines: [String]) -> [String] {
        let all = groups(lines)
        return (all.filter { !$0.checked } + all.filter(\.checked)).flatMap(\.lines)
    }

    /// `(done, total)` task items in `text`, for progress in note lists.
    public static func checklistProgress(in text: String) -> (done: Int, total: Int) {
        var done = 0, total = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if let info = taskInfo(String(line)) { total += 1; if info.checked { done += 1 } }
        }
        return (done, total)
    }
}
