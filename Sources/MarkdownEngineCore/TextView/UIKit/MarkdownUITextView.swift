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
    var configuration: MarkdownEditorConfiguration = .default
    var baseFont: PlatformFont = .preferredFont(forTextStyle: .body)
    var layoutBridge: LayoutBridge?
    /// Embedder hook for files dropped onto the editor; see `+FileDrop.swift`.
    var onDropFiles: FileDropHandler?
    /// Embedder hook for pasted images; see `+Paste.swift`.
    var onPasteImage: ((UIPasteboard) -> String?)?
    /// Told when the selection moves (formatting bar state).
    weak var editorController: MarkdownEditorController?

    /// Strongly held: NSTextLayoutManager.delegate is weak.
    private(set) var layoutDelegate = MarkdownLayoutManagerDelegate()

    // Table grid state; see `MarkdownUITextView+Tables.swift`.
    var tableOverlays: [Int: TableOverlayUIView] = [:]
    /// The image / link bar; see `MarkerBar.swift`.
    lazy var markerBar: MarkerBarPresenter = {
        let presenter = MarkerBarPresenter()
        presenter.textView = self
        return presenter
    }()
    var pendingTableOverlayUpdate = false
    var pendingTableFocus: TableCellFocus?
    private(set) lazy var keyboardKeeper: UITextField = {
        let field = UITextField(frame: .zero)
        field.isHidden = true
        return field
    }()
    private var lastLayoutWidth: CGFloat = 0
    /// The character at the top of the screen when the width started to change (the outline closing,
    /// a sidebar, rotation); the text rewraps, and the view is put back on it.
    private var anchorBeforeResize: Int?

    override var bounds: CGRect {
        willSet { noteWidthChange(to: newValue.width) }
    }
    override var frame: CGRect {
        willSet { noteWidthChange(to: newValue.width) }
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

    // MARK: Highlights (see `EditorHighlights.swift`)
    var highlights: [EditorHighlight] = [] {
        didSet {
            highlightTracker.track(highlights.isEmpty ? nil : textStorage)
            let changed = highlights.changedRanges(from: oldValue)
            // Typing shifts them from inside `didProcessEditing`, where invalidating makes TextKit 2 lay
            // out the viewport and raise an exception (a crash when typing next to a highlight).
            if shiftingHighlights {
                DispatchQueue.main.async { [weak self] in self?.invalidateHighlightLayout(changed) }
            } else {
                invalidateHighlightLayout(changed)
            }
        }
    }
    var annotationHighlights: [EditorHighlight] = [] {
        didSet {
            let changed = annotationHighlights.changedRanges(from: oldValue)
            if shiftingHighlights {
                DispatchQueue.main.async { [weak self] in self?.invalidateHighlightLayout(changed) }
            } else {
                invalidateHighlightLayout(changed)
            }
        }
    }
    var highlightConfig = MarkdownHighlightConfig() {
        didSet {
            guard highlightConfig != oldValue else { return }
            let ranges = mdHighlights.map(\.range)
            guard !ranges.isEmpty else { return }
            if shiftingHighlights {
                DispatchQueue.main.async { [weak self] in self?.invalidateHighlightLayout(ranges) }
            } else {
                invalidateHighlightLayout(ranges)
            }
        }
    }
    let annotationOverlays = AnnotationOverlayController()
    private var lastAnnotationLayoutWidth: CGFloat = 0
    private var needsAnnotationReposition = false
    private var pendingAnnotationOverlayUpdate = false

    func reconcileAnnotations(_ annotations: [MarkdownAnnotation]) {
        annotationOverlays.reconcile(annotations, in: self)
        markerBar.bringToFront()
    }

    func removeAllAnnotationOverlays() {
        annotationOverlays.removeAll()
        annotationHighlights = []
    }

    func scheduleAnnotationOverlayReposition() {
        guard !annotationOverlays.isEmpty else { return }
        needsAnnotationReposition = true
        guard !pendingAnnotationOverlayUpdate else { return }
        pendingAnnotationOverlayUpdate = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingAnnotationOverlayUpdate = false
            self.needsAnnotationReposition = false
            self.annotationOverlays.reposition(in: self)
        }
    }

    func repositionAnnotationOverlays(forceAll: Bool = true) {
        guard !annotationOverlays.isEmpty else { return }
        needsAnnotationReposition = false
        annotationOverlays.reposition(in: self, forceAll: forceAll)
    }
    private var shiftingHighlights = false
    private func invalidateHighlightLayout(_ ranges: [NSRange]) {
        for range in ranges {
            layoutBridge?.invalidateLayout(forCharacterRange: NSIntersectionRange(range, NSRange(location: 0, length: textStorage.length)))
        }
    }
    var onHighlightsShifted: (() -> Void)?
    var onHighlightClick: ((String) -> Void)?
    /// Extra items for the edit menu when text is selected (the host's "Highlight").
    var selectionMenu: (() -> [EditorMenuEntry])?
    lazy var highlightTracker: HighlightTracker = {
        let tracker = HighlightTracker()
        tracker.onEdit = { [weak self] location, old, new in
            guard let self, !self.highlights.isEmpty else { return }
            self.shiftingHighlights = true
            self.highlights = self.highlights.moved(forEditAt: location, oldLength: old, newLength: new)
            self.shiftingHighlights = false
            self.onHighlightsShifted?()
        }
        return tracker
    }()

    private lazy var highlightTap: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleHighlightTap(_:)))
        tap.delegate = self
        tap.cancelsTouchesInView = false
        return tap
    }()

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
        tlm.delegate = layoutDelegate
        tlm.mdHost = self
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

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Wide-table decisions and overlay frames depend on the column width.
        if abs(bounds.width - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = bounds.width
            (delegate as? MarkdownUICoordinator)?.rebuildAll(self)
            restoreAnchorAfterResize()
        }
        // Text above a table can change height without a restyle of the table
        // (an image switching to its source line, lazy layout finishing), which
        // left grids floating over the wrong text until the next tap.
        if !tableOverlays.isEmpty { repositionTableOverlays() }
        if !annotationOverlays.isEmpty {
            let widthChanged = abs(bounds.width - lastAnnotationLayoutWidth) > 0.5
            if widthChanged { lastAnnotationLayoutWidth = bounds.width }
            let forceAll = widthChanged || needsAnnotationReposition
            if forceAll || annotationOverlays.hasDeferredOffscreenEntries {
                repositionAnnotationOverlays(forceAll: forceAll)
            }
        }
    }

    // MARK: Appearance

    private func appearanceChanged() {
        if let name = configuration.services.syntaxHighlighter.appearanceDidChangeNotification {
            NotificationCenter.default.post(name: name, object: self)
        }
        (delegate as? MarkdownUICoordinator)?.rebuildAll(self)
    }

    // MARK: Task checkboxes

    private lazy var checkboxTap: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleCheckboxTap(_:)))
        tap.delegate = self
        return tap
    }()

    /// Range of the `[ ]` / `[x]` under `point` (view coordinates), if any.
    private func checkboxRange(at point: CGPoint) -> (range: NSRange, checked: Bool)? {
        guard let bridge = layoutBridge else { return nil }
        let containerPoint = CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top)
        let storage = textStorage
        var hit: (NSRange, Bool)?
        storage.enumerateAttribute(.taskCheckbox, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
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
           let edit = MarkdownFormatting.toggleCheckbox(at: range.location, in: textStorage.string, moveCheckedToBottom: true) {
            insertMarkdown(edit.replacement, replacing: edit.range, actionName: "Check")
            return
        }
        mdReplace(range, with: checked ? "[ ]" : "[x]")
        (delegate as? MarkdownUICoordinator)?.textChanged(self)
    }
}

extension MarkdownUITextView: UIGestureRecognizerDelegate {
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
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

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // The highlight tap only observes: the caret still lands where the finger did.
        g === highlightTap || other === highlightTap
    }
}

extension MarkdownUITextView: MarkdownLayoutHost {
    var mdBackingScale: CGFloat { window?.screen.scale ?? traitCollection.displayScale }
    var mdFont: PlatformFont? { font }
    var mdSelectedRanges: [NSRange] { [selectedRange] }
    var mdHighlightConfig: MarkdownHighlightConfig { highlightConfig }
    var mdHighlights: [EditorHighlight] { highlights + annotationHighlights }

    func ensureVisibleLayout() {
        textLayoutManager?.textViewportLayoutController.layoutViewport()
    }
}
#endif
