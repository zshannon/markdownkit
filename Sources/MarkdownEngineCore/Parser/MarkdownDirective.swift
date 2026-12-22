//
//  MarkdownDirective.swift
//  MarkdownEngine
//
//  `remark-directive` 4.0.0 syntax: `:name[label]{attributes}` inside a line,
//  `::name…` as a line of its own, and `:::name…` through a closing `:::`
//  around a body. Recognizing one never depends on which components an editor
//  has registered, so the parser caches stay valid for every editor.
//
//  Reference grammar (remark-directive 4.0.0 / micromark-extension-directive 4.0.0):
//  - https://github.com/remarkjs/remark-directive/tree/23b8f416da165b6ddaa4c5e7e82addaf6dcb96a9
//  - https://github.com/micromark/micromark-extension-directive/blob/d56ea8df2d3308f4f302ac2b260a2b700172f63b/dev/lib/directive-text.js
//  - https://github.com/micromark/micromark-extension-directive/blob/d56ea8df2d3308f4f302ac2b260a2b700172f63b/dev/lib/directive-leaf.js
//  - https://github.com/micromark/micromark-extension-directive/blob/d56ea8df2d3308f4f302ac2b260a2b700172f63b/dev/lib/directive-container.js
//  - https://github.com/micromark/micromark-extension-directive/blob/d56ea8df2d3308f4f302ac2b260a2b700172f63b/dev/lib/factory-name.js
//  - https://github.com/micromark/micromark-extension-directive/blob/d56ea8df2d3308f4f302ac2b260a2b700172f63b/dev/lib/factory-label.js
//

import Foundation

/// One directive, read from its source.
struct MarkdownDirective: Equatable, Sendable {
    enum Form: Sendable {
        /// `:::name`, whose body is raw text to everything but its component.
        case container
        /// `::name`, a line of its own.
        case leaf
        /// `:name`, inside a line.
        case text
    }

    var attributes = MarkdownDirectiveAttributes()
    /// The lines between a container's fences, empty for the other forms.
    var body = ""
    let form: Form
    var label: String?
    let name: String
}

extension MarkdownDirective {
    /// Reads a directive that starts and ends with `source`.
    init?(source: String) {
        let ns = source as NSString
        let colons = Self.colonCount(in: ns)
        guard colons > 0, let head = Head(at: colons, in: ns) else { return nil }
        attributes = head.attributes.flatMap { MarkdownDirectiveAttributes(source: ns.substring(with: $0)) }
            ?? MarkdownDirectiveAttributes()
        form = switch colons {
        case 1: .text
        case 2: .leaf
        default: .container
        }
        label = head.label.map { Self.unescapingLabel(ns.substring(with: $0)) }
        name = ns.substring(with: head.name)
        if form == .container {
            guard let range = Self.bodyRange(inContainer: ns) else { return nil }
            body = ns.substring(with: range)
        }
    }

    /// The directive's whole source, which reads back as the same directive.
    func markdown() -> String {
        let label = label.map { "[\(Self.escapingLabel($0))]" } ?? ""
        let head = name + label + attributes.markdown()
        switch form {
        case .container:
            let fence = String(repeating: ":", count: Self.fenceLength(around: body))
            return "\(fence)\(head)\n\(body)\n\(fence)"
        case .leaf:
            return "::\(head)"
        case .text:
            // A name alone is prose, like the `:30` in `10:30`.
            return ":\(head == name ? "\(name){}" : head)"
        }
    }

    // MARK: Lines

    /// The colons and head of a line that is only `::name…` or `:::name…`.
    static func line(_ line: String) -> (colons: Int, head: Head)? {
        guard line.hasPrefix("::") else { return nil }
        let ns = line as NSString
        let colons = colonCount(in: ns)
        guard let head = Head(at: colons, in: ns),
              ns.substring(from: head.end).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (colons, head)
    }

    /// The colons of a line that opens a container, negative if it closes one, or nil if it does neither.
    static func fence(_ line: String) -> Int? {
        if closesContainer(line, colons: 3) { return -colonCount(in: line as NSString) }
        return Self.line(line).flatMap { $0.colons > 2 ? $0.colons : nil }
    }

    /// Whether what is typed at `location` goes into an attribute block, complete or not.
    static func isInAttributes(at location: Int, in text: NSString) -> Bool {
        let line = text.lineRange(for: NSRange(location: location, length: 0))
        let before = text.substring(with: NSRange(location: line.location, length: location - line.location))
        guard before.utf8.contains(UInt8(ascii: "{")) else { return false }
        return before.contains(#/:[A-Za-z][\w-]*(?:\[.*\])?\{(?:[^}"']|"[^"]*(?:"|$)|'[^']*(?:'|$))*$/#)
    }

    /// Whether a line is only colons, and enough of them to close a container opened with `colons`.
    static func closesContainer(_ line: String, colons: Int) -> Bool {
        guard line.hasPrefix(":::") else { return false }
        let ns = line as NSString
        let count = colonCount(in: ns)
        return count >= colons && ns.substring(from: count).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// What lies between the fences of a container block, or nil while nothing closes it.
    static func bodyRange(inContainer ns: NSString) -> NSRange? {
        let opening = ns.lineRange(for: NSRange(location: 0, length: 0))
        let closing = ns.lineRange(for: NSRange(location: max(0, ns.length - 1), length: 0))
        guard closing.location > 0, closesContainer(ns.substring(with: closing), colons: colonCount(in: ns)) else {
            return nil
        }
        // The line break before the closing fence belongs to the fence.
        var contentsEnd = 0
        ns.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: closing.location - 1, length: 0))
        let start = NSMaxRange(opening)
        return NSRange(location: start, length: max(0, contentsEnd - start))
    }

    static func colonCount(at start: Int = 0, in ns: NSString) -> Int {
        var end = start
        while end < ns.length, ns.character(at: end) == 0x3A { end += 1 }
        return end - start
    }

    /// Enough colons that no line of `body` can close the container early.
    private static func fenceLength(around body: String) -> Int {
        let runs = body.components(separatedBy: .newlines).map { line in
            line.drop { $0 == " " || $0 == "\t" }.prefix { $0 == ":" }.count
        }
        return max(3, (runs.max() ?? 0) + 1)
    }

    // MARK: Label

    /// Escapes brackets, and only those backslashes that would read as an escape themselves.
    private static func escapingLabel(_ label: String) -> String {
        label.replacing(#/[\[\]]|\\(?=[\[\]\\]|$)/#) { "\\\($0.output)" }
    }

    private static func unescapingLabel(_ source: String) -> String {
        source.replacing(#/\\([\[\]\\])/#) { $0.output.1 }
    }
}

extension MarkdownDirective {
    /// `name[label]{attributes}`, which every form has after its colons. A label or an attribute
    /// block that doesn't parse is left out, along with everything behind it.
    struct Head: Equatable, Sendable {
        /// With its braces.
        let attributes: NSRange?
        let end: Int
        /// Without its brackets.
        let label: NSRange?
        let name: NSRange

        init?(at start: Int, in ns: NSString) {
            var cursor = start
            while cursor < ns.length, Self.isNameCharacter(ns.character(at: cursor), first: cursor == start) { cursor += 1 }
            guard cursor > start else { return nil }
            name = NSRange(location: start, length: cursor - start)
            label = Self.label(at: cursor, in: ns)
            if let label { cursor = NSMaxRange(label) + 1 }
            attributes = Self.attributes(at: cursor, in: ns)
            end = attributes.map(NSMaxRange) ?? cursor
        }

        private init(attributes: NSRange?, end: Int, label: NSRange?, name: NSRange) {
            self.attributes = attributes
            self.end = end
            self.label = label
            self.name = name
        }

        func shifted(by delta: Int) -> Self {
            func move(_ range: NSRange) -> NSRange { NSRange(location: range.location + delta, length: range.length) }
            return Self(attributes: attributes.map(move), end: end + delta, label: label.map(move), name: move(name))
        }

        /// The text up to the bracket that balances the one at `open`, on the same line.
        private static func label(at open: Int, in ns: NSString) -> NSRange? {
            guard open < ns.length, ns.character(at: open) == 0x5B else { return nil }          // [
            var depth = 0
            var cursor = open
            while cursor < ns.length {
                switch ns.character(at: cursor) {
                case 0x0A, 0x0D: return nil
                case 0x5B: depth += 1
                case 0x5C where cursor + 1 < ns.length && (0x5B...0x5D).contains(ns.character(at: cursor + 1)):
                    cursor += 1                                                                 // \[ \\ \]
                case 0x5D:                                                                      // ]
                    depth -= 1
                    if depth == 0 { return NSRange(location: open + 1, length: cursor - open - 1) }
                default: break
                }
                cursor += 1
            }
            return nil
        }

        /// The valid `{…}` block at `open`, on the same line. A quoted value may hold a brace.
        private static func attributes(at open: Int, in ns: NSString) -> NSRange? {
            guard open < ns.length, ns.character(at: open) == 0x7B else { return nil }          // {
            var cursor = open + 1
            var quote: unichar?
            while cursor < ns.length {
                let character = ns.character(at: cursor)
                switch character {
                case 0x0A, 0x0D: return nil
                case 0x22, 0x27:                                                                // " '
                    if quote == nil { quote = character } else if quote == character { quote = nil }
                case 0x5C where cursor + 1 < ns.length && ns.character(at: cursor + 1) == quote: // \
                    cursor += 1
                case 0x7D where quote == nil:                                                   // }
                    let block = NSRange(location: open, length: cursor + 1 - open)
                    return MarkdownDirectiveAttributes(source: ns.substring(with: block)) == nil ? nil : block
                default: break
                }
                cursor += 1
            }
            return nil
        }

        private static func isNameCharacter(_ c: unichar, first: Bool) -> Bool {
            let isLetter = (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c)
            return isLetter || !first && ((0x30...0x39).contains(c) || c == 0x2D || c == 0x5F)
        }
    }
}
