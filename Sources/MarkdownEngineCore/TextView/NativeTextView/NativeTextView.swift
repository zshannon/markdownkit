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
    var activeBottomOverscroll: CGFloat = 0
    var annotationHighlights: [EditorHighlight] = [] {
        didSet {
            mdHighlights = highlights + annotationHighlights
            invalidateHighlightLayout(annotationHighlights.changedRanges(from: oldValue))
        }
    }
    let annotationOverlays = AnnotationOverlayController()
    var baseContentHeight: CGFloat = 0
    var baseFont: PlatformFont = PlatformFont.systemFont(ofSize: PlatformFont.systemFontSize) {
        didSet {
            if baseFont != oldValue { needsFullLayoutOnClamp = true }
        }
    }
    var caretIndicatorObservation: NSKeyValueObservation?
    var configuration: MarkdownEditorConfiguration = .default {
        didSet {
            if configuration.renderingMode != oldValue.renderingMode
                || configuration.appearanceRevision != oldValue.appearanceRevision {
                needsFullLayoutOnClamp = true
            }
            overscrollPercent = configuration.overscroll.percent
            maxOverscrollPoints = configuration.overscroll.maxPoints
            minOverscrollPoints = configuration.overscroll.minPoints
        }
    }
    var dragStartMouseScreenLoc: CGPoint?
    weak var editorController: MarkdownEditorController?
    var highlightConfig = MarkdownHighlightConfig() {
        didSet {
            guard highlightConfig != oldValue else { return }
            invalidateHighlightLayout(mdHighlights.map(\.range))
        }
    }
    lazy var highlightTracker: HighlightTracker = {
        let tracker = HighlightTracker()
        tracker.onEdit = { [weak self] location, old, new in
            guard let self, !self.highlights.isEmpty else { return }
            self.shiftingHighlights = true
            defer { self.shiftingHighlights = false }
            self.highlights = self.highlights.moved(forEditAt: location, newLength: new, oldLength: old)
            self.onHighlightsShifted?()
        }
        return tracker
    }()
    var highlights: [EditorHighlight] = [] {
        didSet {
            highlightTracker.track(highlights.isEmpty ? nil : textStorage)
            mdHighlights = highlights + annotationHighlights
            invalidateHighlightLayout(highlights.changedRanges(from: oldValue))
        }
    }
    var isApplyingCaretShift: Bool = false
    var isApplyingManagedFrameSize = false
    weak var layoutBridge: LayoutBridge?
    lazy var markerBar: MarkerBarPresenter = {
        let presenter = MarkerBarPresenter()
        presenter.textView = self
        return presenter
    }()
    var maxOverscrollPoints: CGFloat = MarkdownEditorConfiguration.default.overscroll.maxPoints
    var minOverscrollPoints: CGFloat = MarkdownEditorConfiguration.default.overscroll.minPoints
    /// A partial measurement can underestimate the last fragment after an edit.
    var needsFullLayoutOnClamp = true
    weak var observedCaretIndicator: NSView?
    /// Embedder hook for files dropped onto the editor; see `+FileDrop.swift`.
    var onDropFiles: FileDropHandler?
    /// A plain click landed on this highlight.
    var onHighlightClick: ((String) -> Void)?
    /// Called when typing moved the highlights; the embedder re-anchors them.
    var onHighlightsShifted: (() -> Void)?
    var onPasteImage: ((NSPasteboard) -> String?)?
    var overscrollPercent: CGFloat = MarkdownEditorConfiguration.default.overscroll.percent
    /// Cell to start editing once the table at `tableLocation` is re-rendered
    /// (after a grid edit replaced its source). See `NativeTextView+Tables.swift`.
    var pendingTableFocus: TableCellFocus?
    /// Coalesces wide-table overlay updates to once per runloop (resize fires many per frame).
    var pendingWideTableOverlayUpdate = false
    /// Click-through ghost-text label shown while the document is empty;
    /// managed by `NativeTextView+Placeholder.swift`.
    weak var placeholderView: PlaceholderLabelView?
    /// Extra items for the context menu when text is selected (the host's "Highlight").
    var selectionMenu: (() -> [EditorMenuEntry])?
    var suppressAutoRevealOnce: Bool = false
    /// Persisted horizontal scroll offset per wide table; survives restyles.
    var tableHorizontalScrollOffsets: [Int: CGFloat] = [:]
    /// Extra bottom inset reserved for the built-in macOS toolbar overlay.
    var toolbarBottomInset: CGFloat = 0 {
        didSet {
            guard abs(toolbarBottomInset - oldValue) > 0.5, let scrollView = enclosingScrollView else { return }
            applyBottomContentInset(on: scrollView)
        }
    }
    /// Live NSScrollView per wide table; keyed by source-ID hash.
    var wideTableOverlays: [Int: WideTableOverlay] = [:]

    private(set) var mdHighlights: [EditorHighlight] = []

    private var needsAnnotationReposition = false
    private var pendingAnnotationOverlayUpdate = false
    private var shiftingHighlights = false

    private func invalidateHighlightLayout(_ ranges: [NSRange]) {
        guard !ranges.isEmpty else { return }
        // TextKit cannot lay out the viewport from inside didProcessEditing.
        if shiftingHighlights {
            DispatchQueue.main.async { [weak self] in
                self?.layoutBridge?.invalidateLayout(forCharacterRanges: ranges)
            }
        } else {
            layoutBridge?.invalidateLayout(forCharacterRanges: ranges)
        }
    }

    func reconcileAnnotations(_ annotations: [MarkdownAnnotation]) {
        annotationOverlays.reconcile(annotations, in: self)
    }

    func scheduleAnnotationOverlayReposition(forceAll: Bool = true) {
        guard !annotationOverlays.isEmpty else { return }
        needsAnnotationReposition = needsAnnotationReposition || forceAll
        guard !pendingAnnotationOverlayUpdate else { return }
        pendingAnnotationOverlayUpdate = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let forceAll = self.needsAnnotationReposition
            self.needsAnnotationReposition = false
            self.pendingAnnotationOverlayUpdate = false
            self.annotationOverlays.reposition(forceAll: forceAll, in: self)
        }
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
