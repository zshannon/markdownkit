//
//  MarkdownAnnotations.swift
//  MarkdownEngine
//
//  Declarative `@resultBuilder` annotation DSL for behind-text highlights
//  and aligned SwiftUI views anchored to ranges in the markdown source.
//

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif
import Foundation
import SwiftUI

// MARK: - Highlighter colors

public extension Color {
    /// Translucent pastel blue highlight that adapts to light and dark appearances.
    static let blueHighlighter = mdDynamicHighlighter(
        light: (0.24, 0.58, 0.98, 0.24),
        dark: (0.26, 0.60, 1.00, 0.30),
    )

    /// Translucent pastel green highlight that adapts to light and dark appearances.
    static let greenHighlighter = mdDynamicHighlighter(
        light: (0.22, 0.78, 0.42, 0.24),
        dark: (0.24, 0.80, 0.46, 0.28),
    )

    /// Translucent pastel orange highlight that adapts to light and dark appearances.
    static let orangeHighlighter = mdDynamicHighlighter(
        light: (1.00, 0.58, 0.16, 0.26),
        dark: (1.00, 0.60, 0.20, 0.30),
    )

    /// Translucent pastel pink highlight that adapts to light and dark appearances.
    static let pinkHighlighter = mdDynamicHighlighter(
        light: (0.98, 0.36, 0.60, 0.24),
        dark: (1.00, 0.40, 0.64, 0.30),
    )

    /// Translucent pastel yellow highlight that adapts to light and dark appearances.
    static let yellowHighlighter = mdDynamicHighlighter(
        light: (1.00, 0.85, 0.22, 0.36),
        dark: (0.98, 0.80, 0.20, 0.30),
    )

    private static func mdDynamicHighlighter(
        light: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat),
        dark: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat),
    ) -> Color {
        #if os(macOS)
            Color(nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let c = isDark ? dark : light
                return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
            })
        #else
            Color(uiColor: UIColor { traits in
                let c = traits.userInterfaceStyle == .dark ? dark : light
                return UIColor(red: c.r, green: c.g, blue: c.b, alpha: c.a)
            })
        #endif
    }
}

extension PlatformColor {
    /// Converts a SwiftUI `Color` without modifying its hue, saturation, or opacity,
    /// preserving dynamic light/dark providers.
    static func mdVerbatim(_ color: Color) -> PlatformColor {
        PlatformColor(color)
    }
}

// MARK: - Highlight configuration

/// Visual contour style used when painting behind-text highlights.
public enum MarkdownHighlightStyle: Equatable, Hashable, Sendable {
    case continuousBlock
    case line
}

/// Corner radius and padding applied when painting behind-text highlights.
public struct MarkdownHighlightConfig: Equatable, Sendable {
    public var cornerRadius: CGFloat
    public var padding: CGFloat

    public init(
        cornerRadius: CGFloat = 0,
        padding: CGFloat = 0,
    ) {
        self.cornerRadius = max(0, cornerRadius)
        self.padding = max(0, padding)
    }
}

public typealias HighlightConfig = MarkdownHighlightConfig

// MARK: - Annotation model

/// A declarative highlight and optional aligned SwiftUI view attached to a
/// UTF-16 character range in the markdown source.
///
/// Attached views are measured with `sizeThatFits(in: highlightRect.size)`, so
/// unframed `Text` or `Button` views wrap or shrink to fit narrow word
/// highlights unless `.fixedSize()` or `.frame(...)` is applied.
public struct MarkdownAnnotation {
    public let alignment: Alignment
    public let highlight: Color
    public var highlightStyle: MarkdownHighlightStyle
    public let id: AnyHashable?
    public let range: Range<Int>

    let content: AnyView?

    public init(
        _ range: Range<Int>,
        id: AnyHashable? = nil,
        highlight: Color,
        highlightStyle: MarkdownHighlightStyle = .line,
        alignment: Alignment = .center,
        @ViewBuilder content: () -> some View,
    ) {
        self.range = range
        self.id = id
        self.highlight = highlight
        self.highlightStyle = highlightStyle
        self.alignment = alignment
        self.content = AnyView(content())
    }

    public init(
        _ range: ClosedRange<Int>,
        id: AnyHashable? = nil,
        highlight: Color,
        highlightStyle: MarkdownHighlightStyle = .line,
        alignment: Alignment = .center,
        @ViewBuilder content: () -> some View,
    ) {
        let upper = range.upperBound < Int.max ? range.upperBound + 1 : Int.max
        self.range = range.lowerBound ..< upper
        self.id = id
        self.highlight = highlight
        self.highlightStyle = highlightStyle
        self.alignment = alignment
        self.content = AnyView(content())
    }

    public init(
        _ range: Range<Int>,
        id: AnyHashable? = nil,
        highlight: Color,
        highlightStyle: MarkdownHighlightStyle = .line,
    ) {
        self.range = range
        self.id = id
        self.highlight = highlight
        self.highlightStyle = highlightStyle
        alignment = .center
        content = nil
    }

    public init(
        _ range: ClosedRange<Int>,
        id: AnyHashable? = nil,
        highlight: Color,
        highlightStyle: MarkdownHighlightStyle = .line,
    ) {
        let upper = range.upperBound < Int.max ? range.upperBound + 1 : Int.max
        self.range = range.lowerBound ..< upper
        self.id = id
        self.highlight = highlight
        self.highlightStyle = highlightStyle
        alignment = .center
        content = nil
    }

    /// Clamps `[lowerBound, upperBound)` to `[0, documentLength]`, returning `nil` when empty or out of bounds.
    static func clampedNSRange(lowerBound: Int, upperBound: Int, documentLength: Int) -> NSRange? {
        guard documentLength > 0, lowerBound < documentLength else { return nil }
        let start = max(0, lowerBound)
        let end = min(documentLength, upperBound)
        guard end > start else { return nil }
        return NSRange(location: start, length: end - start)
    }

    /// Clamps `range` to `[0, documentLength]`, returning `nil` when empty or out of bounds.
    func clampedNSRange(documentLength: Int) -> NSRange? {
        Self.clampedNSRange(lowerBound: range.lowerBound, upperBound: range.upperBound, documentLength: documentLength)
    }

    /// Places a view of `viewSize` inside `highlightRect` according to `alignment`,
    /// mirroring leading/trailing horizontal guides when `isRightToLeft` is true.
    static func alignedFrame(
        for viewSize: CGSize,
        in highlightRect: CGRect,
        alignment: Alignment,
        isRightToLeft: Bool = false,
    ) -> CGRect {
        let safeWidth = viewSize.width.isFinite ? max(0, viewSize.width) : 0
        let safeHeight = viewSize.height.isFinite ? max(0, viewSize.height) : 0

        let xFraction: CGFloat = switch alignment.horizontal {
        case .leading, .listRowSeparatorLeading:
            isRightToLeft ? 1 : 0
        case .trailing, .listRowSeparatorTrailing:
            isRightToLeft ? 0 : 1
        default:
            0.5
        }

        let yFraction: CGFloat = switch alignment.vertical {
        case .top, .firstTextBaseline:
            0
        case .bottom, .lastTextBaseline:
            1
        default:
            0.5
        }

        let x = highlightRect.minX + (highlightRect.width - safeWidth) * xFraction
        let y = highlightRect.minY + (highlightRect.height - safeHeight) * yFraction
        return CGRect(x: x, y: y, width: safeWidth, height: safeHeight)
    }
}

public typealias Annotation = MarkdownAnnotation

// MARK: - Result builder

@resultBuilder
public struct MarkdownAnnotationsBuilder {
    public static func buildArray(_ components: [[MarkdownAnnotation]]) -> [MarkdownAnnotation] {
        components.flatMap(\.self)
    }

    public static func buildBlock(_ components: [MarkdownAnnotation]...) -> [MarkdownAnnotation] {
        components.flatMap(\.self)
    }

    public static func buildEither(first component: [MarkdownAnnotation]) -> [MarkdownAnnotation] {
        component
    }

    public static func buildEither(second component: [MarkdownAnnotation]) -> [MarkdownAnnotation] {
        component
    }

    public static func buildExpression(_ expression: MarkdownAnnotation) -> [MarkdownAnnotation] {
        [expression]
    }

    public static func buildExpression(_ expression: MarkdownAnnotation?) -> [MarkdownAnnotation] {
        expression.map { [$0] } ?? []
    }

    public static func buildExpression(_ expression: [MarkdownAnnotation]) -> [MarkdownAnnotation] {
        expression
    }

    public static func buildLimitedAvailability(_ component: [MarkdownAnnotation]) -> [MarkdownAnnotation] {
        component
    }

    public static func buildOptional(_ component: [MarkdownAnnotation]?) -> [MarkdownAnnotation] {
        component ?? []
    }
}
