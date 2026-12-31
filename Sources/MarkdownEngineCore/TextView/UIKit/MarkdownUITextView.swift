#if os(iOS) || os(visionOS)
//
    //  MarkdownUITextView.swift
    //  MarkdownEngine
//
    //  UIKit counterpart of `NativeTextView`: a TextKit 2 `UITextView` that
    //  hosts the shared parser / styler / layout fragment. Behavior that the
    //  AppKit side spreads over `NativeTextView+*.swift` lives here in compact
    //  form; it grows as features are ported.
//

    import UIKit

    final class MarkdownUITextView: UITextView {
        var annotationHighlights: [EditorHighlight] = [] {
            didSet {
                mdHighlights = highlights + annotationHighlights
                if !annotationHighlights.changedRanges(from: oldValue).isEmpty {
                    invalidateHighlightDisplay()
                }
                if annotationHighlights != oldValue {
                    editorController?.noteAnnotationHighlightsChanged(
                        deferUpdates: deferAnnotationRevisionUpdates,
                    )
                }
            }
        }

        let annotationOverlays = AnnotationOverlayController()
        var baseFont: PlatformFont {
            get { layoutDelegate.baseFont }
            set { layoutDelegate.baseFont = newValue }
        }

        override var bounds: CGRect {
            willSet { noteWidthChange(to: newValue.width) }
        }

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
        var configuration: MarkdownEditorConfiguration = .default
        override var contentSize: CGSize {
            didSet { refitIfNeeded() }
        }

        /// Told when the selection moves (formatting bar state).
        weak var editorController: MarkdownEditorController?
        /// Drops still waiting on `onDropFiles`; they belong to the document they were dropped on.
        var fileDropTasks: [UUID: Task<Void, Never>] = [:]
        /// The size last given to a parent that left the height to the text.
        private(set) var fittedSize: CGSize?
        override var frame: CGRect {
            willSet { noteWidthChange(to: newValue.width) }
        }

        var highlightConfig = MarkdownHighlightConfig() {
            didSet {
                guard highlightConfig != oldValue else { return }
                invalidateHighlightDisplay()
            }
        }

        lazy var highlightTracker: HighlightTracker = {
            let tracker = HighlightTracker()
            tracker.onEdit = { [weak self] location, old, new in
                guard let self, !self.highlights.isEmpty else { return }
                highlights = highlights.moved(forEditAt: location, newLength: new, oldLength: old)
                onHighlightsShifted?()
            }
            return tracker
        }()

        var highlights: [EditorHighlight] = [] {
            didSet {
                highlightTracker.track(highlights.isEmpty ? nil : textStorage)
                mdHighlights = highlights + annotationHighlights
                if !highlights.changedRanges(from: oldValue).isEmpty {
                    invalidateHighlightDisplay()
                }
            }
        }

        /// A drag has moved the caret, and has yet to be settled; see `+Caret.swift`.
        var isCaretDragged = false
        /// The keyboard is a trackpad for the caret; see `+Caret.swift`.
        var isCursorFloating = false
        /// SwiftUI is applying an update to the representable; see `+Tables.swift`.
        var isInSwiftUIUpdate = false
        var layoutBridge: LayoutBridge?
        /// The image / link bar; see `MarkerBar.swift`.
        lazy var markerBar: MarkerBarPresenter = {
            let presenter = MarkerBarPresenter()
            presenter.textView = self
            return presenter
        }()

        /// Embedder hook for files dropped onto the editor; see `+FileDrop.swift`.
        var onDropFiles: FileDropHandler?
        var onHighlightClick: ((String) -> Void)?
        var onHighlightsShifted: (() -> Void)?
        /// Embedder hook for pasted images; see `+Paste.swift`.
        var onPasteImage: ((UIPasteboard) -> String?)?
        /// Focused cell fields an update closed; see `+Tables.swift`.
        var parkedFields: [UITextField] = []
        /// Extra items for the edit menu when text is selected (the host's "Highlight").
        var selectionMenu: (() -> [EditorMenuEntry])?
        // Table grid state; see `MarkdownUITextView+Tables.swift`.
        var tableOverlays: [Int: TableOverlayUIView] = [:]
        override var undoManager: UndoManager? { collaborativeUndoProxy ?? super.undoManager }

        private(set) lazy var keyboardKeeper: UITextField = {
            let field = UITextField(frame: .zero)
            field.isHidden = true
            return field
        }()

        /// Strongly held: NSTextLayoutManager.delegate is weak.
        let layoutDelegate = MarkdownLayoutManagerDelegate()
        private(set) var mdHighlights: [EditorHighlight] = []

        /// The character at the top of the screen when the width started to change (the outline closing,
        /// a sidebar, rotation); the text rewraps, and the view is put back on it.
        private var anchorBeforeResize: Int?
        private lazy var checkboxTap: UITapGestureRecognizer = {
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleCheckboxTap(_:)))
            tap.delegate = self
            return tap
        }()

        private var collaborativeUndoProxy: CollaborativeUndoManagerProxy?
        private var deferAnnotationRevisionUpdates = false

        private lazy var highlightTap: UITapGestureRecognizer = {
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleHighlightTap(_:)))
            tap.delegate = self
            tap.cancelsTouchesInView = false
            return tap
        }()

        private var lastAnnotationLayoutWidth: CGFloat = 0
        private var lastLayoutWidth: CGFloat = 0

        /// The height of all of the text in a column of `width`, for a parent that gives the editor what it needs.
        func fittingHeight(width: CGFloat) -> CGFloat {
            // A swipe across text that is all on show scrolls what is around the editor.
            alwaysBounceVertical = false
            let height = sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height.rounded(.up)
            fittedSize = CGSize(width: width, height: height)
            return height
        }

        /// Asks SwiftUI to measure again once the text has outgrown the size it was given.
        private func refitIfNeeded() {
            guard let fittedSize, abs(bounds.width - fittedSize.width) <= 0.5,
                  abs(contentSize.height - fittedSize.height) > 1 else { return }
            superview?.invalidateIntrinsicContentSize()
        }

        private func noteWidthChange(to width: CGFloat) {
            guard anchorBeforeResize == nil, lastLayoutWidth > 0, abs(width - bounds.width) > 0.5,
                  contentOffset.y > -adjustedContentInset.top + 1 else { return }
            let point = CGPoint(x: textContainerInset.left + 8, y: contentOffset.y + adjustedContentInset.top + 2)
            guard let position = closestPosition(to: point) else { return }
            anchorBeforeResize = offset(from: beginningOfDocument, to: position)
        }

        private func restoreAnchorAfterResize() {
            guard let anchor = anchorBeforeResize else { return }
            anchorBeforeResize = nil
            guard let bridge = layoutBridge else { return }
            let length = textStorage.length
            let probe = NSRange(location: min(max(anchor, 0), max(length - 1, 0)), length: length > 0 ? 1 : 0)
            let box = bridge.boundingRect(forCharacterRange: probe, in: textContainer)
            guard box != .zero else { return }
            let top = box.minY + textContainerInset.top - adjustedContentInset.top
            let maxY = max(contentSize.height - bounds.height + adjustedContentInset.bottom, -adjustedContentInset.top)
            setContentOffset(CGPoint(x: 0, y: min(max(top, -adjustedContentInset.top), maxY)), animated: false)
        }

        /// TextKit draws into both view-backed and standalone layers. Repaint the
        /// existing surfaces without remeasuring text or moving the viewport.
        private func invalidateHighlightDisplay() {
            func invalidateView(_ view: UIView) {
                view.setNeedsDisplay()
                for subview in view.subviews { invalidateView(subview) }
            }
            func invalidateLayer(_ layer: CALayer) {
                layer.setNeedsDisplay()
                for sublayer in layer.sublayers ?? [] { invalidateLayer(sublayer) }
            }
            invalidateView(self)
            invalidateLayer(layer)
        }

        func reconcileAnnotations(_ annotations: [MarkdownAnnotation], deferUpdates: Bool = false) {
            let previous = deferAnnotationRevisionUpdates
            deferAnnotationRevisionUpdates = deferUpdates
            defer { deferAnnotationRevisionUpdates = previous }
            let wasEmpty = annotationOverlays.isEmpty
            annotationOverlays.reconcile(annotations, in: self)
            if wasEmpty != annotationOverlays.isEmpty { editorController?.updateScrollPoller() }
            markerBar.bringToFront()
        }

        func removeAllAnnotationOverlays(deferUpdates: Bool = false) {
            let previous = deferAnnotationRevisionUpdates
            deferAnnotationRevisionUpdates = deferUpdates
            defer { deferAnnotationRevisionUpdates = previous }
            annotationOverlays.removeAll()
            editorController?.updateScrollPoller()
            annotationHighlights = []
        }

        private func highlight(at point: CGPoint) -> EditorHighlight? {
            guard !highlights.isEmpty, let position = closestPosition(to: point) else { return nil }
            return highlights.highlight(at: offset(from: beginningOfDocument, to: position))
        }

        @objc private func handleHighlightTap(_ gesture: UITapGestureRecognizer) {
            guard let hit = highlight(at: gesture.location(in: self)) else { return }
            onHighlightClick?(hit.id)
        }

        init() {
            super.init(frame: .zero, textContainer: nil)
            // Opt into TextKit 2 explicitly; UITextView falls back to TextKit 1 if
            // anything touches `layoutManager`, which would bypass our fragments.
            guard let tlm = textLayoutManager else {
                assertionFailure("MarkdownUITextView requires TextKit 2")
                return
            }
            layoutDelegate.baseFont = .preferredFont(forTextStyle: .body)
            layoutDelegate.host = self
            tlm.delegate = layoutDelegate
            layoutBridge = LayoutBridge(tlm)
            layoutBridge?.textView = self

            alwaysBounceVertical = true
            keyboardDismissMode = .interactive
            smartQuotesType = .no
            smartDashesType = .no
            autocapitalizationType = .sentences
            textContainer.lineFragmentPadding = 0

            addGestureRecognizer(checkboxTap)
            addGestureRecognizer(highlightTap)
            textDropDelegate = self

            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _: UITraitCollection) in
                self.appearanceChanged()
            }
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

        deinit {
            fileDropTasks.values.forEach { $0.cancel() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // Wide-table decisions and overlay frames depend on the column width.
            if abs(bounds.width - lastLayoutWidth) > 0.5 {
                lastLayoutWidth = bounds.width
                markdownCoordinator?.rebuildAll(
                    self, held: markdownCoordinator?.runtime.heldCaret, revealed: session.revealed,
                )
                restoreAnchorAfterResize()
            }
            // Text above a table can change height without a restyle of the table
            // (an image switching to its source line, lazy layout finishing), which
            // left grids floating over the wrong text until the next tap.
            if !tableOverlays.isEmpty { repositionTableOverlays() }
            // Also what brings the ones that scroll into view.
            componentOverlays.place(in: self)
            if !annotationOverlays.isEmpty {
                let widthChanged = abs(bounds.width - lastAnnotationLayoutWidth) > 0.5
                if widthChanged { lastAnnotationLayoutWidth = bounds.width }
                if widthChanged || annotationOverlays.hasDeferredOffscreenEntries {
                    repositionAnnotationOverlays(forceAll: widthChanged)
                }
            }
        }

        private func appearanceChanged() {
            if let name = configuration.services.syntaxHighlighter.appearanceDidChangeNotification {
                NotificationCenter.default.post(name: name, object: self)
            }
            markdownCoordinator?.rebuildAll(
                self, held: markdownCoordinator?.runtime.heldCaret, revealed: session.revealed,
            )
        }

        /// Range of the `[ ]` / `[x]` under `point` (view coordinates), if any.
        private func checkboxRange(at point: CGPoint) -> (range: NSRange, checked: Bool)? {
            guard let bridge = layoutBridge else { return nil }
            let containerPoint = CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top)
            let storage = textStorage
            var hit: (NSRange, Bool)?
            storage.enumerateAttribute(.taskCheckbox, in: NSRange(
                location: 0,
                length: storage.length,
            )) { value, range, stop in
                guard let checked = value as? Bool else { return }
                // A 44 pt target (HIG minimum) centred on the drawn box: the `[ ]`
                // characters themselves are shrunk under it, so their rect is tiny.
                let box = bridge.boundingRect(forCharacterRange: range, in: textContainer)
                let rect = CGRect(x: box.midX - 22, y: box.midY - 22, width: 44, height: 44).union(box)
                if rect.contains(containerPoint) {
                    hit = (range, checked)
                    stop.pointee = true
                }
            }
            return hit
        }

        @objc private func handleCheckboxTap(_ gesture: UITapGestureRecognizer) {
            guard let (range, checked) = checkboxRange(at: gesture.location(in: self)) else { return }
            let text = (textStorage.string as NSString).substring(with: range)
            guard text.range(of: #"\[[ xX]\]"#, options: .regularExpression) != nil else { return }
            if configuration.checkbox.movesCheckedToBottom, !checked,
               let edit = MarkdownFormatting.toggleCheckbox(
                   at: range.location,
                   in: textStorage.string,
                   moveCheckedToBottom: true,
               )
            {
                insertMarkdown(edit.replacement, replacing: edit.range, actionName: "Check")
                return
            }
            mdReplace(range, with: checked ? "[ ]" : "[x]")
            (delegate as? MarkdownUICoordinator)?.textChanged(self)
        }
    }

    extension MarkdownUITextView: UIGestureRecognizerDelegate {
        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            // Only scrolling reaches through a component. The caret, the loupe and the menus belong to the text.
            if gestureRecognizer !== panGestureRecognizer,
               componentOverlays.containsOverlay(at: gestureRecognizer.location(in: self), in: self) { return false }
            if gestureRecognizer === checkboxTap {
                if annotationOverlays.containsOverlay(at: gestureRecognizer.location(in: self), in: self) {
                    return false
                }
                return checkboxRange(at: gestureRecognizer.location(in: self)) != nil
            }
            if gestureRecognizer === highlightTap {
                if annotationOverlays.containsOverlay(at: gestureRecognizer.location(in: self), in: self) {
                    return false
                }
                return highlight(at: gestureRecognizer.location(in: self)) != nil
            }
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool
        {
            // The highlight tap only observes: the caret still lands where the finger did.
            g === highlightTap || other === highlightTap
        }
    }

    extension MarkdownUITextView: MarkdownLayoutHost {
        var mdBackingScale: CGFloat { window?.screen.scale ?? traitCollection.displayScale }
        var mdHighlightConfig: MarkdownHighlightConfig { highlightConfig }
        var mdSelectedRanges: [NSRange] { [selectedRange] }

        func ensureVisibleLayout() {
            textLayoutManager?.textViewportLayoutController.layoutViewport()
        }
    }
#endif
