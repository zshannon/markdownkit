//
//  MarkdownToolbarItem.swift
//  MarkdownEngine
//
//  Declarative toolbar DSL primitives, formatting descriptors, and the lazy
//  editor context passed to `.toolbar { editor in ... }`.
//

import Foundation
import SwiftUI

// MARK: - Active annotations

/// Lightweight, view-free summary of an annotation overlapping a selection.
public struct MarkdownActiveAnnotation: Equatable {
    public let highlight: Color
    public let id: AnyHashable?
    public let range: Range<Int>

    public init(
        highlight: Color,
        id: AnyHashable? = nil,
        range: Range<Int>
    ) {
        self.highlight = highlight
        self.id = id
        self.range = range
    }
}

// MARK: - Context

/// Lazy forwarding handle passed into `.toolbar { editor in ... }`.
///
/// Constructing a context reads no observable properties; Observation tracks
/// only the properties the toolbar closure actually accesses.
@MainActor
public struct MarkdownToolbarContext {
    let controller: MarkdownEditorController

    init(controller: MarkdownEditorController) {
        self.controller = controller
    }

    public var activeAnnotations: [MarkdownActiveAnnotation] {
        controller.activeAnnotations
    }

    public var blockStyle: MarkdownFormatting.BlockStyle {
        controller.currentBlockStyle
    }

    public var hasSelection: Bool {
        controller.hasSelection
    }

    public var inlineStyles: Set<MarkdownFormatting.InlineStyle> {
        controller.currentInlineStyles
    }

    public var isEditing: Bool {
        controller.isEditing
    }

    public var isEditingAnything: Bool {
        controller.isEditingAnything
    }

    public var selection: Range<Int> {
        Range(controller.selection) ?? 0..<0
    }

    public func dismissKeyboard() {
        controller.endEditing()
    }

    public func insertText(_ text: String, actionName: String = "Insert") {
        controller.insertText(text, actionName: actionName)
    }

    public func showFind(replacing: Bool = false) {
        controller.showFind(replacing: replacing)
    }
}

// MARK: - Built-in formats

/// Built-in toolbar commands that derive their label, icon, active state, and
/// action directly from the editor.
public enum MarkdownToolbarFormat: Hashable, Sendable {
    case body
    case bold
    case bullet
    case code
    case dismissKeyboard
    case find
    case heading
    case indent
    case insertDivider
    case insertTable
    case italic
    case mark
    case numbered
    case outdent
    case quote
    case strikethrough
    case subheading
    case task
    case title
    case toggleChecklistChecked

    public var displayText: String? {
        switch self {
        case .heading:
            "H2"
        case .subheading:
            "H3"
        case .title:
            "H1"
        default:
            nil
        }
    }

    public var systemImage: String? {
        switch self {
        case .body:
            nil
        case .bold:
            "bold"
        case .bullet:
            "list.bullet"
        case .code:
            "chevron.left.forwardslash.chevron.right"
        case .dismissKeyboard:
            "keyboard.chevron.compact.down"
        case .find:
            "magnifyingglass"
        case .heading:
            nil
        case .indent:
            "increase.indent"
        case .insertDivider:
            "minus"
        case .insertTable:
            "tablecells"
        case .italic:
            "italic"
        case .mark:
            "highlighter"
        case .numbered:
            "list.number"
        case .outdent:
            "decrease.indent"
        case .quote:
            "text.quote"
        case .strikethrough:
            "strikethrough"
        case .subheading:
            nil
        case .task:
            "checklist"
        case .title:
            nil
        case .toggleChecklistChecked:
            "checkmark.square"
        }
    }

    var requiresProse: Bool {
        switch self {
        case .body, .bullet, .heading, .indent, .insertDivider, .insertTable, .numbered, .outdent, .quote, .subheading, .task, .title, .toggleChecklistChecked:
            true
        case .bold, .code, .dismissKeyboard, .find, .italic, .mark, .strikethrough:
            false
        }
    }

    public var title: String {
        switch self {
        case .body:
            "Body"
        case .bold:
            "Bold"
        case .bullet:
            "Bullet List"
        case .code:
            "Code"
        case .dismissKeyboard:
            "Dismiss Keyboard"
        case .find:
            "Find"
        case .heading:
            "Heading 2"
        case .indent:
            "Indent"
        case .insertDivider:
            "Divider"
        case .insertTable:
            "Table"
        case .italic:
            "Italic"
        case .mark:
            "Highlight"
        case .numbered:
            "Numbered List"
        case .outdent:
            "Outdent"
        case .quote:
            "Quote"
        case .strikethrough:
            "Strikethrough"
        case .subheading:
            "Heading 3"
        case .task:
            "Checklist"
        case .title:
            "Heading 1"
        case .toggleChecklistChecked:
            "Toggle Check"
        }
    }

    @MainActor
    public func isActive(in context: MarkdownToolbarContext) -> Bool {
        switch self {
        case .body:
            context.blockStyle == .body
        case .bold:
            context.inlineStyles.contains(.bold)
        case .bullet:
            context.blockStyle == .bullet
        case .code:
            context.inlineStyles.contains(.code)
        case .dismissKeyboard, .find, .indent, .insertDivider, .insertTable, .outdent, .toggleChecklistChecked:
            false
        case .heading:
            context.blockStyle == .heading
        case .italic:
            context.inlineStyles.contains(.italic)
        case .mark:
            context.inlineStyles.contains(.mark)
        case .numbered:
            context.blockStyle == .numbered
        case .quote:
            context.blockStyle == .quote
        case .strikethrough:
            context.inlineStyles.contains(.strikethrough)
        case .subheading:
            context.blockStyle == .subheading
        case .task:
            context.blockStyle == .task
        case .title:
            context.blockStyle == .title
        }
    }

    @MainActor
    public func trigger(in context: MarkdownToolbarContext) {
        let controller = context.controller
        switch self {
        case .body:
            controller.setBlockStyle(.body)
        case .bold:
            controller.toggle(.bold)
        case .bullet:
            controller.setBlockStyle(.bullet)
        case .code:
            controller.toggle(.code)
        case .dismissKeyboard:
            controller.endEditing()
        case .find:
            controller.showFind(replacing: false)
        case .heading:
            controller.setBlockStyle(.heading)
        case .indent:
            controller.indent()
        case .insertDivider:
            controller.insertText("\n---\n", actionName: "Insert Divider")
        case .insertTable:
            controller.insertTable()
        case .italic:
            controller.toggle(.italic)
        case .mark:
            controller.toggle(.mark)
        case .numbered:
            controller.setBlockStyle(.numbered)
        case .outdent:
            controller.outdent()
        case .quote:
            controller.setBlockStyle(.quote)
        case .strikethrough:
            controller.toggle(.strikethrough)
        case .subheading:
            controller.setBlockStyle(.subheading)
        case .task:
            controller.setBlockStyle(.task)
        case .title:
            controller.setBlockStyle(.title)
        case .toggleChecklistChecked:
            controller.checklist(.toggleChecked)
        }
    }
}

// MARK: - Toolbar item

/// One entry produced inside a `@MarkdownToolbarBuilder` closure.
public struct MarkdownToolbarItem {
    struct ButtonSpec {
        let action: @MainActor () -> Void
        let customLabel: AnyView?
        let displayText: String?
        let id: AnyHashable?
        let isActive: Bool
        var isTextOnly: Bool {
            displayText != nil || (customLabel == nil && systemImage == nil)
        }
        let systemImage: String?
        let title: String
    }

    enum Kind {
        case badge(String)
        case button(ButtonSpec)
        case defaultFormatting
        case divider
        case format(MarkdownToolbarFormat)
        case pinned([MarkdownToolbarItem])
        case spacer(minLength: CGFloat?)
    }

    public var isDisabled: Bool
    let kind: Kind

    init(isDisabled: Bool = false, kind: Kind) {
        self.isDisabled = isDisabled
        self.kind = kind
    }

    public func disabled(_ isDisabled: Bool = true) -> MarkdownToolbarItem {
        var copy = self
        copy.isDisabled = isDisabled
        return copy
    }

    @MainActor
    static func expandedDefaultFormatting(for controller: MarkdownEditorController) -> [MarkdownToolbarItem] {
        guard let cell = controller.tableCell else {
            return [
                Format(.title),
                Format(.heading),
                Format(.subheading),
                MarkdownToolbarItem(kind: .divider),
                Format(.bold),
                Format(.italic),
                Format(.strikethrough),
                Format(.mark),
                Format(.code),
                MarkdownToolbarItem(kind: .divider),
                Format(.task),
                Format(.toggleChecklistChecked),
                Format(.bullet),
                Format(.numbered),
                Format(.quote),
                MarkdownToolbarItem(kind: .divider),
                Format(.outdent),
                Format(.indent),
                Format(.insertTable),
                Format(.insertDivider),
            ]
        }

        var items: [MarkdownToolbarItem] = []
        if let address = cell.address {
            items.append(MarkdownToolbarItem(kind: .badge(address)))
            items.append(MarkdownToolbarItem(kind: .divider))
        }
        items.append(contentsOf: [
            Format(.bold),
            Format(.italic),
            Format(.code),
            MarkdownToolbarItem(kind: .divider),
            Self.displayTextButton("SUM formula", displayText: "SUM", id: "table-sum") {
                controller.insertFunctionInTableCell("SUM")
            },
            Self.displayTextButton("AVG formula", displayText: "AVG", id: "table-avg") {
                controller.insertFunctionInTableCell("AVG")
            },
            Self.displayTextButton("COUNT formula", displayText: "COUNT", id: "table-count") {
                controller.insertFunctionInTableCell("COUNT")
            },
            Self.displayTextButton("Insert colon", displayText: ":", id: "table-colon") {
                controller.insertInTableCell(":")
            },
        ])
        return items
    }

    static func displayTextButton(
        _ title: String,
        displayText: String,
        id: AnyHashable? = nil,
        isActive: Bool = false,
        _ action: @escaping @MainActor () -> Void
    ) -> MarkdownToolbarItem {
        MarkdownToolbarItem(kind: .button(.init(
            action: action,
            customLabel: nil,
            displayText: displayText,
            id: id,
            isActive: isActive,
            systemImage: nil,
            title: title
        )))
    }

    func propagatingDisabled(_ disabled: Bool) -> MarkdownToolbarItem {
        disabled ? self.disabled(true) : self
    }
}

// MARK: - DSL constructors

/// Expands to the standard prose formatting controls, or to cell formatting and
/// formula controls while editing a table cell.
public func DefaultFormatting() -> MarkdownToolbarItem {
    MarkdownToolbarItem(kind: .defaultFormatting)
}

/// Inserts a built-in formatting or utility command.
public func Format(_ format: MarkdownToolbarFormat) -> MarkdownToolbarItem {
    MarkdownToolbarItem(kind: .format(format))
}

/// Pins child items to the trailing edge outside the horizontal scroll view.
public func Pinned(@MarkdownToolbarBuilder _ items: () -> [MarkdownToolbarItem]) -> MarkdownToolbarItem {
    MarkdownToolbarItem(kind: .pinned(items()))
}

/// Inserts a custom SF Symbol toolbar button.
public func ToolbarButton(
    _ title: String,
    id: AnyHashable? = nil,
    isActive: Bool = false,
    systemImage: String,
    _ action: @escaping @MainActor () -> Void
) -> MarkdownToolbarItem {
    MarkdownToolbarItem(kind: .button(.init(
        action: action,
        customLabel: nil,
        displayText: nil,
        id: id,
        isActive: isActive,
        systemImage: systemImage,
        title: title
    )))
}

/// Inserts a custom text-only toolbar button.
public func ToolbarButton(
    _ title: String,
    id: AnyHashable? = nil,
    isActive: Bool = false,
    _ action: @escaping @MainActor () -> Void
) -> MarkdownToolbarItem {
    MarkdownToolbarItem(kind: .button(.init(
        action: action,
        customLabel: nil,
        displayText: nil,
        id: id,
        isActive: isActive,
        systemImage: nil,
        title: title
    )))
}

/// Inserts a custom toolbar button with an arbitrary SwiftUI label view.
public func ToolbarButton<Label: View>(
    _ title: String,
    id: AnyHashable? = nil,
    isActive: Bool = false,
    _ action: @escaping @MainActor () -> Void,
    @ViewBuilder label: () -> Label
) -> MarkdownToolbarItem {
    MarkdownToolbarItem(kind: .button(.init(
        action: action,
        customLabel: AnyView(label()),
        displayText: nil,
        id: id,
        isActive: isActive,
        systemImage: nil,
        title: title
    )))
}

// MARK: - Result builder

@resultBuilder
public struct MarkdownToolbarBuilder {
    public static func buildArray(_ components: [[MarkdownToolbarItem]]) -> [MarkdownToolbarItem] {
        components.flatMap { $0 }
    }

    public static func buildBlock(_ components: [MarkdownToolbarItem]...) -> [MarkdownToolbarItem] {
        components.flatMap { $0 }
    }

    public static func buildEither(first component: [MarkdownToolbarItem]) -> [MarkdownToolbarItem] {
        component
    }

    public static func buildEither(second component: [MarkdownToolbarItem]) -> [MarkdownToolbarItem] {
        component
    }

    public static func buildExpression(_ expression: Divider) -> [MarkdownToolbarItem] {
        [MarkdownToolbarItem(kind: .divider)]
    }

    public static func buildExpression(_ expression: MarkdownToolbarItem) -> [MarkdownToolbarItem] {
        [expression]
    }

    public static func buildExpression(_ expression: MarkdownToolbarItem?) -> [MarkdownToolbarItem] {
        expression.map { [$0] } ?? []
    }

    public static func buildExpression(_ expression: Spacer) -> [MarkdownToolbarItem] {
        [MarkdownToolbarItem(kind: .spacer(minLength: expression.minLength))]
    }

    public static func buildExpression(_ expression: [MarkdownToolbarItem]) -> [MarkdownToolbarItem] {
        expression
    }

    public static func buildLimitedAvailability(_ component: [MarkdownToolbarItem]) -> [MarkdownToolbarItem] {
        component
    }

    public static func buildOptional(_ component: [MarkdownToolbarItem]?) -> [MarkdownToolbarItem] {
        component ?? []
    }
}
