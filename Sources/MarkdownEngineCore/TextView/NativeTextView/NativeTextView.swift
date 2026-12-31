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

    final class NativeTextView: NSTextView, MarkdownLayoutHost {
        var activeBottomOverscroll: CGFloat = 0
        var annotationHighlights: [EditorHighlight] = [] {
            didSet {
                mdHighlights = highlights + annotationHighlights
                invalidateHighlightLayout(annotationHighlights.changedRanges(from: oldValue))
                if annotationHighlights != oldValue {
                    editorController?.noteAnnotationHighlightsChanged(
                        deferUpdates: deferAnnotationRevisionUpdates,
                    )
                }
            }
        }

        let annotationOverlays = AnnotationOverlayController()
        var baseContentHeight: CGFloat = 0
        var baseFont: PlatformFont {
            get { layoutDelegate.baseFont }
            set {
                if newValue != baseFont { needsFullLayoutOnClamp = true }
                layoutDelegate.baseFont = newValue
            }
        }

        var caretFixTask: Task<Void, Never>?
        var caretIndicatorObservation: NSKeyValueObservation?
        var collaborativeUndo: MarkdownCollaborativeUndo? {
            didSet {
                if let collaborativeUndo {
                    if let proxy = collaborativeUndoProxy {
                        proxy.collaborativeUndo = collaborativeUndo
                    } else {
                        collaborativeUndoProxy = CollaborativeUndoManagerProxy(collaborativeUndo: collaborativeUndo)
                    }
                } else {
                    collaborativeUndoProxy = nil
                }
            }
        }

        let componentOverlays = ComponentOverlayController()
        var configuration: MarkdownEditorConfiguration = .default {
            didSet {
                if configuration.renderingMode != oldValue.renderingMode
                    || configuration.appearanceRevision != oldValue.appearanceRevision
                {
                    needsFullLayoutOnClamp = true
                }
                overscrollPercent = configuration.overscroll.percent
                maxOverscrollPoints = configuration.overscroll.maxPoints
                minOverscrollPoints = configuration.overscroll.minPoints
            }
        }

        var dragStartMouseScreenLoc: CGPoint?
        weak var editorController: MarkdownEditorController?
        /// Drops still waiting on `onDropFiles`; they belong to the document they were dropped on.
        var fileDropTasks: [UUID: Task<Void, Never>] = [:]
        /// The size last given to a parent that left the height to the text.
        var fittedSize: CGSize?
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
                shiftingHighlights = true
                defer { self.shiftingHighlights = false }
                highlights = highlights.moved(forEditAt: location, newLength: new, oldLength: old)
                onHighlightsShifted?()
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
        /// Strongly held: NSTextLayoutManager.delegate is weak.
        let layoutDelegate = MarkdownLayoutManagerDelegate()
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

        override var undoManager: UndoManager? { collaborativeUndoProxy ?? super.undoManager }
        /// Live NSScrollView per wide table; keyed by source-ID hash.
        var wideTableOverlays: [Int: WideTableOverlay] = [:]
        var widthChangeTask: Task<Void, Never>?

        private(set) var collaborativeUndoProxy: CollaborativeUndoManagerProxy?
        private(set) var highlightLayoutTask: Task<Void, Never>?
        private(set) var mdHighlights: [EditorHighlight] = []

        private var deferAnnotationRevisionUpdates = false
        private var shiftingHighlights = false
        private var staleHighlightRanges: [NSRange] = []

        private func invalidateHighlightLayout(_ ranges: [NSRange]) {
            guard !ranges.isEmpty else { return }
            // TextKit cannot lay out the viewport from inside didProcessEditing.
            guard shiftingHighlights else {
                layoutBridge?.invalidateLayout(forCharacterRanges: ranges)
                return
            }
            staleHighlightRanges += ranges
            highlightLayoutTask?.cancel()
            highlightLayoutTask = Task { @MainActor [weak self] in
                guard !Task.isCancelled, let self else { return }
                highlightLayoutTask = nil
                let ranges = staleHighlightRanges
                staleHighlightRanges = []
                layoutBridge?.invalidateLayout(forCharacterRanges: ranges)
            }
        }

        /// Drops the layout still owed to moved highlights, when their document leaves the editor.
        func cancelHighlightLayout() {
            highlightLayoutTask?.cancel()
            highlightLayoutTask = nil
            staleHighlightRanges = []
        }

        /// Drops everything put off to a later turn, when the document leaves the editor or the editor goes away.
        func cancelDeferredWork() {
            cancelFileDrops()
            cancelHighlightLayout()
            caretFixTask?.cancel()
            caretFixTask = nil
            widthChangeTask?.cancel()
            widthChangeTask = nil
        }

        func reconcileAnnotations(_ annotations: [MarkdownAnnotation], deferUpdates: Bool = false) {
            let previous = deferAnnotationRevisionUpdates
            deferAnnotationRevisionUpdates = deferUpdates
            defer { deferAnnotationRevisionUpdates = previous }
            annotationOverlays.reconcile(annotations, in: self)
        }

        func shiftOverlays(by delta: CGPoint) {
            annotationOverlays.shiftOverlays(by: delta)
            componentOverlays.shift(by: delta)
        }

        func removeAllAnnotationOverlays(deferUpdates: Bool = false) {
            let previous = deferAnnotationRevisionUpdates
            deferAnnotationRevisionUpdates = deferUpdates
            defer { deferAnnotationRevisionUpdates = previous }
            annotationOverlays.removeAll()
            annotationHighlights = []
        }

        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted {
                coordinator?.runtime.observe(isFocused: true)
            }
            return accepted
        }

        override func resignFirstResponder() -> Bool {
            let accepted = super.resignFirstResponder()
            if accepted {
                coordinator?.runtime.observe(isFocused: false)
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

        /// setMarkedText skips textDidChange, so restyle the marked paragraph to apply markdown attrs.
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
