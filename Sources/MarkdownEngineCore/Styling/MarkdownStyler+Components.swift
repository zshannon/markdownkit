//
//  MarkdownStyler+Components.swift
//  MarkdownEngine
//
//  Directives the editor has a component for. The source collapses and leaves
//  the measured size of the component's view free, which
//  `ComponentOverlayController` then puts there. Nothing here depends on
//  SwiftUI, and a directive without a component never gets here.
//

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif
import Foundation

extension NSAttributedString.Key {
    /// NSValue(mdRect:) on the one character that holds a component's space. A component inside
    /// a line starts at the rect's `minY` below the baseline.
    static let componentAnchor = NSAttributedString.Key("ComponentAnchor")
    /// String, behind whose character the fragment paints why a directive isn't shown as its component.
    static let componentError = NSAttributedString.Key("ComponentError")
    /// Int over a directive's whole source. It moves with the text, and leads from there to
    /// the live view and back.
    static let componentID = NSAttributedString.Key("ComponentID")
}

/// How to style a directive the editor has a component for.
struct StyledComponent: Equatable {
    enum Presentation: Equatable {
        /// The attributes don't fit the props. The message names the one at fault.
        case invalid(message: String)
        case rendered(CGSize)
        case source
    }

    /// Nil as long as there was no view to show.
    let id: Int?
    let presentation: Presentation
}

extension MarkdownToken {
    /// The character that holds a component's space. A container takes its last line, so that
    /// the caret behind it is as high as the component.
    var componentAnchor: Int {
        kind == .containerDirective ? markerRanges[1].location : range.location
    }
}

extension MarkdownStyler {
    nonisolated static let componentErrorColor = PlatformColor.systemRed.withAlphaComponent(0.85)
    /// Between a directive and the message about it, and between the message and the text behind.
    nonisolated static let componentErrorGap: CGFloat = 8

    nonisolated static func componentErrorFont(_ font: PlatformFont) -> PlatformFont {
        font.withSize((font.pointSize * 0.8).rounded())
    }

    /// `styled` is what the passes before this one want for the text around the directives.
    static func styleComponents(_ ctx: StylingContext, over styled: [StyledRange]) -> [StyledRange] {
        var attrs: [StyledRange] = []
        for (index, component) in ctx.components.sorted(by: { $0.key < $1.key }) {
            let token = ctx.tokens[index]
            switch component.presentation {
            case let .invalid(message):
                appendComponentError(message, attrs: &attrs, ctx: ctx, for: token)
            case let .rendered(size) where token.kind == .textDirective:
                appendInlineComponent(size, attrs: &attrs, ctx: ctx, for: token, over: styled)
            case let .rendered(size):
                appendComponentBlock(size, attrs: &attrs, ctx: ctx, for: token)
            case .source:
                break
            }
            if let id = component.id { attrs.append((token.range, [.componentID: id])) }
        }
        return attrs
    }

    private static func appendComponentBlock(
        _ size: CGSize, attrs: inout [StyledRange], ctx: StylingContext, for token: MarkdownToken,
    ) {
        let para = NSMutableParagraphStyle()
        para.paragraphSpacingBefore = ctx.configuration.images.paragraphSpacing
        appendCollapsedParagraphs(
            anchorLocation: token.componentAnchor,
            attrs: &attrs,
            ctx: ctx,
            lineHeight: size.height,
            para: para,
            paragraphSpacing: ctx.configuration.images.paragraphSpacing,
            paraRange: ctx.nsText.paragraphRange(for: token.range),
        )
        attrs.append(collapsedSource(ctx: ctx, token: token))
        attrs.append(collapsedAnchor(
            advanceWidth: size.width,
            at: token.componentAnchor,
            attributes: [.componentAnchor: NSValue(mdRect: CGRect(origin: .zero, size: size))],
            ctx: ctx,
        ))
    }

    private static func appendComponentError(
        _ message: String, attrs: inout [StyledRange], ctx: StylingContext, for token: MarkdownToken,
    ) {
        let colons = MarkdownDirective.colonCount(at: token.range.location, in: ctx.nsText)
        guard let head = MarkdownDirective.Head(at: token.range.location + colons, in: ctx.nsText) else { return }
        let last = head.end - 1
        attrs.append((NSRange(location: token.range.location, length: last - token.range.location), [
            .spellingState: 0,
            .underlineColor: componentErrorColor,
            .underlineStyle: NSUnderlineStyle.single.union(.patternDot).rawValue,
        ]))
        // An underline would run on below the message.
        attrs.append((NSRange(location: last, length: 1), [
            .componentError: message,
            .kern: HeadingHelpers.textWidth(message, font: componentErrorFont(ctx.baseFont)) + 2 * componentErrorGap,
        ]))
    }

    /// The first character gets a font as tall as the view, so only its own line grows. The rest collapses.
    private static func appendInlineComponent(
        _ size: CGSize,
        attrs: inout [StyledRange],
        ctx: StylingContext,
        for token: MarkdownToken,
        over styled: [StyledRange],
    ) {
        func surrounding<Value>(_ key: NSAttributedString.Key) -> Value? {
            styled.last { $0.attributes[key] is Value && NSLocationInRange(token.range.location, $0.range) }?
                .attributes[key] as? Value
        }
        let font = surrounding(.font) ?? ctx.baseFont
        // Centered on the capitals of the text around it.
        let ascent = ((size.height + font.capHeight) / 2).rounded(.up)
        var anchorFont = ctx.latexMarkerFont
        var attributes: [NSAttributedString.Key: Any] = [
            .componentAnchor: NSValue(mdRect: CGRect(origin: CGPoint(x: 0, y: -ascent), size: size)),
        ]
        let descent = size.height - ascent
        if ascent > font.ascender || descent > -font.descender {
            anchorFont = font.withSize(font.pointSize * max(1, ascent / font.ascender))
            // Lowering a character adds to the line below the baseline, and takes nothing away above it.
            attributes[.baselineOffset] = min(0, -anchorFont.descender - descent)
            if let para: NSParagraphStyle = surrounding(.paragraphStyle), para.maximumLineHeight > 0,
               let uncapped = para.mutableCopy() as? NSMutableParagraphStyle
            {
                uncapped.maximumLineHeight = 0
                attrs.append((ctx.nsText.paragraphRange(for: token.range), [.paragraphStyle: uncapped]))
            }
        }
        attrs.append(collapsedSource(ctx: ctx, token: token))
        attrs.append(collapsedAnchor(
            advanceWidth: size.width, at: token.componentAnchor, attributes: attributes, ctx: ctx, font: anchorFont,
        ))
    }

    /// The source of a component, invisible and without a width of its own, so that nothing but the space at
    /// its anchor counts.
    private static func collapsedSource(ctx: StylingContext, token: MarkdownToken) -> StyledRange {
        let width = HeadingHelpers.textWidth(ctx.nsText.substring(with: token.range), font: ctx.latexMarkerFont)
        return (token.range, [
            .font: ctx.latexMarkerFont,
            .foregroundColor: PlatformColor.clear,
            .kern: -width / CGFloat(token.range.length),
            .spellingState: 0,
        ])
    }
}
