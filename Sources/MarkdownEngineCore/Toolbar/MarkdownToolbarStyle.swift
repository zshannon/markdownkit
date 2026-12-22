//
//  MarkdownToolbarStyle.swift
//  MarkdownEngine
//
//  Styling protocol and default material capsule style for declarative
//  markdown toolbars.
//

import SwiftUI

/// Customizes the container chrome, divider, and individual item appearance of
/// a markdown toolbar without replacing layout, scrolling, button behavior, or
/// keyboard hosting.
@MainActor
public protocol MarkdownToolbarStyle {
    associatedtype BarBody: View
    associatedtype DividerBody: View
    associatedtype ItemBody: View

    @ViewBuilder
    func makeBar(content: MarkdownToolbarBarContent) -> BarBody

    @ViewBuilder
    func makeDivider() -> DividerBody

    @ViewBuilder
    func makeItem(configuration: MarkdownToolbarItemConfiguration) -> ItemBody
}

public extension MarkdownToolbarStyle {
    func makeDivider() -> some View {
        DefaultMarkdownToolbarDivider()
    }
}

/// Type-erased bar strip passed to ``MarkdownToolbarStyle/makeBar(content:)``.
public struct MarkdownToolbarBarContent: View {
    public let body: AnyView

    init(_ content: some View) {
        body = AnyView(content)
    }
}

/// Type-erased label passed inside ``MarkdownToolbarItemConfiguration``.
public struct MarkdownToolbarItemLabel: View {
    public let body: AnyView

    init(_ content: some View) {
        body = AnyView(content)
    }
}

/// Properties describing one interactive toolbar item to a style.
public struct MarkdownToolbarItemConfiguration {
    public let isActive: Bool
    public let isDisabled: Bool
    public let isTextOnly: Bool
    public let label: MarkdownToolbarItemLabel
    public let title: String

    public init(
        isActive: Bool,
        isDisabled: Bool,
        isTextOnly: Bool,
        label: MarkdownToolbarItemLabel,
        title: String,
    ) {
        self.isActive = isActive
        self.isDisabled = isDisabled
        self.isTextOnly = isTextOnly
        self.label = label
        self.title = title
    }
}

/// Standard material capsule style matching `MarkerBarView` sizing across
/// touch (iOS/visionOS) and pointer (macOS) platforms.
public struct DefaultMarkdownToolbarStyle: MarkdownToolbarStyle {
    #if os(iOS) || os(visionOS)
        private static let barPadding: CGFloat = 4
        private static let controlSize: CGFloat = 40
        private static let horizontalTextPadding: CGFloat = 10
        private static let symbolSize: CGFloat = 16
        private static let textFont: Font = .subheadline.weight(.semibold)
    #else
        private static let barPadding: CGFloat = 3
        private static let controlSize: CGFloat = 24
        private static let horizontalTextPadding: CGFloat = 8
        private static let symbolSize: CGFloat = 12
        private static let textFont: Font = .caption.weight(.semibold)
    #endif

    public init() {}

    public func makeBar(content: MarkdownToolbarBarContent) -> some View {
        content
            .padding(Self.barPadding)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.14), radius: 4, y: 1)
            .foregroundStyle(.primary)
    }

    public func makeItem(configuration: MarkdownToolbarItemConfiguration) -> some View {
        configuration.label
            .font(configuration.isTextOnly ? Self.textFont : .system(size: Self.symbolSize, weight: .semibold))
            .padding(.horizontal, configuration.isTextOnly ? Self.horizontalTextPadding : 0)
            .frame(minWidth: Self.controlSize, minHeight: Self.controlSize)
            .background(configuration.isActive ? Color.accentColor.opacity(0.18) : .clear, in: Capsule())
            .foregroundStyle(configuration.isActive ? Color.accentColor : Color.primary)
            .opacity(configuration.isDisabled ? 0.4 : 1)
            .contentShape(Capsule())
    }
}

private struct DefaultMarkdownToolbarDivider: View {
    #if os(iOS) || os(visionOS)
        private static let dividerHeight: CGFloat = 24
    #else
        private static let dividerHeight: CGFloat = 16
    #endif

    var body: some View {
        Divider()
            .frame(height: Self.dividerHeight)
            .padding(.horizontal, 2)
    }
}

// MARK: - Internal configuration

struct MarkdownToolbarConfiguration {
    let items: @MainActor (MarkdownToolbarContext) -> [MarkdownToolbarItem]
    let style: any MarkdownToolbarStyle?
}
