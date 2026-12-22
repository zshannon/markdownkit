//
//  MarkdownStyler.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 18.02.26.
//

// Applies the Markdown look (bold, links, code, headings, etc.). Most styling
// is now produced by the AST-native styler (`MarkdownASTStyler`); this type
// builds the `StylingContext` and runs the PlatformImage rendering passes that still
// consume tokens:
//   - MarkdownStyler+Latex.swift   (block + inline LaTeX rendering)
//   - MarkdownStyler+Images.swift  (image links)
//   - MarkdownStyler+Tables.swift  (rendered tables)
// Components (MarkdownStyler+Components.swift) collapse the same way, and leave the
// space to a live view instead of an image.
#if os(macOS)
    import AppKit
#else
    import UIKit
#endif
import Foundation

// MARK: - Styling Context

extension MarkdownStyler {
    struct StylingContext {
        let nsText: NSString
        let tokens: [MarkdownToken]
        let codeTokens: [MarkdownToken]
        let activeTokenIndices: Set<Int>
        let baseFont: PlatformFont
        let layoutBridge: LayoutBridge?
        let baseDefaultLineHeight: CGFloat
        let codeBackgroundColor: PlatformColor
        let latexMarkerFont: PlatformFont
        /// The directives in reach that the editor has a component for, by token index.
        var components: [Int: StyledComponent] = [:]
        let configuration: MarkdownEditorConfiguration
        /// Bounding range of the restyle's scoped paragraphs; nil = whole document.
        var scopeBounds: NSRange?

        var services: MarkdownEditorServices { configuration.services }

        /// Whether a token can reach the restyle scope. The apply loop clips every
        /// styled range to the scoped paragraphs (which are whole paragraphs), so a
        /// token outside their bounding range emits nothing that survives — and its
        /// rendering work (LaTeX, tables, previews, chips) is pure waste on every
        /// keystroke. (Ported from swift-markdown-engine #96.)
        func inScope(_ range: NSRange) -> Bool {
            guard let scopeBounds else { return true }
            return range.location < NSMaxRange(scopeBounds) && NSMaxRange(range) > scopeBounds.location
        }
    }
}

typealias StyledRange = (range: NSRange, attributes: [NSAttributedString.Key: Any])

// MARK: - Public API

@MainActor
enum MarkdownStyler {
    /// Collapses styler output into non-overlapping runs, ascending, so a caller can
    /// write each character range to the text storage exactly once.
    ///
    /// The styler emits ranges pass by pass, so they arrive unordered and heavily
    /// overlapping. Applying them with one `addAttribute` per key per range mutates
    /// the storage once per pair — 89,916 times on a 346k-char note — and every
    /// mutation re-splits the attribute-run array, so the cost of a single call grows
    /// with the runs already present: measured 0.54µs/call on a 437-char note against
    /// 213µs/call on the big one. That quadratic was 19.1s of a 21s open. Writing
    /// left to right instead only ever splits the trailing run.
    ///
    /// Semantics are identical to the loop it replaces: later ranges win per key, and
    /// `base` fills what no range covers (the caller applies it to the whole document
    /// first, so each returned run must carry it too — `setAttributes` replaces).
    nonisolated static func flattenedRuns(
        _ ranges: [StyledRange],
        base: [NSAttributedString.Key: Any],
        documentLength: Int,
    ) -> [StyledRange] {
        // (position, isStart, emission index). Ends sort before starts at the same
        // position so a range ending where the next begins doesn't briefly overlap it.
        var events: [(pos: Int, isStart: Bool, idx: Int)] = []
        events.reserveCapacity(ranges.count * 2)
        for (i, styled) in ranges.enumerated() {
            let r = styled.range
            guard r.location != NSNotFound, r.location >= 0, r.length > 0,
                  NSMaxRange(r) <= documentLength else { continue }
            events.append((r.location, true, i))
            events.append((NSMaxRange(r), false, i))
        }
        guard !events.isEmpty else { return [] }
        events.sort { a, b in
            if a.pos != b.pos { return a.pos < b.pos }
            if a.isStart != b.isStart { return !a.isStart }
            return a.idx < b.idx
        }

        var runs: [StyledRange] = []
        runs.reserveCapacity(min(events.count, 4096))
        // Emission indices of the ranges covering the current position, kept ascending
        // so merging them in order reproduces "later range wins".
        var active: [Int] = []
        var cursor = events[0].pos
        var i = 0
        while i < events.count {
            let pos = events[i].pos
            if pos > cursor, !active.isEmpty {
                var attrs = base
                for idx in active {
                    attrs.merge(ranges[idx].attributes) { _, newer in newer }
                }
                let run = NSRange(location: cursor, length: pos - cursor)
                // Adjacent runs frequently carry identical attributes — one styling
                // pass emits a separate range per character — so coalesce before the
                // write instead of paying a storage mutation per character.
                if let last = runs.last, NSMaxRange(last.range) == run.location,
                   (last.attributes as NSDictionary).isEqual(to: attrs)
                {
                    runs[runs.count - 1].range.length += run.length
                } else {
                    runs.append((run, attrs))
                }
            }
            while i < events.count, events[i].pos == pos {
                let event = events[i]
                if event.isStart {
                    let slot = active.firstIndex { $0 > event.idx } ?? active.count
                    active.insert(event.idx, at: slot)
                } else if let slot = active.firstIndex(of: event.idx) {
                    active.remove(at: slot)
                }
                i += 1
            }
            cursor = pos
        }
        return runs
    }

    static func styleAttributes(
        text: String,
        fontName: String,
        fontSize: CGFloat,
        layoutBridge: LayoutBridge? = nil,
        caretLocation: Int,
        activeTokenIndices: Set<Int>,
        precomputedTokens: [MarkdownToken]? = nil,
        scopedRanges: [NSRange]? = nil,
        components: [Int: StyledComponent] = [:],
        configuration: MarkdownEditorConfiguration = .default,
    ) -> [StyledRange] {
        let tokens = precomputedTokens ?? MarkdownTokenizer.parseTokensViaAST(in: text)
        if configuration.renderingMode == .source {
            return MarkdownSourceStyler.styleAttributes(
                text: text, fontSize: fontSize, tokens: tokens,
                scopedRanges: scopedRanges, configuration: configuration,
            )
        }
        let nsText = text as NSString
        let codeTokens = tokens.filter { $0.kind == .codeBlock || $0.kind == .inlineCode }
        let baseFont = PlatformFont.md(named: fontName, size: fontSize)
        let baseDefaultLineHeight = ceil(
            layoutBridge?.defaultLineHeight(for: baseFont)
                ?? (baseFont.ascender - baseFont.descender + baseFont.leading),
        )
        let codeBackgroundColor = configuration.services.syntaxHighlighter.backgroundColor()
        let hiddenMarkerSize = configuration.markers.hiddenMarkerFontSize
        let ctx = StylingContext(
            nsText: nsText,
            tokens: tokens,
            codeTokens: codeTokens,
            activeTokenIndices: activeTokenIndices,
            baseFont: baseFont,
            layoutBridge: layoutBridge,
            baseDefaultLineHeight: baseDefaultLineHeight,
            codeBackgroundColor: codeBackgroundColor,
            latexMarkerFont: PlatformFont.md(named: fontName, size: hiddenMarkerSize),
            components: components,
            configuration: configuration,
            scopeBounds: scopeBounds(of: scopedRanges, documentLength: nsText.length),
        )

        var result: [StyledRange] = []
        // AST-native styler handles everything but PlatformImage rendering (incl. the composition fixes).
        result += MarkdownASTStyler.styleAttributes(
            text: text, fontName: fontName, fontSize: fontSize,
            caretLocation: caretLocation,
            scopedRanges: scopedRanges, configuration: configuration,
        )
        // PlatformImage rendering reuses the existing, proven machinery.
        result += styleBlockLatex(ctx)
        result += styleInlineLatex(ctx)
        result += styleImageLinks(ctx)
        result += styleLinkPreviews(ctx)
        result += styleTables(ctx)
        result += styleDiagrams(ctx)
        result += styleFrontmatter(ctx)
        result += styleComponents(ctx, over: result)
        return result
    }
}

// MARK: - Shared helpers used by multiple styling extensions

extension MarkdownStyler {
    /// Bounding range of the valid scoped ranges; nil (= no culling) when the
    /// restyle is unscoped or no scope survives validation.
    static func scopeBounds(of scopedRanges: [NSRange]?, documentLength: Int) -> NSRange? {
        guard let scopedRanges else { return nil }
        var lo = Int.max
        var hi = Int.min
        for range in scopedRanges where range.location != NSNotFound && range.location >= 0 && range.length > 0 {
            lo = min(lo, range.location)
            hi = max(hi, min(documentLength, range.location + range.length))
        }
        guard lo < hi else { return nil }
        return NSRange(location: lo, length: hi - lo)
    }

    static func appendSecondaryMarkers(
        for token: MarkdownToken,
        to attrs: inout [StyledRange],
        theme: MarkdownEditorTheme,
    ) {
        for markerRange in token.markerRanges {
            attrs.append((markerRange, [.foregroundColor: theme.mutedText]))
        }
    }

    enum RenderedStandaloneBlockMode {
        case collapsedSource(markerTexts: [String])
        case visibleSource(imageGap: CGFloat)
        /// Overlay mode (table grid / wide tables): anchor reserves container width, tagged by sourceID; wide tables
        /// also reserve a scroller strip.
        case collapsedSourceScrollable(
            markerTexts: [String],
            displayWidth: CGFloat,
            sourceID: Int,
            reservesScroller: Bool,
        )
    }

    static func appendRenderedStandaloneBlock(
        for token: MarkdownToken,
        rawContent: String,
        image: PlatformImage,
        imageBounds: CGRect,
        paragraphSpacingBefore: CGFloat,
        paragraphSpacing: CGFloat,
        alignment: NSTextAlignment,
        leadingIndent: CGFloat = 0,
        mode: RenderedStandaloneBlockMode,
        ctx: StylingContext,
        attrs: inout [StyledRange],
    ) -> Bool {
        guard let paraRange = token.standaloneParagraphRange(in: ctx.nsText) else { return false }

        let para = NSMutableParagraphStyle()
        let baseLineHeight = layoutBridgeDefaultLineHeight(for: ctx.baseFont, using: ctx.layoutBridge)
        para.paragraphSpacingBefore = max(para.paragraphSpacingBefore, paragraphSpacingBefore)
        para.alignment = alignment
        // Offsets the anchor glyph (and so the image). Paragraph alignment
        // can't place a collapsed block: the hidden source has no width.
        para.firstLineHeadIndent = leadingIndent
        para.headIndent = leadingIndent

        switch mode {
        case let .collapsedSource(markerTexts):
            emitCollapsedAttrs(
                token: token,
                rawContent: rawContent,
                image: image,
                imageBounds: imageBounds,
                paragraphSpacing: paragraphSpacing,
                para: para,
                paraRange: paraRange,
                advanceWidth: imageBounds.width,
                neededLineHeight: imageBounds.height,
                extraAnchorAttrs: [:],
                markerTexts: markerTexts,
                ctx: ctx,
                attrs: &attrs,
            )

        case let .collapsedSourceScrollable(markerTexts, displayWidth, sourceID, reservesScroller):
            let scrollerStrip = reservesScroller ? MarkdownTextLayoutFragment.scrollableBlockScrollerStrip : 0
            let totalHeight = imageBounds.height + scrollerStrip
            emitCollapsedAttrs(
                token: token,
                rawContent: rawContent,
                image: image,
                imageBounds: imageBounds,
                paragraphSpacing: paragraphSpacing,
                para: para,
                paraRange: paraRange,
                advanceWidth: displayWidth,
                neededLineHeight: totalHeight,
                extraAnchorAttrs: [
                    .scrollableBlockNaturalWidth: imageBounds.width,
                    .scrollableBlockSourceID: sourceID,
                    .scrollableBlockTotalHeight: totalHeight,
                    .scrollableBlockFullRange: NSValue(range: paraRange),
                ],
                markerTexts: markerTexts,
                ctx: ctx,
                attrs: &attrs,
            )

        case let .visibleSource(imageGap):
            para.minimumLineHeight = max(para.minimumLineHeight, baseLineHeight)
            para.maximumLineHeight = max(para.maximumLineHeight, baseLineHeight)
            para.paragraphSpacing = max(para.paragraphSpacing, imageBounds.height + imageGap + paragraphSpacing)

            attrs.append((paraRange, [.paragraphStyle: para]))
            attrs.append((token.range, [
                .latexImage: image,
                .latexBounds: NSValue(mdRect: imageBounds),
                .latexIsBlock: true,
                .latexBlockOffsetY: baseLineHeight + imageGap,
            ]))
            appendSecondaryMarkers(for: token, to: &attrs, theme: ctx.configuration.theme)
        }

        return true
    }

    /// Makes the anchor's line `lineHeight` tall and every other line of a collapsed block next to nothing.
    static func appendCollapsedParagraphs(
        anchorLocation: Int,
        attrs: inout [StyledRange],
        ctx: StylingContext,
        lineHeight: CGFloat,
        para: NSMutableParagraphStyle,
        paragraphSpacing: CGFloat,
        paraRange: NSRange,
    ) {
        para.minimumLineHeight = max(para.minimumLineHeight, lineHeight)
        para.maximumLineHeight = max(para.maximumLineHeight, para.minimumLineHeight)
        para.paragraphSpacing = max(para.paragraphSpacing, paragraphSpacing)
        para.lineBreakMode = .byClipping

        let collapsedPara = NSMutableParagraphStyle()
        collapsedPara.maximumLineHeight = 1
        collapsedPara.paragraphSpacing = 0
        collapsedPara.paragraphSpacingBefore = 0

        var paragraphAttributes: [StyledRange] = []
        ctx.nsText.enumerateSubstrings(in: paraRange, options: .byParagraphs) { _, _, enclosingRange, _ in
            let isAnchor = NSLocationInRange(anchorLocation, enclosingRange)
            paragraphAttributes.append((enclosingRange, [.paragraphStyle: isAnchor ? para : collapsedPara]))
        }
        attrs.append(contentsOf: paragraphAttributes)
    }

    /// The invisible character that keeps `advanceWidth` free for what stands in for the source.
    static func collapsedAnchor(
        advanceWidth: CGFloat,
        at location: Int,
        attributes: [NSAttributedString.Key: Any],
        ctx: StylingContext,
        font: PlatformFont? = nil,
    ) -> StyledRange {
        let range = NSRange(location: location, length: 1)
        let font = font ?? ctx.latexMarkerFont
        let width = HeadingHelpers.textWidth(ctx.nsText.substring(with: range), font: font)
        let base: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: PlatformColor.clear, .kern: advanceWidth - width,
        ]
        return (range, base.merging(attributes) { $1 })
    }

    /// Shared body for collapsed-source modes; hides raw source, plants image on anchor.
    private static func emitCollapsedAttrs(
        token: MarkdownToken,
        rawContent: String,
        image: PlatformImage,
        imageBounds: CGRect,
        paragraphSpacing: CGFloat,
        para: NSMutableParagraphStyle,
        paraRange: NSRange,
        advanceWidth: CGFloat,
        neededLineHeight: CGFloat,
        extraAnchorAttrs: [NSAttributedString.Key: Any],
        markerTexts: [String],
        ctx: StylingContext,
        attrs: inout [StyledRange],
    ) {
        let leadingWhitespaceUnits = rawContent.utf16.prefix { codeUnit in
            guard let scalar = UnicodeScalar(UInt32(codeUnit)) else { return false }
            return CharacterSet.whitespacesAndNewlines.contains(scalar)
        }.count
        let contentEnd = NSMaxRange(token.contentRange)
        let anchorLocation = min(token.contentRange.location + leadingWhitespaceUnits, contentEnd - 1)

        let baseLineHeight = layoutBridgeDefaultLineHeight(for: ctx.baseFont, using: ctx.layoutBridge)
        appendCollapsedParagraphs(
            anchorLocation: anchorLocation,
            attrs: &attrs,
            ctx: ctx,
            lineHeight: max(neededLineHeight, baseLineHeight),
            para: para,
            paragraphSpacing: paragraphSpacing,
            paraRange: paraRange,
        )

        if leadingWhitespaceUnits > 0 {
            let leadingRange = NSRange(location: token.contentRange.location, length: leadingWhitespaceUnits)
            let leadingText = ctx.nsText.substring(with: leadingRange)
            attrs.append((leadingRange, [
                .foregroundColor: PlatformColor.clear,
                .font: ctx.latexMarkerFont,
                .kern: -HeadingHelpers.textWidth(leadingText, font: ctx.latexMarkerFont),
            ]))
        }

        let imageAttrs: [NSAttributedString.Key: Any] = [
            .latexImage: image,
            .latexBounds: NSValue(mdRect: imageBounds),
            .latexIsBlock: true,
        ]
        attrs.append(collapsedAnchor(
            advanceWidth: advanceWidth,
            at: anchorLocation,
            attributes: imageAttrs.merging(extraAnchorAttrs) { $1 },
            ctx: ctx,
        ))

        let trailingStart = anchorLocation + 1
        let trailingLength = contentEnd - trailingStart
        if trailingLength > 0 {
            let trailingRange = NSRange(location: trailingStart, length: trailingLength)
            let trailingText = ctx.nsText.substring(with: trailingRange)
            attrs.append((trailingRange, [
                .foregroundColor: PlatformColor.clear,
                .font: ctx.latexMarkerFont,
                .kern: -HeadingHelpers.textWidth(trailingText, font: ctx.latexMarkerFont),
            ]))
        }

        for (index, markerRange) in token.markerRanges.enumerated() {
            let markerText = markerTexts.indices.contains(index)
                ? markerTexts[index]
                : ctx.nsText.substring(with: markerRange)
            attrs.append((markerRange, [
                .foregroundColor: PlatformColor.clear,
                .font: ctx.latexMarkerFont,
                .kern: -HeadingHelpers.textWidth(markerText, font: ctx.latexMarkerFont),
            ]))
        }

        let preTokenLength = token.range.location - paraRange.location
        if preTokenLength > 0 {
            let preTokenRange = NSRange(location: paraRange.location, length: preTokenLength)
            let preTokenText = ctx.nsText.substring(with: preTokenRange)
            attrs.append((preTokenRange, [
                .foregroundColor: PlatformColor.clear,
                .font: ctx.latexMarkerFont,
                .kern: -HeadingHelpers.textWidth(preTokenText, font: ctx.latexMarkerFont),
            ]))
        }
    }
}

// MARK: - Whole-document & inline-only styling kept inline (small helpers)

extension MarkdownStyler {
    /// Line range if `location` is on a thematic-break line (3+ `-`/`*`/`_`), else nil; drives HR restyle.
    nonisolated static func hrLineRange(at location: Int, in text: String) -> NSRange? {
        let nsText = text as NSString
        let safeLoc = max(0, min(location, nsText.length))
        let lineRange = nsText.lineRange(for: NSRange(location: safeLoc, length: 0))
        let line = nsText.substring(with: lineRange)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.range(
            of: #"^[ \t]*(-{3,}|\*{3,}|_{3,})[ \t]*$"#,
            options: .regularExpression,
        ) != nil else {
            return nil
        }
        return lineRange
    }
}
