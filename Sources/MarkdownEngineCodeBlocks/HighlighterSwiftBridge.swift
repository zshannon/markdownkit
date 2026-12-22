//
//  HighlighterSwiftBridge.swift
//  MarkdownEngineCodeBlocks
//
//  Ready-made SyntaxHighlighter conformance backed by HighlighterSwift.
//

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif
import Foundation
import Highlighter
import MarkdownEngineCore

public extension Notification.Name {
    /// Posted by ``HighlighterSwiftBridge`` after the macOS appearance flips and themes are re-applied; the engine
    /// subscribes via ``SyntaxHighlighter/appearanceDidChangeNotification`` to invalidate cached attributes.
    static let markdownEngineHighlighterDidChangeAppearance =
        Notification.Name("MarkdownEngineHighlighterDidChangeAppearance")
}

/// Drop-in ``SyntaxHighlighter`` backed by HighlighterSwift.
///
/// Defaults match the Nodes app's look: opaque light/dark code-block
/// backgrounds and an `SF Mono → Menlo → system monospace` font chain.
/// Override the init params if you'd rather adopt HighlighterSwift's
/// CSS-theme-driven background/font directly.
///
/// When `autoSwitchAppearance` is `true`, the bridge observes
/// `AppleInterfaceThemeChangedNotification` and swaps `lightTheme` /
/// `darkTheme` accordingly, posting
/// ``Notification/Name/markdownEngineHighlighterDidChangeAppearance`` so
/// the engine can re-render code blocks.
@MainActor
public final class HighlighterSwiftBridge: SyntaxHighlighter {
    private let highlighter: Highlighter?
    private let lightTheme: String
    private let darkTheme: String
    private let autoSwitchAppearance: Bool
    private let lightBackground: PlatformColor
    private let darkBackground: PlatformColor
    private let preferredFontNames: [String]
    private var currentTheme: String = ""

    // HighlighterSwift's JavaScriptCore bridge is expensive — cache by (theme, language, code).
    private let highlightCache = NSCache<NSString, NSAttributedString>()
    private let failedCache = NSCache<NSString, NSNumber>()
    private var unsupportedLanguages: Set<String> = []

    /// - Parameters:
    ///   - lightTheme: HighlighterSwift theme name applied in light mode.
    ///   - darkTheme: HighlighterSwift theme name applied in dark mode.
    ///   - autoSwitchAppearance: When `true`, observes the system appearance
    ///     and swaps themes automatically. Set to `false` to pin to `lightTheme`.
    ///   - lightBackground: Code-block background in light mode. Pass `nil`
    ///     to use HighlighterSwift's CSS-theme background instead.
    ///   - darkBackground: Code-block background in dark mode. Pass `nil`
    ///     to use HighlighterSwift's CSS-theme background instead.
    ///   - preferredFontNames: PostScript font names tried in order before
    ///     falling back to the system monospace font.
    public init(
        lightTheme: String = "atom-one-light",
        darkTheme: String = "atom-one-dark",
        autoSwitchAppearance: Bool = true,
        lightBackground: PlatformColor? = PlatformColor(white: 0.95, alpha: 1.0),
        darkBackground: PlatformColor? = PlatformColor(white: 0.13, alpha: 1.0),
        preferredFontNames: [String] = ["SF Mono", "Menlo"],
    ) {
        highlighter = Highlighter()
        self.lightTheme = lightTheme
        self.darkTheme = darkTheme
        self.autoSwitchAppearance = autoSwitchAppearance
        self.lightBackground = lightBackground ?? .clear
        self.darkBackground = darkBackground ?? .clear
        self.preferredFontNames = preferredFontNames
        highlightCache.countLimit = 256
        highlightCache.totalCostLimit = 2_000_000
        failedCache.countLimit = 256
        failedCache.totalCostLimit = 2_000_000
        applyAppearanceTheme()

        #if os(macOS)
            // On UIKit the editor view posts appearanceDidChangeNotification from traitCollectionDidChange.
            if autoSwitchAppearance {
                DistributedNotificationCenter.default.addObserver(
                    forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
                    object: nil,
                    queue: .main,
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.applyAppearanceTheme()
                        NotificationCenter.default.post(
                            name: .markdownEngineHighlighterDidChangeAppearance,
                            object: nil,
                        )
                    }
                }
            }
        #endif
    }

    /// Drops the internal highlight cache. Call after manual theme changes the bridge can't observe.
    public func clearCache() {
        highlightCache.removeAllObjects()
        failedCache.removeAllObjects()
    }

    private func applyAppearanceTheme() {
        guard let highlighter else { return }
        let theme = isDarkAppearance() ? darkTheme : lightTheme
        if currentTheme != theme {
            currentTheme = theme
            highlighter.setTheme(theme)
            highlightCache.removeAllObjects()
            failedCache.removeAllObjects()
        }
    }

    private func isDarkAppearance() -> Bool {
        guard autoSwitchAppearance else { return false }
        return MarkdownPlatform.isDarkAppearance
    }

    // MARK: - SyntaxHighlighter

    public var appearanceDidChangeNotification: Notification.Name? {
        autoSwitchAppearance ? .markdownEngineHighlighterDidChangeAppearance : nil
    }

    public func codeFont(size: CGFloat) -> PlatformFont {
        for name in preferredFontNames {
            if let font = PlatformFont(name: name, size: size) {
                return font
            }
        }
        return .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    public func backgroundColor() -> PlatformColor {
        isDarkAppearance() ? darkBackground : lightBackground
    }

    public func highlight(code: String, language: String?) -> NSAttributedString? {
        applyAppearanceTheme()
        guard let highlighter else { return nil }

        let normalized = language?.lowercased().trimmingCharacters(in: .whitespaces)
        let langKey = (normalized?.isEmpty == false) ? normalized! : "auto"
        let cacheKey = "\(currentTheme)|\(langKey)|\(code)" as NSString

        if let cached = highlightCache.object(forKey: cacheKey) {
            return cached
        }
        if failedCache.object(forKey: cacheKey) != nil {
            return nil
        }

        let explicit = normalized.flatMap { $0.isEmpty ? nil : $0 }
        let skipExplicit = explicit.map { unsupportedLanguages.contains($0) } ?? false

        var highlighted: NSAttributedString?
        if let lang = explicit, !skipExplicit {
            highlighted = highlighter.highlight(code, as: lang)
            if highlighted == nil {
                // Unknown language — remember and fall back to auto-detect.
                unsupportedLanguages.insert(lang)
                highlighted = highlighter.highlight(code)
            }
        } else {
            highlighted = highlighter.highlight(code)
        }

        // Immutable copy so the cached entry can't be mutated by callers.
        let result = highlighted.map { NSAttributedString(attributedString: $0) }
        if let result {
            highlightCache.setObject(result, forKey: cacheKey, cost: code.utf16.count)
            failedCache.removeObject(forKey: cacheKey)
            return result
        }
        failedCache.setObject(NSNumber(value: true), forKey: cacheKey, cost: code.utf16.count)
        return nil
    }
}
