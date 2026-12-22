//
//  HeadingHelpers.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 18.02.26.
//

// Small helper values for heading size/spacing, plus shared text measurements.
#if os(macOS)
    import AppKit
#else
    import UIKit
#endif
import Synchronization

enum HeadingHelpers {
    /// Use heading context to scale LaTeX font size consistently with surrounding text.
    static func latexFontSize(
        for token: MarkdownToken,
        tokens: [MarkdownToken],
        baseFont: PlatformFont,
        configuration: HeadingStyle = .default,
    ) -> CGFloat {
        if let headingToken = tokens.first(where: { $0.kind == .heading && NSLocationInRange(
            token.contentRange.location,
            $0.contentRange,
        ) }) {
            let level = headingToken.markerRanges.first?.length ?? 1
            return baseFont.pointSize * configuration.fontMultiplier(for: level)
        }
        return baseFont.pointSize
    }

    /// Memoized string-width measurement. `size(withAttributes:)` is a full CoreText
    /// measure (~31µs); the styler calls this thousands of times per open on a small set
    /// of repeated strings — list markers (`- `, `1. `), the `$`/`$$` latex markers, per
    /// formula/char slices. Only 2 distinct inline formulas × 4 calls each, 372 list
    /// items with ~5 distinct markers, etc. Same (text, font) → same width, so the cache
    /// is byte-identical to the direct call. `NSCache` bounds memory.
    private static let widthCache = Mutex<NSCache<NSString, NSNumber>>({
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 4096
        return cache
    }())

    static func textWidth(_ text: String, font: PlatformFont) -> CGFloat {
        let key = "\(font.fontName)|\(font.pointSize)|\(text)"
        if let cached = widthCache.withLock({ $0.object(forKey: key as NSString)?.doubleValue }) {
            return CGFloat(cached)
        }
        let width = (text as NSString).size(withAttributes: [.font: font]).width
        widthCache.withLock { $0.setObject(NSNumber(value: Double(width)), forKey: key as NSString) }
        return width
    }

    static func checkboxExtraSpacing(
        font: PlatformFont,
        configuration: CheckboxStyle = .default,
    ) -> CGFloat {
        max(
            configuration.minimumExtraSpacing,
            ceil(font.pointSize * configuration.extraSpacingPerFontPointFraction),
        )
    }
}
