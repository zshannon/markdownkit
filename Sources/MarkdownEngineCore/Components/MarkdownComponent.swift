//
//  MarkdownComponent.swift
//  MarkdownEngine
//
//  The props of a SwiftUI view written as a `remark-directive` in the
//  markdown source, and what that view can ask of the editor around it.
//

import Foundation

/// The props of a SwiftUI view that stands in for a directive named ``name``.
///
/// Follows [`remark-directive`
/// 4.0.0](https://github.com/remarkjs/remark-directive/tree/23b8f416da165b6ddaa4c5e7e82addaf6dcb96a9)
/// / [`micromark-extension-directive`
/// 4.0.0](https://github.com/micromark/micromark-extension-directive/tree/d56ea8df2d3308f4f302ac2b260a2b700172f63b)
/// syntax. Properties are read from the directive's attributes by their coding keys: `label` is the
/// `[label]`, `id` also comes from `#id`, and `classes` (`[String]`) or `class` from `.class`.
/// A `Bool` is a bare name, off when it isn't there. Anything else that may be left out has
/// to be optional. The number of colons in the source decides whether the view sits
/// inside a line (`:name[label]{…}`), on its own line (`::name…`) or around a body
/// (`:::name…` through `:::`).
///
/// ```swift
/// struct YouTube: MarkdownComponent {
///     static let name = "youtube"
///     var autoplay: Bool
///     let id: String
///     var start: Int?
/// }
/// // ::youtube{autoplay id=dQw4w9WgXcQ start=42}
/// ```
public protocol MarkdownComponent: Codable, Equatable, Sendable {
    /// What follows the colons: a letter, then letters, digits, `-` or `_`.
    static var name: String { get }
}

/// Lets the view of a `:name` or `::name` directive edit its own source.
@MainActor
public struct MarkdownComponentContext<Props: MarkdownComponent> {
    let actions: MarkdownComponentActions
    let form: MarkdownDirective.Form
    /// Whether the editor takes edits. Without that the other members do nothing.
    public let isEditable: Bool

    /// Shows the directive's Markdown in place of the view, with the caret in it.
    public func startEditing() {
        guard isEditable else { return }
        actions.revealSource()
    }

    /// Rewrites the directive from `props` alone, so attributes they don't have are dropped.
    public func update(_ props: Props) {
        guard isEditable else { return }
        actions.rewrite(props, form: form)
    }
}

/// Lets the view of a `:::name` directive edit its own source.
@MainActor
public struct MarkdownContainerContext<Props: MarkdownComponent> {
    let actions: MarkdownComponentActions
    /// Whether the editor takes edits. Without that the other members do nothing.
    public let isEditable: Bool

    /// Shows the directive's Markdown in place of the view, with the caret in it.
    public func startEditing() {
        guard isEditable else { return }
        actions.revealSource()
    }

    /// Rewrites the directive, fences included, from `props` and `body` alone.
    public func update(_ props: Props, body: String) {
        guard isEditable else { return }
        actions.rewrite(props, body: body, form: .container)
    }
}

/// The editor's side of one hosted component.
@MainActor
struct MarkdownComponentActions {
    /// Replaces the directive's whole source.
    let replaceSource: @MainActor (String) -> Void
    let revealSource: @MainActor () -> Void

    fileprivate func rewrite(_ props: some MarkdownComponent, body: String = "", form: MarkdownDirective.Form) {
        do {
            try replaceSource(MarkdownDirectiveEncoder().encode(props, body: body, form: form).markdown())
        } catch {
            assertionFailure("\(type(of: props)) can't be written as a directive. \(error.localizedDescription)")
        }
    }
}
