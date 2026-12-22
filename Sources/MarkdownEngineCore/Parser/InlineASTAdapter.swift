//
//  InlineASTAdapter.swift
//  MarkdownEngine
//
//  Phase 2.5 bridge: flattens an inline AST (`[InlineNode]`) into the legacy
//  `[MarkdownToken]` shape the existing styler consumes. Walking the tree and
//  emitting one token per markup node (recursing into children) reproduces the
//  legacy tokenizer's flat, overlapping token set — so the new AST parser can
//  feed the unchanged styler. `.text` nodes carry no token.
//

import Foundation

enum InlineASTAdapter {
    static func tokens(from nodes: [InlineNode]) -> [MarkdownToken] {
        var result: [MarkdownToken] = []
        for node in nodes { append(node, to: &result) }
        return result
    }

    private static func append(_ node: InlineNode, to result: inout [MarkdownToken]) {
        switch node {
        case .text:
            break

        case let .code(range, content):
            let open = NSRange(location: range.location, length: content.location - range.location)
            let close = NSRange(location: NSMaxRange(content), length: NSMaxRange(range) - NSMaxRange(content))
            result.append(MarkdownToken(
                kind: .inlineCode,
                range: range,
                contentRange: content,
                markerRanges: [open, close],
            ))

        case let .emphasis(kind, range, markers, children):
            let tokenKind: MarkdownTokenKind = kind == .italic ? .italic : (kind == .bold ? .bold : .boldItalic)
            result.append(MarkdownToken(kind: tokenKind, range: range,
                                        contentRange: between(markers), markerRanges: markers))
            children.forEach { append($0, to: &result) }

        case let .link(range, textRange, _, markers, children):
            result.append(MarkdownToken(kind: .link, range: range, contentRange: textRange, markerRanges: markers))
            children.forEach { append($0, to: &result) }

        case let .image(range, alt, _, markers):
            result.append(MarkdownToken(kind: .imageLink, range: range, contentRange: alt, markerRanges: markers))

        case let .strikethrough(range, markers, children):
            result.append(MarkdownToken(kind: .strikethrough, range: range,
                                        contentRange: between(markers), markerRanges: markers))
            children.forEach { append($0, to: &result) }

        case let .mark(range, markers, children):
            result.append(MarkdownToken(kind: .mark, range: range,
                                        contentRange: between(markers), markerRanges: markers))
            children.forEach { append($0, to: &result) }

        case let .inlineLatex(range, content, markers):
            result.append(MarkdownToken(kind: .inlineLatex, range: range, contentRange: content, markerRanges: markers))

        case let .escape(range, character, marker):
            result.append(MarkdownToken(
                kind: .backslashEscape,
                range: range,
                contentRange: character,
                markerRanges: [marker],
            ))

        case let .textDirective(head, range):
            result.append(MarkdownToken(directive: .textDirective, head: head, range: range))
        }
    }

    /// Content range between a `[open, close]` marker pair.
    private static func between(_ markers: [NSRange]) -> NSRange {
        let start = NSMaxRange(markers[0])
        return NSRange(location: start, length: markers[1].location - start)
    }
}
