//
//  MarkdownDirectiveAttributes.swift
//  MarkdownEngine
//
//  A directive's attribute block (`::youtube{#intro .wide autoplay}`), read the
//  way `remark-directive` 4.0.0 does. Besides what `MarkdownAttributes` has, it may
//  hold flags (`autoplay`), joined shortcuts (`.a.b`), `'` quotes and character
//  references.
//
//  Reference grammar (micromark-extension-directive 4.0.0):
//  - https://github.com/micromark/micromark-extension-directive/blob/d56ea8df2d3308f4f302ac2b260a2b700172f63b/dev/lib/factory-attributes.js
//

import Foundation

struct MarkdownDirectiveAttributes: Equatable, Sendable {
    enum Item: Equatable, Sendable {
        case `class`(String)
        /// A bare name, e.g. `autoplay`.
        case flag(String)
        case id(String)
        case pair(key: String, value: String)
    }

    var items: [Item] = []
}

extension MarkdownDirectiveAttributes {
    /// Parses a full block including the braces; nil if it isn't valid attribute syntax.
    init?(source: String) {
        guard source.hasPrefix("{"), source.hasSuffix("}"), source.count >= 2 else { return nil }
        var rest = source.unicodeScalars.dropFirst().dropLast()
        rest = rest.drop(while: Self.isSpace)
        while let first = rest.first {
            let isShortcut = first == "." || first == "#"
            if isShortcut { rest.removeFirst() }
            let name = Self.removePrefix(of: &rest, while: MarkdownAttributes.isNameChar)
            guard !name.isEmpty else { return nil }
            if isShortcut {
                items.append(first == "." ? .class(name) : .id(name))
                if rest.first == "." || rest.first == "#" { continue }
            } else if rest.first == "=" {
                rest.removeFirst()
                guard let value = Self.removeValue(from: &rest) else { return nil }
                items.append(.pair(key: name, value: value))
            } else {
                items.append(.flag(name))
            }
            // Entries are separated by whitespace.
            guard rest.first.map(Self.isSpace) ?? true else { return nil }
            rest = rest.drop(while: Self.isSpace)
        }
    }

    /// The block as markdown, or "" when empty. Only character references can stand for a quote or a
    /// line break.
    func markdown() -> String {
        guard !items.isEmpty else { return "" }
        let parts = items.map { item in
            switch item {
            case let .class(name): ".\(name)"
            case let .flag(name): name
            case let .id(id): "#\(id)"
            case let .pair(key, value): "\(key)=\(Self.quotingIfNeeded(value))"
            }
        }
        return "{\(parts.joined(separator: " "))}"
    }

    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar == " " || scalar == "\t"
    }

    private static func quotingIfNeeded(_ value: String) -> String {
        let isBare = !value.isEmpty && value.unicodeScalars.allSatisfy {
            MarkdownAttributes.isValueChar($0) && !"&'<>`".unicodeScalars.contains($0)
        }
        if isBare { return value }
        // Other parsers know more references, some without their `;`. `?a=1&b=2` holds none.
        let literal = value.replacing(#/&(?=#|[A-Za-z][A-Za-z0-9]*(?![A-Za-z0-9=]))/#, with: "&amp;")
        var quoted = literal.unicodeScalars.map { scalar in
            scalar == "\"" ? "&quot;" : CharacterSet.newlines.contains(scalar) ? "&#\(scalar.value);" : String(scalar)
        }.joined()
        // A last backslash would escape the closing quote.
        if quoted.hasSuffix("\\") { quoted = quoted.dropLast() + "&#92;" }
        return "\"\(quoted)\""
    }

    private static func removePrefix(
        of rest: inout Substring.UnicodeScalarView, while predicate: (Unicode.Scalar) -> Bool,
    ) -> String {
        let prefix = rest.prefix(while: predicate)
        rest = rest[prefix.endIndex...]
        return String(prefix)
    }

    /// The value behind a `=`, or nil if there is none or its quote doesn't close.
    private static func removeValue(from rest: inout Substring.UnicodeScalarView) -> String? {
        guard let quote = rest.first, quote == "\"" || quote == "'" else {
            let bare = removePrefix(of: &rest, while: MarkdownAttributes.isValueChar)
            return bare.isEmpty ? nil : bare
        }
        rest.removeFirst()
        var value = String.UnicodeScalarView()
        while let scalar = rest.popFirst() {
            if scalar == quote { return resolvingReferences(in: String(value)) }
            // A backslash is just that, unless it escapes the quote.
            value.append(scalar == "\\" && rest.first == quote ? rest.removeFirst() : scalar)
        }
        return nil
    }

    /// `&quot;`, `&amp;` and numeric references as the characters they stand for.
    private static func resolvingReferences(in value: String) -> String {
        value.replacing(#/&(?:(amp)|(quot)|#([0-9]+)|#[xX]([0-9a-fA-F]+));/#) { match in
            if match.1 != nil { return "&" }
            if match.2 != nil { return "\"" }
            let code = match.3.flatMap { UInt32($0) } ?? match.4.flatMap { UInt32($0, radix: 16) }
            return code.flatMap(Unicode.Scalar.init).map(String.init) ?? String(match.0)
        }
    }
}
