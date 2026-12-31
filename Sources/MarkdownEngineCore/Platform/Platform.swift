//
//  Platform.swift
//  MarkdownEngine
//
//  Cross-platform type aliases. Everything outside `TextView/` is written
//  against these so the parser, styler, and renderer compile for both
//  AppKit (macOS) and UIKit (iOS / iPadOS).
//

#if os(macOS)
    import AppKit

    public typealias PlatformFont = NSFont
    public typealias PlatformColor = NSColor
    public typealias PlatformImage = NSImage
    public typealias PlatformFontDescriptor = NSFontDescriptor
    public typealias PlatformBezierPath = NSBezierPath
    public typealias PlatformTextView = NSTextView
#else
    import UIKit

    public typealias PlatformFont = UIFont
    public typealias PlatformColor = UIColor
    public typealias PlatformImage = UIImage
    public typealias PlatformFontDescriptor = UIFontDescriptor
    public typealias PlatformBezierPath = UIBezierPath
    public typealias PlatformTextView = UITextView
#endif

// MARK: - Appearance

#if os(macOS)
    public typealias PlatformAppearance = NSAppearance
#else
    public typealias PlatformAppearance = UITraitCollection
#endif

extension PlatformAppearance {
    /// The appearance the app is currently drawing with.
    @MainActor static var mdCurrent: PlatformAppearance {
        #if os(macOS)
            NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()
        #else
            UITraitCollection.current
        #endif
    }

    func mdPerformAsCurrent(_ block: () -> Void) {
        #if os(macOS)
            performAsCurrentDrawingAppearance(block)
        #else
            performAsCurrent(block)
        #endif
    }
}

public extension PlatformColor {
    /// Resolves a dynamic (light/dark) color to concrete sRGB components
    /// under `appearance`, so `withAlphaComponent` doesn't freeze the wrong variant.
    internal func mdResolved(in appearance: PlatformAppearance) -> PlatformColor {
        #if os(macOS)
            var resolved: PlatformColor = self
            appearance.performAsCurrentDrawingAppearance {
                resolved = self.usingColorSpace(.sRGB) ?? self
            }
            return resolved
        #else
            return resolvedColor(with: appearance)
        #endif
    }

    // Semantic system colors under one name on both platforms.
    #if os(macOS)
        static var mdLabel: PlatformColor { .labelColor }
        static var mdSecondaryLabel: PlatformColor { .secondaryLabelColor }
        static var mdTertiaryLabel: PlatformColor { .tertiaryLabelColor }
        static var mdLink: PlatformColor { .linkColor }
    #else
        static var mdLabel: PlatformColor { .label }
        static var mdSecondaryLabel: PlatformColor { .secondaryLabel }
        static var mdTertiaryLabel: PlatformColor { .tertiaryLabel }
        static var mdLink: PlatformColor { .link }
    #endif
}

// MARK: - Drawing

extension PlatformImage {
    /// Draws an image in a top-left-origin (flipped) coordinate space on both platforms.
    static func mdDrawing(size: CGSize, _ draw: @escaping () -> Void) -> PlatformImage {
        #if os(macOS)
            return NSImage(size: size, flipped: true) { _ in draw(); return true }
        #else
            let format = UIGraphicsImageRendererFormat.preferred()
            format.opaque = false
            return UIGraphicsImageRenderer(size: size, format: format).image { _ in draw() }
        #endif
    }
}

#if os(iOS) || os(visionOS)
    extension UIBezierPath {
        /// AppKit spelling, so path-building code is shared.
        func line(to point: CGPoint) { addLine(to: point) }
    }
#endif

// MARK: - Text view

extension PlatformTextView {
    #if os(iOS) || os(visionOS)
        /// AppKit spelling of the full document text.
        var string: String { text ?? "" }

        func setSelectedRange(_ range: NSRange) { selectedRange = range }

        /// UIScrollView's bounds are its visible rect.
        var visibleRect: CGRect { bounds }
    #endif

    var mdEditTracker: PlatformEditorCoordinator? { delegate as? PlatformEditorCoordinator }

    var mdHasMarkedText: Bool {
        #if os(macOS)
            hasMarkedText()
        #else
            markedTextRange != nil
        #endif
    }

    var mdSelectedRange: NSRange {
        #if os(macOS)
            selectedRange()
        #else
            selectedRange
        #endif
    }

    /// Text storage as an optional on both platforms (non-optional on UIKit).
    var mdTextStorage: NSTextStorage? { textStorage }

    /// Replaces `range` with `string` as a single undoable user-level edit,
    /// flagged as programmatic for the coordinator.
    @discardableResult
    func mdReplace(_ range: NSRange, with string: String) -> Bool {
        let changed: Bool = if let tracker = mdEditTracker {
            tracker.withStorageMutation { replaceStorage(range, with: string) }
        } else {
            replaceStorage(range, with: string)
        }
        #if os(macOS)
            // Notify once, after the storage edit and its delegate echoes settle.
            if changed { didChangeText() }
        #endif
        return changed
    }

    private func replaceStorage(_ range: NSRange, with string: String) -> Bool {
        #if os(macOS)
            guard let textStorage, shouldChangeText(in: range, replacementString: string) else { return false }
            textStorage.replaceCharacters(in: range, with: string)
        #else
            // Write the storage directly: `replace(_:withText:)` runs the text
            // through input processing (smart dashes turn a table's `---` into `—`).
            let storage = textStorage
            guard NSMaxRange(range) <= storage.length else { return false }
            let previous = storage.attributedSubstring(from: range).string
            let inserted = NSRange(location: range.location, length: (string as NSString).length)
            undoManager?.registerUndo(withTarget: self) { tv in
                tv.mdReplace(inserted, with: previous)
                // Undo/redo isn't a coordinator-driven edit: let it sync and restyle.
                tv.delegate?.textViewDidChange?(tv)
                // Without a typed edit's range that restyles around the caret, wherever that is.
                let restored = NSRange(location: range.location, length: (previous as NSString).length)
                tv.mdEditTracker?.restyleParagraphs([restored], in: tv)
            }
            let caret = selectedRange
            storage.replaceCharacters(in: range, with: string)
            // Keep the caret where it was relative to the edit.
            if caret.location >= NSMaxRange(range) {
                selectedRange = NSRange(location: caret.location - range.length + inserted.length, length: caret.length)
            } else if caret.location > range.location {
                selectedRange = NSRange(location: NSMaxRange(inserted), length: 0)
            }
        #endif
        return true
    }
}

// MARK: - Fonts

#if os(iOS) || os(visionOS)
    extension UIFontDescriptor.SymbolicTraits {
        // AppKit spellings, so trait code is shared.
        static let bold: Self = .traitBold
        static let italic: Self = .traitItalic
        static let monoSpace: Self = .traitMonoSpace
    }
#endif

extension PlatformFont {
    /// `descriptor` with its symbolic traits replaced by `traits`; nil if the
    /// family has no such face.
    static func md(descriptor: PlatformFontDescriptor, traits: PlatformFontDescriptor.SymbolicTraits,
                   size: CGFloat) -> PlatformFont?
    {
        #if os(macOS)
            return PlatformFont(descriptor: descriptor.withSymbolicTraits(traits), size: size)
        #else
            guard let d = descriptor.withSymbolicTraits(traits) else { return nil }
            return PlatformFont(descriptor: d, size: size)
        #endif
    }
}

// MARK: - Attribute keys and values

#if os(iOS) || os(visionOS)
    extension NSAttributedString.Key {
        /// AppKit's spelling-state key. UIKit has no equivalent and ignores it;
        /// `MarkdownTextLayoutFragment` reads it to take spelling marks away.
        static let spellingState = NSAttributedString.Key("NSSpellingState")
    }
#endif

extension NSValue {
    convenience init(mdRect rect: CGRect) {
        #if os(macOS)
            self.init(rect: rect)
        #else
            self.init(cgRect: rect)
        #endif
    }

    var mdRect: CGRect {
        #if os(macOS)
            rectValue
        #else
            cgRectValue
        #endif
    }
}

public extension PlatformColor {
    #if os(macOS)
        static var mdTextBackground: PlatformColor { .textBackgroundColor }
    #else
        static var mdTextBackground: PlatformColor { .systemBackground }
    #endif

    /// sRGB components, or nil for pattern / non-convertible colors.
    internal var mdRGB: (r: CGFloat, g: CGFloat, b: CGFloat)? {
        #if os(macOS)
            guard let c = usingColorSpace(.deviceRGB) else { return nil }
            return (c.redComponent, c.greenComponent, c.blueComponent)
        #else
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            return getRed(&r, green: &g, blue: &b, alpha: &a) ? (r, g, b) : nil
        #endif
    }
}

// MARK: - Layout host

/// What the layout fragment and styler need from the editor's text view.
/// Implemented by `NativeTextView` (AppKit) and `MarkdownUITextView` (UIKit).
@MainActor
protocol MarkdownLayoutHost: AnyObject, Sendable {
    var configuration: MarkdownEditorConfiguration { get }
    var layoutBridge: LayoutBridge? { get }
    /// Device pixels per point for pixel-snapping.
    var mdBackingScale: CGFloat { get }
    var mdSelectedRanges: [NSRange] { get }
    /// Highlights painted behind the text (see `EditorHighlight`).
    var mdHighlights: [EditorHighlight] { get }
    /// Geometry styling for behind-text highlights (see `MarkdownHighlightConfig`).
    var mdHighlightConfig: MarkdownHighlightConfig { get }
    /// Forces TextKit 2 to lay out the visible viewport now.
    func ensureVisibleLayout()
}

extension NSTextLayoutManager {
    #if os(macOS)
        /// The editor view driving this layout manager, if any.
        var mdHost: MarkdownLayoutHost? { textContainer?.textView as? MarkdownLayoutHost }
    #else
        /// UIKit text containers have no view back-pointer.
        var mdHost: MarkdownLayoutHost? { (delegate as? MarkdownLayoutManagerDelegate)?.host }
    #endif

    /// Reads the editor view while TextKit lays out or draws it: on the main thread, though TextKit's
    /// overridable API is declared for any.
    func readHost<Value: Sendable>(_ read: @MainActor (any MarkdownLayoutHost) -> Value?) -> Value? {
        guard let host = mdHost else { return nil }
        return MainActor.assumeIsolated { read(host) }
    }
}

// MARK: - Graphics context

/// Makes `cgContext` the current platform drawing context (flipped on macOS,
/// natively top-left on UIKit) so NSString/NSImage/UIImage drawing lands in it.
func mdPushGraphicsContext(_ cgContext: CGContext) {
    #if os(macOS)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cgContext, flipped: true)
    #else
        UIGraphicsPushContext(cgContext)
    #endif
}

func mdPopGraphicsContext() {
    #if os(macOS)
        NSGraphicsContext.restoreGraphicsState()
    #else
        UIGraphicsPopContext()
    #endif
}

extension PlatformImage {
    static func mdSymbol(_ name: String) -> PlatformImage? {
        #if os(macOS)
            PlatformImage(systemSymbolName: name, accessibilityDescription: nil)
        #else
            PlatformImage(systemName: name)
        #endif
    }
}

extension PlatformImage {
    func mdApplying(_ config: PlatformImage.SymbolConfiguration) -> PlatformImage? {
        #if os(macOS)
            withSymbolConfiguration(config)
        #else
            applyingSymbolConfiguration(config)
        #endif
    }
}

// MARK: - Public helpers for bridge modules

public enum MarkdownPlatform {
    /// Whether the app is currently drawing in a dark appearance.
    @MainActor public static var isDarkAppearance: Bool {
        #if os(macOS)
            let appearance = NSApp?.keyWindow?.effectiveAppearance ?? NSApp?.effectiveAppearance ?? NSAppearance
                .currentDrawing()
            return appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        #else
            return UITraitCollection.current.userInterfaceStyle == .dark
        #endif
    }

    /// 0–1 sRGB components of `color`, or nil if it can't be converted.
    public static func rgb(_ color: PlatformColor) -> (r: CGFloat, g: CGFloat, b: CGFloat)? {
        color.mdRGB
    }
}

extension PlatformFont {
    /// Font by PostScript name, falling back to the system font. System
    /// fonts report private names (`.SFUI-Regular`, `.AppleSystemUIFont`)
    /// that `init(name:size:)` doesn't resolve reliably — UIKit returns
    /// Times for them — so those map straight to the system font.
    static func md(named name: String, size: CGFloat) -> PlatformFont {
        switch name {
        case MarkdownFontName.serif: return .md(design: .serif, size: size)
        case MarkdownFontName.monospaced: return .monospacedSystemFont(ofSize: size, weight: .regular)
        case MarkdownFontName.rounded: return .md(design: .rounded, size: size)
        case MarkdownFontName.system: return .systemFont(ofSize: size)
        default: break
        }
        if !name.hasPrefix("."), let font = PlatformFont(name: name, size: size) { return font }
        return .systemFont(ofSize: size)
    }

    /// The system font in `design`, or the plain system font if the design isn't available.
    static func md(design: PlatformFontDescriptor.SystemDesign, size: CGFloat) -> PlatformFont {
        let base = PlatformFont.systemFont(ofSize: size)
        guard let descriptor = base.fontDescriptor.withDesign(design) else { return base }
        #if os(macOS)
            return PlatformFont(descriptor: descriptor, size: size) ?? base
        #else
            return PlatformFont(descriptor: descriptor, size: size)
        #endif
    }
}
