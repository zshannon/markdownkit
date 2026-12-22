#if os(macOS)
//
//  NativeTextView.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 18.02.26.
//
//  AppKit `NSTextView` subclass used by the markdown editor. Stored state
//  lives here; behavior is split across `NativeTextView+<Feature>.swift`
//  files in this folder (frame & overscroll, caret workarounds, click remap,
//  paste handling, drag-select boost, task checkbox, spelling policy).
//
//  Bottom-overscroll math lives in `BottomOverscrollPolicy.swift`.
//  Pasteboard image inspection lives in `PasteboardImageReader.swift`.
//

import AppKit
import UniformTypeIdentifiers

final class NativeTextView: NSTextView {
    // MARK: Frame & overscroll state
    var baseContentHeight: CGFloat = 0
    var activeBottomOverscroll: CGFloat = 0
    var isApplyingManagedFrameSize = false
    /// Set on switch/resize to force full-layout height measurement until the cascade settles.
    var pendingFullLayoutMeasure = false
    /// Coalesces wide-table overlay updates to once per runloop (resize fires many per frame).
    var pendingWideTableOverlayUpdate = false
    var suppressAutoRevealOnce: Bool = false

    // MARK: Configuration
    var configuration: MarkdownEditorConfiguration = .default {
        didSet {
            overscrollPercent = configuration.overscroll.percent
            maxOverscrollPoints = configuration.overscroll.maxPoints
            minOverscrollPoints = configuration.overscroll.minPoints
        }
    }
    var overscrollPercent: CGFloat = MarkdownEditorConfiguration.default.overscroll.percent
    var maxOverscrollPoints: CGFloat = MarkdownEditorConfiguration.default.overscroll.maxPoints
    var minOverscrollPoints: CGFloat = MarkdownEditorConfiguration.default.overscroll.minPoints

    // MARK: Editor wiring
    weak var editorController: MarkdownEditorController?
    var onPasteImage: ((NSPasteboard) -> String?)?
    /// Embedder hook for files dropped onto the editor; see `+FileDrop.swift`.
    var onDropFiles: FileDropHandler?
    weak var layoutBridge: LayoutBridge?
    var baseFont: PlatformFont = PlatformFont.systemFont(ofSize: PlatformFont.systemFontSize)
    /// Extra bottom inset reserved for the built-in macOS toolbar overlay.
    var toolbarBottomInset: CGFloat = 0 {
        didSet {
            guard abs(toolbarBottomInset - oldValue) > 0.5, let scrollView = enclosingScrollView else { return }
            applyBottomContentInset(on: scrollView)
        }
    }

    // MARK: Highlights (see `EditorHighlights.swift`)
    var highlights: [EditorHighlight] = [] {
        didSet {
            highlightTracker.track(highlights.isEmpty ? nil : textStorage)
            for range in highlights.changedRanges(from: oldValue) {
                layoutBridge?.invalidateLayout(forCharacterRange: NSIntersectionRange(range, NSRange(location: 0, length: (string as NSString).length)))
            }
        }
    }
    var annotationHighlights: [EditorHighlight] = [] {
        didSet {
            let length = (string as NSString).length
            for range in annotationHighlights.changedRanges(from: oldValue) {
                layoutBridge?.invalidateLayout(forCharacterRange: NSIntersectionRange(range, NSRange(location: 0, length: length)))
            }
        }
    }
    var highlightConfig = MarkdownHighlightConfig() {
        didSet {
            guard highlightConfig != oldValue else { return }
            let length = (string as NSString).length
            for highlight in mdHighlights {
                let clipped = NSIntersectionRange(highlight.range, NSRange(location: 0, length: length))
                guard clipped.length > 0 else { continue }
                layoutBridge?.invalidateLayout(forCharacterRange: clipped)
            }
        }
    }
    let annotationOverlays = AnnotationOverlayController()

    func reconcileAnnotations(_ annotations: [MarkdownAnnotation]) {
        annotationOverlays.reconcile(annotations, in: self)
    }

    func repositionAnnotationOverlays() {
        guard !annotationOverlays.isEmpty else { return }
        annotationOverlays.reposition(in: self)
    }

    func shiftAnnotationOverlays(by delta: CGPoint) {
        annotationOverlays.shiftOverlays(by: delta)
    }

    func removeAllAnnotationOverlays() {
        annotationOverlays.removeAll()
        annotationHighlights = []
    }
    /// Called when typing moved the highlights; the embedder re-anchors them.
    var onHighlightsShifted: (() -> Void)?
    /// A plain click landed on this highlight.
    var onHighlightClick: ((String) -> Void)?
    /// Extra items for the context menu when text is selected (the host's "Highlight").
    var selectionMenu: (() -> [EditorMenuEntry])?
    lazy var highlightTracker: HighlightTracker = {
        let tracker = HighlightTracker()
        tracker.onEdit = { [weak self] location, old, new in
            guard let self, !self.highlights.isEmpty else { return }
            let moved = self.highlights.moved(forEditAt: location, oldLength: old, newLength: new)
            self.highlights = moved
            self.onHighlightsShifted?()
        }
        return tracker
    }()

    // MARK: Caret-workaround state
    var caretIndicatorObservation: NSKeyValueObservation?
    weak var observedCaretIndicator: NSView?
    var isApplyingCaretShift: Bool = false

    // MARK: Drag-select state
    var dragStartMouseScreenLoc: CGPoint?

    // MARK: Image / link bar (see `MarkerBar.swift`)
    lazy var markerBar: MarkerBarPresenter = {
        let presenter = MarkerBarPresenter()
        presenter.textView = self
        return presenter
    }()

    // MARK: Placeholder state
    /// Click-through ghost-text label shown while the document is empty;
    /// managed by `NativeTextView+Placeholder.swift`.
    weak var placeholderView: PlaceholderLabelView?

    // MARK: Wide-table overlay state
    /// Live NSScrollView per wide table; keyed by source-ID hash.
    var wideTableOverlays: [Int: WideTableOverlay] = [:]
    /// Persisted horizontal scroll offset per wide table; survives restyles.
    var tableHorizontalScrollOffsets: [Int: CGFloat] = [:]
    /// Cell to start editing once the table at `tableLocation` is re-rendered
    /// (after a grid edit replaced its source). See `NativeTextView+Tables.swift`.
    var pendingTableFocus: TableCellFocus?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            editorController?.setEditing(true)
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted {
            editorController?.setEditing(false)
        }
        return accepted
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // Forward appearance changes to the embedder's highlighter via its registered notification.
        if let name = configuration.services.syntaxHighlighter.appearanceDidChangeNotification {
            NotificationCenter.default.post(name: name, object: self)
        }
    }

    // setMarkedText skips textDidChange, so restyle the marked paragraph to apply markdown attrs.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        guard hasMarkedText(),
              let coord = delegate as? NativeTextViewCoordinator else { return }
        let marked = markedRange()
        guard marked.location != NSNotFound, marked.length > 0 else { return }
        let nsText = self.string as NSString
        let paragraph = nsText.paragraphRange(for: marked)
        coord.restyleParagraphs([paragraph], in: self)
    }

    deinit { caretIndicatorObservation?.invalidate() }
}

#endif
