//
//  MarkdownComponentsBuilder.swift
//  MarkdownEngine
//
//  Declarative `@resultBuilder` DSL that maps `remark-directive` syntax in the
//  markdown source to SwiftUI views.
//

import SwiftUI

// MARK: - Components

/// Shows `content` in place of every `:name[label]{…}` and `::name[label]{…}` directive.
public func Component<Props: MarkdownComponent, Content: View>(
    _: Props.Type,
    @ViewBuilder content: @escaping @MainActor (Props) -> Content,
) -> MarkdownComponentRegistration {
    MarkdownComponentRegistration(isContainer: false) { (input: TypedComponentHost<Props, Content>.Input, _) in
        content(input.props)
    }
}

/// Shows `content` in place of every `:name[label]{…}` and `::name[label]{…}` directive,
/// with a context to edit the directive through.
public func Component<Props: MarkdownComponent, Content: View>(
    _: Props.Type,
    @ViewBuilder content: @escaping @MainActor (Props, MarkdownComponentContext<Props>) -> Content,
) -> MarkdownComponentRegistration {
    MarkdownComponentRegistration(isContainer: false) { (input: TypedComponentHost<Props, Content>.Input, actions) in
        content(input.props, MarkdownComponentContext(actions: actions, form: input.form, isEditable: input.isEditable))
    }
}

/// Shows `content` in place of every `:::name[label]{…}` block. The Markdown between its
/// fences arrives untouched, to show or to edit in whatever way the view likes.
public func Component<Props: MarkdownComponent, Content: View>(
    _: Props.Type,
    @ViewBuilder content: @escaping @MainActor (Props, String, MarkdownContainerContext<Props>) -> Content,
) -> MarkdownComponentRegistration {
    MarkdownComponentRegistration(isContainer: true) { (input: TypedComponentHost<Props, Content>.Input, actions) in
        content(input.props, input.body, MarkdownContainerContext(actions: actions, isEditable: input.isEditable))
    }
}

// MARK: - Modifier

public extension NativeTextViewWrapper {
    /// Declares the SwiftUI views this editor shows in place of `remark-directive` syntax.
    /// Directives without one stay plain text.
    ///
    /// ```swift
    /// NativeTextViewWrapper(text: $text)
    ///     .components {
    ///         Component(Badge.self) { badge in BadgeView(badge) }
    ///         Component(Callout.self) { callout, body, context in
    ///             CalloutView(callout, body: body) { context.update(callout, body: $0) }
    ///         }
    ///     }
    /// ```
    func components(@MarkdownComponentsBuilder _ build: () -> [MarkdownComponentRegistration]) -> Self {
        var copy = self
        copy.componentRegistry = MarkdownComponentRegistry(build())
        return copy
    }
}

// MARK: - Result builder

@resultBuilder
public struct MarkdownComponentsBuilder {
    public static func buildArray(_ components: [[MarkdownComponentRegistration]]) -> [MarkdownComponentRegistration] {
        components.flatMap(\.self)
    }

    public static func buildBlock(_ components: [MarkdownComponentRegistration]...) -> [MarkdownComponentRegistration] {
        components.flatMap(\.self)
    }

    public static func buildEither(first component: [MarkdownComponentRegistration])
        -> [MarkdownComponentRegistration]
    {
        component
    }

    public static func buildEither(second component: [MarkdownComponentRegistration])
        -> [MarkdownComponentRegistration]
    {
        component
    }

    public static func buildExpression(_ expression: MarkdownComponentRegistration) -> [MarkdownComponentRegistration] {
        [expression]
    }

    public static func buildExpression(_ expression: [MarkdownComponentRegistration])
        -> [MarkdownComponentRegistration]
    {
        expression
    }

    public static func buildLimitedAvailability(
        _ component: [MarkdownComponentRegistration],
    ) -> [MarkdownComponentRegistration] {
        component
    }

    public static func buildOptional(_ component: [MarkdownComponentRegistration]?) -> [MarkdownComponentRegistration] {
        component ?? []
    }
}
