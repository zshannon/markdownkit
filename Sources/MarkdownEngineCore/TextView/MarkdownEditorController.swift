//
//  MarkdownEditorController.swift
//  MarkdownEngine
//
//  A handle on one editor, for commands that come from outside it (a
//  "Link to Note" picker, toolbar buttons). Pass it to
//  `NativeTextViewWrapper(controller:)`; unlike the notification bus it
//  addresses exactly this editor, so several windows don't interfere.
//

#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Foundation
import Observation

@MainActor
@Observable
public final class MarkdownEditorController {
    #if os(macOS)
    @ObservationIgnored weak var textView: NativeTextView? {
        didSet { if textView !== oldValue { observeEditing(); attachHighlights(); refreshBlockStyle() } }
    }
    #else
    @ObservationIgnored weak var textView: MarkdownUITextView? {
        didSet {
            textView?.editorController = self
            if textView !== oldValue { observeEditing(); attachHighlights(); refreshBlockStyle() }
        }
    }
    #endif

    /// True while the editor has keyboard focus (iOS: while editing), e.g.
    /// to show a formatting bar above the keyboard.
    public private(set) var isEditing = false
    /// The editor or one of its table cells has the keyboard.
    public var isEditingAnything: Bool { isEditing || tableCell != nil }
    /// The block style of the caret's line, refreshed as the selection moves.
    public private(set) var currentBlockStyle: MarkdownFormatting.BlockStyle = .body
    /// Inline styles active at the selection (or the edited table cell's
    /// selection), refreshed as the selection or text changes.
    public private(set) var currentInlineStyles: Set<MarkdownFormatting.InlineStyle> = []
    /// The selection (UTF-16 range in the markdown source), refreshed as it
    /// moves; observable, unlike `selectedRange` (e.g. a selection word count).
    public private(set) var selection = NSRange(location: 0, length: 0)

    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    /// The table cell being edited in its own field (iOS grid), if any.
    public struct TableCell: Equatable, Sendable {
        /// 0 is the header row; data rows count from 1, as in formulas.
        public let row: Int
        public let column: Int
        /// The cell's formula address ("B2"); nil for the header row.
        public var address: String? {
            guard row > 0 else { return nil }
            return MarkdownEditorController.columnName(column) + String(row)
        }
    }

    /// Set while a table cell is edited; formatting and formula buttons act on it.
    public private(set) var tableCell: TableCell?
    #if os(iOS)
    @ObservationIgnored private weak var cellField: UITextField?

    func tableCellDidBeginEditing(_ field: UITextField, row: Int, column: Int) {
        cellField = field
        tableCell = TableCell(row: row, column: column)
        refreshBlockStyle()
    }

    func tableCellDidEndEditing(_ field: UITextField) {
        guard cellField === field else { return }
        cellField = nil
        tableCell = nil
        refreshBlockStyle()
    }
    #endif

    /// A, B, … Z, AA, AB …
    nonisolated static func columnName(_ index: Int) -> String {
        var n = index + 1, name = ""
        while n > 0 {
            let r = (n - 1) % 26
            name = String(UnicodeScalar(65 + r)!) + name
            n = (n - 1) / 26
        }
        return name
    }

    // MARK: Table cell editing

    /// Inserts `text` at the cell's caret (e.g. `:` or a cell reference).
    public func insertInTableCell(_ text: String) {
        #if os(iOS)
        guard let field = cellField else { return }
        field.insertText(text)
        #endif
    }

    /// Starts or extends a formula with `FUNCTION()`, caret between the
    /// parentheses. An empty cell becomes `=FUNCTION()`; other text gets
    /// an `=` in front.
    public func insertFunctionInTableCell(_ name: String) {
        #if os(iOS)
        guard let field = cellField else { return }
        var text = field.text ?? ""
        if !text.hasPrefix("=") {
            text = "=" + text
            field.text = text
            if let end = field.position(from: field.endOfDocument, offset: 0) {
                field.selectedTextRange = field.textRange(from: end, to: end)
            }
        }
        field.insertText("\(name)()")
        if let caret = field.selectedTextRange?.start, let inside = field.position(from: caret, offset: -1) {
            field.selectedTextRange = field.textRange(from: inside, to: inside)
        }
        field.sendActions(for: .editingChanged)
        #endif
    }

    public init() {}

    // MARK: Highlights

    @ObservationIgnored private var storedHighlights: [EditorHighlight] = []
    @ObservationIgnored private var scrollObservers: [NSObjectProtocol] = []
    #if os(iOS)
    @ObservationIgnored private var offsetObservation: NSKeyValueObservation?
    @ObservationIgnored private var scrollPoller: ScrollPoller?
    #endif

    /// Colored backgrounds painted behind ranges of the text; the text itself is untouched. The editor
    /// keeps them on their text while the user types (`onHighlightsShifted`).
    public var highlights: [EditorHighlight] {
        get { textView?.highlights ?? storedHighlights }
        set {
            storedHighlights = newValue
            textView?.highlights = newValue
            highlightRevision &+= 1
        }
    }

    /// Changes whenever the highlights moved, or the editor scrolled or relaid out: read it in a SwiftUI
    /// body to re-place views (margin notes) that are aligned to `frame(ofHighlight:)`.
    public private(set) var highlightRevision = 0

    /// Typing moved the highlights; read `highlights` and re-anchor them.
    @ObservationIgnored public var onHighlightsShifted: (() -> Void)?
    /// A plain click or tap landed on a highlight (its id).
    @ObservationIgnored public var onHighlightClick: ((String) -> Void)?
    /// Items added to the menu of a text selection (right-click on the Mac, the edit menu on iOS).
    @ObservationIgnored public var selectionMenu: (() -> [EditorMenuEntry])?

    private func attachHighlights() {
        for o in scrollObservers { NotificationCenter.default.removeObserver(o) }
        scrollObservers = []
        guard let textView else { return }
        textView.highlights = storedHighlights
        textView.onHighlightsShifted = { [weak self] in
            guard let self else { return }
            self.highlightRevision &+= 1
            self.onHighlightsShifted?()
        }
        textView.onHighlightClick = { [weak self] id in self?.onHighlightClick?(id) }
        textView.selectionMenu = { [weak self] in self?.selectionMenu?() ?? [] }
        #if os(macOS)
        // The scroll view exists once the editor is in its window; try again a beat later if not yet.
        func observeScrolling() {
            guard let clip = textView.enclosingScrollView?.contentView else { return }
            clip.postsBoundsChangedNotifications = true
            scrollObservers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.highlightRevision &+= 1; self?.onScroll?() }
            })
        }
        if textView.enclosingScrollView != nil { observeScrolling() } else {
            DispatchQueue.main.async { [weak self] in if self?.textView === textView { observeScrolling() } }
        }
        #else
        offsetObservation = textView.observe(\.contentOffset) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.highlightRevision &+= 1; self?.onScroll?() }
        }
        // The observation above misses some scrolling (a drag, the deceleration after it), which left
        // margin notes where they were; looking at the offset every frame doesn't.
        scrollPoller?.stop()
        scrollPoller = ScrollPoller(textView) { [weak self] in
            self?.highlightRevision &+= 1
            self?.onScroll?()
        }
        #endif
    }

    // MARK: Reading position

    /// Called when the editor scrolled (also while it's being laid out); read `topVisibleCharacter`.
    @ObservationIgnored public var onScroll: (() -> Void)?

    /// The character (UTF-16 offset) at the top edge of what's on screen, or nil before the editor has layout.
    public var topVisibleCharacter: Int? {
        guard let textView else { return nil }
        #if os(macOS)
        guard let scrollView = textView.enclosingScrollView, let doc = scrollView.documentView else { return nil }
        let clip = scrollView.contentView.bounds
        let docPoint = CGPoint(x: clip.minX, y: clip.minY + scrollView.contentInsets.top + 2)
        var point = textView.convert(docPoint, from: doc)
        point.x = textView.textContainerOrigin.x + 24
        return min(textView.characterIndexForInsertion(at: point), (textView.string as NSString).length)
        #else
        let point = CGPoint(x: textView.textContainerInset.left + 8,
                            y: textView.contentOffset.y + textView.adjustedContentInset.top + 2)
        guard let position = textView.closestPosition(to: point) else { return nil }
        return textView.offset(from: textView.beginningOfDocument, to: position)
        #endif
    }

    /// Scrolls so the line holding `character` is at the top edge; the selection and focus stay as they are.
    public func scroll(toCharacter character: Int) {
        guard let textView else { return }
        let length = (textView.string as NSString).length
        let probe = NSRange(location: min(max(character, 0), max(length - 1, 0)), length: length > 0 ? 1 : 0)
        #if os(macOS)
        guard let scrollView = textView.enclosingScrollView,
              let rect = textView.viewRect(forCharacterRange: probe, using: textView.layoutBridge), rect != .zero else { return }
        let origin = scrollView.contentView.bounds.origin
        scrollView.contentView.scroll(to: CGPoint(x: origin.x, y: origin.y + rect.minY - scrollView.contentInsets.top))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        (scrollView as? ClampedScrollView)?.clampToInsets()
        #else
        guard let bridge = textView.layoutBridge else { return }
        let box = bridge.boundingRect(forCharacterRange: probe, in: textView.textContainer)
        guard box != .zero else { return }
        let top = box.minY + textView.textContainerInset.top - textView.adjustedContentInset.top
        let maxY = max(textView.contentSize.height - textView.bounds.height + textView.adjustedContentInset.bottom, -textView.adjustedContentInset.top)
        textView.setContentOffset(CGPoint(x: 0, y: min(max(top, -textView.adjustedContentInset.top), maxY)), animated: false)
        #endif
    }

    /// Where highlight `id` is, in the editor view's coordinates (origin top left), or nil when it
    /// isn't in the text or its layout isn't there yet. Spans every line the highlight covers.
    public func frame(ofHighlight id: String) -> CGRect? {
        guard let textView, let h = textView.highlights.first(where: { $0.id == id }) else { return nil }
        #if os(macOS)
        guard let rect = textView.viewRect(forCharacterRange: h.range, using: textView.layoutBridge), rect != .zero else { return nil }
        return rect
        #else
        guard let bridge = textView.layoutBridge else { return nil }
        // Measuring a highlight lays its text out, and doing that for notes far off screen (each frame
        // while scrolling) shifted the content size under the reader: the view jumped to the end or back.
        // So only ask about the ones within the screen's characters.
        if let top = textView.closestPosition(to: CGPoint(x: textView.textContainerInset.left + 8, y: textView.contentOffset.y)),
           let bottom = textView.closestPosition(to: CGPoint(x: textView.textContainerInset.left + 8, y: textView.contentOffset.y + textView.bounds.height)) {
            let first = textView.offset(from: textView.beginningOfDocument, to: top)
            let last = textView.offset(from: textView.beginningOfDocument, to: bottom)
            guard NSMaxRange(h.range) >= first - 200, h.range.location <= last + 200 else { return nil }
        }
        let box = bridge.boundingRect(forCharacterRange: h.range, in: textView.textContainer)
        guard box != .zero else { return nil }
        return box.offsetBy(dx: textView.textContainerInset.left - textView.bounds.minX,
                            dy: textView.textContainerInset.top - textView.bounds.minY)
        #endif
    }

    private func observeEditing() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        guard let textView else { return }
        #if os(macOS)
        let names: [(Notification.Name, Bool?)] = [
            (NSText.didBeginEditingNotification, true), (NSText.didEndEditingNotification, false),
            (NSText.didChangeNotification, nil),
            (NSTextView.didChangeSelectionNotification, nil),
        ]
        #else
        let names: [(Notification.Name, Bool?)] = [
            (UITextView.textDidBeginEditingNotification, true), (UITextView.textDidEndEditingNotification, false),
            (UITextView.textDidChangeNotification, nil),
        ]
        #endif
        for (name, editing) in names {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: textView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if let editing { self?.isEditing = editing }
                    self?.refreshBlockStyle()
                }
            })
        }
    }

    /// Re-reads the caret's block style, inline styles, and the selection (iOS
    /// posts no selection notification; the coordinator calls this when the
    /// selection changes).
    func refreshBlockStyle(tokens: [MarkdownToken]? = nil) {
        #if os(iOS)
        if let field = cellField {
            let text = field.text ?? ""
            let cellRange: NSRange
            if let range = field.selectedTextRange {
                let start = field.offset(from: field.beginningOfDocument, to: range.start)
                let end = field.offset(from: field.beginningOfDocument, to: range.end)
                cellRange = NSRange(location: start, length: max(0, end - start))
            } else {
                cellRange = NSRange(location: (text as NSString).length, length: 0)
            }
            let inlineStyles = MarkdownFormatting.inlineStyles(for: cellRange, inInlineText: text)
            if inlineStyles != currentInlineStyles { currentInlineStyles = inlineStyles }
            if currentBlockStyle != .body { currentBlockStyle = .body }
            return
        }
        #endif
        guard let textView, let range = selectedRange else { return }
        if range != selection { selection = range }
        let text = textView.string
        let style = MarkdownFormatting.blockStyle(at: range.location, in: text)
        if style != currentBlockStyle { currentBlockStyle = style }
        let inlineStyles = MarkdownFormatting.inlineStyles(for: range, in: text) {
            #if os(macOS)
            tokens ?? (textView.delegate as? NativeTextViewCoordinator)?.parsedDocument(for: text).tokens
            #else
            tokens ?? (textView.delegate as? MarkdownUICoordinator)?.tokens(for: text, in: textView)
            #endif
        }
        if inlineStyles != currentInlineStyles { currentInlineStyles = inlineStyles }
    }

    // MARK: Formatting

    /// Bold, italic, strikethrough or inline code around the selection (toggles).
    public func toggle(_ style: MarkdownFormatting.InlineStyle) {
        #if os(iOS)
        if let field = cellField, let range = field.selectedTextRange {
            let text = field.text ?? ""
            let start = field.offset(from: field.beginningOfDocument, to: range.start)
            let end = field.offset(from: field.beginningOfDocument, to: range.end)
            let edit = MarkdownFormatting.toggle(style, in: text, selection: NSRange(location: start, length: end - start))
            field.text = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
            if let a = field.position(from: field.beginningOfDocument, offset: edit.selection.location),
               let b = field.position(from: a, offset: edit.selection.length) {
                field.selectedTextRange = field.textRange(from: a, to: b)
            }
            field.sendActions(for: .editingChanged)
            return
        }
        #endif
        perform("Format") { MarkdownFormatting.toggle(style, in: $0, selection: $1) }
    }

    /// Makes the selected lines body text, a heading, a list or a quote
    /// (applying the style they already all have turns them back into body text).
    public func setBlockStyle(_ style: MarkdownFormatting.BlockStyle) {
        perform("Format") { MarkdownFormatting.setBlock(style, in: $0, selection: $1) }
    }

    /// Mark as checked, check / uncheck all, move checked to the bottom, delete checked.
    public func checklist(_ action: MarkdownFormatting.ChecklistAction) {
        guard let textView, let selection = selectedRange,
              let edit = MarkdownFormatting.checklist(action, in: textView.string, selection: selection) else { return }
        textView.insertMarkdown(edit.replacement, replacing: edit.range, actionName: "Checklist")
        let length = (textView.string as NSString).length
        textView.setSelectedRange(NSRange(location: min(edit.selection.location, length), length: 0))
        refreshBlockStyle()
    }

    public func indent() { perform("Indent") { MarkdownFormatting.indent(true, in: $0, selection: $1) } }
    public func outdent() { perform("Outdent") { MarkdownFormatting.indent(false, in: $0, selection: $1) } }

    /// Inserts an empty table and puts the caret in its first cell.
    public func insertTable(columns: Int = 2, rows: Int = 2) {
        perform("Insert Table") { MarkdownFormatting.insertTable(columns: columns, rows: rows, in: $0, selection: $1) }
    }

    private func perform(_ actionName: String, _ makeEdit: (String, NSRange) -> MarkdownFormattingEdit) {
        guard let textView, let selection = selectedRange else { return }
        let edit = makeEdit(textView.string, selection)
        textView.insertMarkdown(edit.replacement, replacing: edit.range, actionName: actionName)
        let length = (textView.string as NSString).length
        let start = min(edit.selection.location, length)
        textView.setSelectedRange(NSRange(location: start, length: min(edit.selection.length, length - start)))
        refreshBlockStyle()
    }

    /// Shows the find bar (with replace when `replacing`), seeded with the selection.
    public func showFind(replacing: Bool = false) {
        guard let textView else { return }
        #if os(macOS)
        textView.window?.makeFirstResponder(textView)
        let item = NSMenuItem()
        item.tag = Int((replacing ? NSTextFinder.Action.showReplaceInterface : NSTextFinder.Action.showFindInterface).rawValue)
        textView.performTextFinderAction(item)
        #else
        textView.findInteraction?.presentFindNavigator(showingReplace: replacing)
        #endif
    }

    /// Hides the keyboard (iOS) / gives up focus.
    public func endEditing() {
        #if os(macOS)
        textView?.window?.makeFirstResponder(nil)
        #else
        cellField?.resignFirstResponder()
        textView?.resignFirstResponder()
        #endif
    }

    /// The editor's text right now (the model's binding can lag a keystroke behind).
    public var text: String? { textView?.string }

    /// True once the editor's view exists.
    public var isAttached: Bool { textView != nil }

    /// The current selection (UTF-16 range in the markdown source).
    public var selectedRange: NSRange? {
        #if os(macOS)
        textView?.selectedRange()
        #else
        textView?.selectedRange
        #endif
    }

    /// Replaces the selection with `text` (raw markdown) as one undoable
    /// edit and puts the caret after it.
    public func insertText(_ text: String, actionName: String = "Insert") {
        guard let textView else { return }
        #if os(macOS)
        let selection = textView.selectedRange()
        #else
        let selection = textView.selectedRange
        #endif
        textView.insertMarkdown(text, replacing: selection, actionName: actionName)
    }

    /// Replaces `range` (UTF-16, clamped) with `text` (raw markdown) as one
    /// undoable edit and puts the caret after it, e.g. to turn typed
    /// `[[query` into a link.
    public func replace(_ range: NSRange, with text: String, actionName: String = "Insert") {
        textView?.insertMarkdown(text, replacing: range, actionName: actionName)
    }

    /// The caret's rectangle in the editor view's coordinates (origin at its
    /// top left, as SwiftUI lays it out), e.g. to anchor a popover there.
    public var caretRect: CGRect? {
        guard let textView, let range = selectedRange else { return nil }
        #if os(macOS)
        // The character before the caret: an empty range has no segment to
        // measure. (Layout, not `firstRect`, which wakes the input method.)
        let probe = range.location > 0 ? NSRange(location: range.location - 1, length: 1) : NSRange(location: 0, length: 0)
        guard let rect = textView.viewRect(forCharacterRange: probe, using: textView.layoutBridge), rect != .zero else { return nil }
        return CGRect(x: probe.length > 0 ? rect.maxX : rect.minX, y: rect.minY, width: 1, height: rect.height)
        #else
        guard let position = textView.position(from: textView.beginningOfDocument, offset: range.location) else { return nil }
        let rect = textView.caretRect(for: position)
        guard !rect.isNull, !rect.isInfinite else { return nil }
        // A UITextView scrolls by moving its bounds; the frame is what's on screen.
        return rect.offsetBy(dx: -textView.bounds.minX, dy: -textView.bounds.minY)
        #endif
    }

    /// Selects `range` (UTF-16, clamped) and scrolls it into view, e.g. to
    /// jump to a heading from an outline.
    public func reveal(_ range: NSRange) {
        guard let textView else { return }
        let length = (textView.string as NSString).length
        let start = min(max(range.location, 0), length)
        let clamped = NSRange(location: start, length: min(range.length, length - start))
        textView.setSelectedRange(clamped)
        textView.scrollRangeToVisible(clamped)
        focus()
    }

    // MARK: Image and link attributes

    /// The image, link or bare URL at the selection's start, e.g. to enable
    /// and check "Image Size" / "Show as Preview Card" menu items.
    public var attributeTarget: MarkdownAttributeTarget? {
        guard let textView else { return nil }
        #if os(macOS)
        let location = textView.selectedRange().location
        #else
        let location = textView.selectedRange.location
        #endif
        return MarkdownAttributeEditing.target(at: location, in: textView.string)
    }

    /// Sets the size of the image at the selection (`nil` = original size).
    /// Returns false when there's no image there or nothing changed.
    @discardableResult
    public func setImageSize(_ size: MarkdownAttributes.Size?) -> Bool {
        apply(.size(size), kinds: [.image])
    }

    /// Sets the size of the preview card at the selection (`.icon` shows the
    /// link with its site icon instead).
    @discardableResult
    public func setLinkCardSize(_ size: MarkdownAttributes.Size?) -> Bool {
        guard attributeTarget?.isPreview == true else { return false }
        return apply(.size(size), kinds: [.link])
    }

    /// Aligns the image or preview card at the selection (`nil` = left).
    @discardableResult
    public func setAlignment(_ alignment: MarkdownAttributes.Alignment?) -> Bool {
        apply(.align(alignment), kinds: [.image, .link])
    }

    /// Shows the link (or bare URL) at the selection as a preview card, or
    /// back as a plain link.
    @discardableResult
    public func setLinkPreview(_ on: Bool) -> Bool {
        apply(.preview(on), kinds: [.link, .bareURL])
    }

    private func apply(_ action: MarkerAction, kinds: Set<MarkdownAttributeTarget.Kind>) -> Bool {
        guard let textView else { return false }
        #if os(macOS)
        let location = textView.selectedRange().location
        #else
        let location = textView.selectedRange.location
        #endif
        return textView.applyMarkerAction(action, at: location, kinds: kinds)
    }

    /// Makes the editor first responder.
    public func focus() {
        #if os(macOS)
        textView?.window?.makeFirstResponder(textView)
        #else
        textView?.becomeFirstResponder()
        #endif
    }
}

#if os(iOS)
/// Calls `changed` on the frame after a text view's content offset or size changed.
@MainActor
private final class ScrollPoller: NSObject {
    private weak var view: UIScrollView?
    private var link: CADisplayLink?
    private var last = CGPoint.zero
    private let changed: () -> Void

    init(_ view: UIScrollView, changed: @escaping () -> Void) {
        self.view = view
        self.changed = changed
        super.init()
        last = view.contentOffset
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() { link?.invalidate(); link = nil }

    @objc private func tick() {
        guard let view else { stop(); return }
        guard view.window != nil, view.contentOffset != last else { return }
        last = view.contentOffset
        changed()
    }
}
#endif
