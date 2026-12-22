#if os(iOS) || os(visionOS)
//
//  TableGridUIView.swift
//  MarkdownEngine
//
//  UIKit counterpart of `TableGridView`: draws a rendered table and edits
//  one cell at a time in an inline text field showing the cell's raw inline
//  markdown. Tap a cell to edit it; long-press for row / column / alignment
//  commands. Hardware-keyboard Tab, Shift-Tab, arrows, and Esc behave as on
//  macOS (see `TableGridNavigation`); the software keyboard's Return key
//  moves down a row.
//
//  While a cell is edited, the markers of `TableGridMarkers` show: the
//  handles of its column and row open their menus, the bars below / right
//  add a row / column, and dragging a column border near the edited
//  column sets its width (`{cols="…"}` after the table).
//
//

import UIKit

/// Horizontal scroller hosting a table grid; one per rendered table.
final class TableOverlayUIView: UIScrollView {
    var anchorRange: NSRange
    let gridView: TableGridUIView
    var sourceID: Int
    var tableLocation: Int { gridView.info.sourceRange.location }

    init(anchorRange: NSRange, info: TableRenderInfo, sourceID: Int, textView: MarkdownUITextView) {
        self.anchorRange = anchorRange
        self.sourceID = sourceID
        gridView = TableGridUIView(info: info, textView: textView)
        super.init(frame: .zero)
        addSubview(gridView)
        contentSize = info.layout.size
        showsVerticalScrollIndicator = false
        alwaysBounceVertical = false
        // Let vertical drags fall through to the document scroll.
        isDirectionalLockEnabled = true
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The table scrolls sideways only, and only when it is wider than its column. Otherwise this nested
    /// scroll view's pan would start on a vertical swipe (or on a table that fits) and swallow it,
    /// so the note underneath couldn't be scrolled by swiping on a table.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === panGestureRecognizer else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
        let velocity = panGestureRecognizer.velocity(in: self)
        return contentSize.width > bounds.width + 0.5 && abs(velocity.x) > abs(velocity.y)
    }

    func update(info: TableRenderInfo) {
        guard gridView.info !== info else { return }
        gridView.update(info: info)
        contentSize = info.layout.size
    }
}

final class TableGridUIView: UIView, UITextFieldDelegate, UIContextMenuInteractionDelegate, UIGestureRecognizerDelegate {

    private(set) var editingCell: (row: Int, column: Int)?
    private(set) var field: TableCellTextField?
    private(set) var info: TableRenderInfo
    weak var textView: MarkdownUITextView?

    /// Menu buttons over the edited cell's column and row handles.
    private var handleButtons: [UIButton] = []
    private var isFinishingEdit = false
    /// A column border being dragged: the column left of it and the new right edge.
    private var resizing: (column: Int, edge: CGFloat)?
    private var suppressEndEditingCallback = false

    init(info: TableRenderInfo, textView: MarkdownUITextView) {
        self.info = info
        self.textView = textView
        super.init(frame: CGRect(origin: .zero, size: info.layout.size))
        backgroundColor = .clear
        contentMode = .redraw
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap(_:))))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        addGestureRecognizer(pan)
        addInteraction(UIContextMenuInteraction(delegate: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(info: TableRenderInfo) {
        self.info = info
        frame.size = info.layout.size
        if let editingCell {
            if editingCell.row < info.table.rowCount && editingCell.column < info.table.columnCount {
                positionField(for: editingCell)
            } else {
                prepareForRemoval(commitPendingEdit: false)
                textView?.editorController?.clearTableCellState(deferred: true)
            }
        }
        updateHandleButtons()
        setNeedsDisplay()
    }

    // MARK: Markers

    private var visibleMarkers: [TableGridMarker] {
        guard resizing == nil, let editingCell else { return [] }
        return info.layout.visibleMarkers(pointer: nil, editing: editingCell)
    }

    /// Invisible menu buttons (enlarged for touch) over the edited cell's handles.
    private func updateHandleButtons() {
        handleButtons.forEach { $0.removeFromSuperview() }
        handleButtons = []
        guard let cell = editingCell, cell.row < info.table.rowCount, cell.column < info.table.columnCount else { return }
        let items: [(TableGridMarker, [[TableGridCommand]], String)] = [
            (.columnHandle(cell.column), info.table.columnCommands(cell.column), "Column"),
            (.rowHandle(cell.row), info.table.rowCommands(cell.row), "Row"),
        ]
        for (marker, groups, label) in items {
            let button = UIButton(type: .custom)
            button.frame = info.layout.rect(for: marker).insetBy(dx: -12, dy: -12)
            button.menu = menu(for: groups)
            button.showsMenuAsPrimaryAction = true
            button.accessibilityLabel = EngineStrings.localized("\(label) Options")
            addSubview(button)
            handleButtons.append(button)
        }
    }

    private func menu(for groups: [[TableGridCommand]]) -> UIMenu {
        UIMenu(children: groups.map { group in
            UIMenu(options: .displayInline, children: group.map { command in
                UIAction(
                    title: EngineStrings.localized(command.title),
                    image: MenuIcons.image(for: command.title),
                    attributes: command.isEnabled ? [] : .disabled,
                    state: command.isChecked ? .on : .off
                ) { [weak self] _ in self?.run(command) }
            })
        })
    }

    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        // UIKit also asks the view under the finger about recognizers attached to its ancestors (the table's
        // scroll view, the note's text view). Vetoing those made every swipe that began on a table fail:
        // the table couldn't be scrolled sideways and the note couldn't be scrolled by swiping on it.
        guard gesture.view === self, gesture is UIPanGestureRecognizer else { return true }
        // Only a mostly-horizontal drag that starts on a column border, while editing.
        guard editingCell != nil, textView?.isEditable ?? false,
              info.layout.columnBorder(near: gesture.location(in: self), tolerance: 10) != nil,
              let pan = gesture as? UIPanGestureRecognizer else { return false }
        let v = pan.velocity(in: self)
        return abs(v.x) > abs(v.y)
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        let layout = info.layout
        switch pan.state {
        case .began:
            guard let border = layout.columnBorder(near: pan.location(in: self), tolerance: 10) else { return }
            resizing = (border - 1, layout.columnLeft[border])
        case .changed:
            guard let r = resizing else { return }
            let minEdge = layout.columnLeft[r.column] + TableGridLayout.minColumnWidth
            resizing = (r.column, max(minEdge, pan.location(in: self).x))
        case .ended:
            guard let r = resizing else { return }
            resizing = nil
            let width = r.edge - layout.columnLeft[r.column]
            if abs(width - layout.columnWidth(r.column)) >= 1 {
                var table = tableWithFieldValue()
                table.setColumnWidth(r.column, to: width, availableWidth: info.availableWidth)
                commitAndMove(actionName: "Resize Column", table: table, to: editingCell)
            }
        default:
            resizing = nil
        }
        setNeedsDisplay()
    }

    // MARK: Drawing

    override func draw(_ rect: CGRect) {
        info.image.draw(in: bounds)
        guard let cell = editingCell, let textView else { return }
        // Blank the rendered text under the field, keeping the header tint;
        // a field grown past its cell gets the ring around its full width.
        var content = info.layout.cellRect(row: cell.row, column: cell.column)
        if let field { content = content.union(CGRect(x: field.frame.minX, y: content.minY, width: field.frame.width, height: content.height)) }
        (textView.configuration.theme.background ?? .systemBackground).setFill()
        UIRectFill(content)
        if cell.row == 0 {
            textView.configuration.theme.tableHeaderFill.setFill()
            UIRectFillUsingBlendMode(content, .normal)
        }
        tintColor.setStroke()
        let ring = UIBezierPath(rect: content.insetBy(dx: 1, dy: 1))
        ring.lineWidth = 2
        ring.stroke()
        let accent = textView.configuration.theme.link
        if let resizing {
            accent.setFill()
            UIRectFill(CGRect(x: resizing.edge - 1, y: info.layout.tableRect.minY, width: 2, height: info.layout.tableRect.height))
        } else {
            info.layout.drawMarkers(visibleMarkers, highlighted: nil, accent: accent, muted: textView.configuration.theme.mutedText)
        }
    }

    // MARK: Editing

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: self)
        if let marker = info.layout.marker(at: point, among: visibleMarkers),
           let result = info.layout.apply(marker, to: tableWithFieldValue()) {
            commitAndMove(actionName: result.actionName, table: result.table, to: result.focus)
            return
        }
        guard let cell = info.layout.cell(at: point) else { return }
        if let editingCell, editingCell == cell { return }
        commitAndMove(to: cell)
    }

    func beginEditing(column: Int, row: Int) {
        let table = info.table
        let cell = (row: min(max(row, 0), table.rowCount - 1), column: min(max(column, 0), table.columnCount - 1))
        guard let textView else {
            teardownField(commitPendingEdit: false, notifyController: true)
            return
        }
        textView.editorController?.beginTableCellTransition()
        teardownField(commitPendingEdit: false, notifyController: true)

        let field = TableCellTextField()
        field.text = Self.editableText(table[cell.row, cell.column])
        field.delegate = self
        field.grid = self
        let baseFont = textView.baseFont
        field.font = cell.row == 0
            ? (PlatformFont.md(descriptor: baseFont.fontDescriptor, traits: .bold, size: baseFont.pointSize) ?? baseFont)
            : baseFont
        field.textColor = textView.configuration.theme.bodyText
        field.textAlignment = MarkdownStyler.tableTextAlignment(table.alignments[cell.column])
        field.borderStyle = .none
        // Opaque: a grown field covers neighbouring cells.
        field.backgroundColor = cell.row == 0 ? Self.headerBackground(textView.configuration.theme) : (textView.configuration.theme.background ?? .systemBackground)
        field.addTarget(self, action: #selector(fieldTextChanged), for: .editingChanged)
        field.returnKeyType = .next
        field.autocorrectionType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        addSubview(field)
        self.field = field
        editingCell = cell
        positionField(for: cell)
        updateHandleButtons()
        setNeedsDisplay()
        let accepted = field.becomeFirstResponder()
        guard accepted else {
            teardownField(commitPendingEdit: false, notifyController: true)
            if textView.keyboardKeeper.isFirstResponder {
                textView.keyboardKeeper.resignFirstResponder()
            }
            textView.editorController?.endTableCellTransition()
            return
        }
        (superview as? UIScrollView)?.scrollRectToVisible(info.layout.cellRect(row: cell.row, column: cell.column), animated: true)
        textView.editorController?.tableCellDidBeginEditing(field, column: cell.column, row: cell.row)
    }

    /// A formula cell is edited as `=SUM(A1:A2)`; it's stored back as
    /// `[?](#SUM(A1:A2))` on commit. Cells with more than the formula link stay raw.
    static func editableText(_ source: String) -> String {
        guard let formula = MarkdownFormulas.formula(inCell: source),
              MarkdownFormulas.cellSource(fromTyped: "=" + formula) == source.trimmingCharacters(in: .whitespaces)
        else { return source }
        return "=" + formula
    }

    private func positionField(for cell: (row: Int, column: Int)) {
        guard let field else { return }
        let textWidth = (field.text as NSString? ?? "").size(withAttributes: [.font: field.font as Any]).width + 4
        field.frame = info.layout.editorFrame(
            row: cell.row, column: cell.column, textWidth: textWidth,
            alignment: info.table.alignments[cell.column]
        )
    }

    @objc private func fieldTextChanged() {
        if let editingCell { positionField(for: editingCell) }
        setNeedsDisplay()
        textView?.editorController?.refreshBlockStyle()
    }

    /// The header fill composited over the page background (the field is opaque).
    private static func headerBackground(_ theme: MarkdownEditorTheme) -> UIColor {
        UIColor { traits in
            let base = (theme.background ?? .systemBackground).resolvedColor(with: traits)
            let tint = theme.tableHeaderFill.resolvedColor(with: traits)
            var (r1, g1, b1, a1, r2, g2, b2, a2) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
            base.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
            tint.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
            let t = a2
            return UIColor(red: r1 + (r2 - r1) * t, green: g1 + (g2 - g1) * t, blue: b1 + (b2 - b1) * t, alpha: 1)
        }
    }

    func prepareForRemoval(commitPendingEdit: Bool = false) {
        teardownField(commitPendingEdit: commitPendingEdit, notifyController: false)
    }

    private func teardownField(
        commitPendingEdit: Bool,
        notifyController: Bool
    ) {
        guard let field else { return }
        var committedMarkdown: String?
        if commitPendingEdit, let textView {
            let table = tableWithFieldValue()
            if table != info.table, let range = textView.tableSourceRange(for: self) {
                textView.mdReplace(range, with: table.markdown())
                textView.undoManager?.setActionName(EngineStrings.localized("Edit Table"))
                committedMarkdown = textView.string
            }
        }
        isFinishingEdit = true
        suppressEndEditingCallback = !notifyController
        field.resignFirstResponder()
        field.removeFromSuperview()
        suppressEndEditingCallback = false
        isFinishingEdit = false
        self.field = nil
        editingCell = nil
        updateHandleButtons()
        setNeedsDisplay()
        if let committedMarkdown, let textView {
            textView.markdownCoordinator?.scheduleBindingPublish(committedMarkdown, for: textView)
        }
    }

    private func tableWithFieldValue() -> MarkdownTable {
        var table = info.table
        // A typed `=SUM(A1:A2)` becomes the formula link `[?](#SUM(A1:A2))`.
        if let field, let cell = editingCell { table[cell.row, cell.column] = MarkdownFormulas.cellSource(fromTyped: field.text ?? "") }
        return table
    }

    @discardableResult
    private func commitAndMove(
        actionName: String = "Edit Table",
        table override: MarkdownTable? = nil,
        to next: (row: Int, column: Int)?
    ) -> Int? {
        guard let textView, let range = textView.tableSourceRange(for: self) else {
            teardownField(commitPendingEdit: false, notifyController: true)
            textView?.editorController?.endTableCellTransition()
            return nil
        }
        let table = override ?? tableWithFieldValue()
        // Keep the keyboard up while hopping between cells (the next field
        // may only appear after the table re-renders).
        if next != nil {
            textView.editorController?.beginTableCellTransition()
            // The field resigns to the keeper; that is not a user "done editing".
            isFinishingEdit = true
            textView.holdKeyboard()
            isFinishingEdit = false
        }
        teardownField(commitPendingEdit: false, notifyController: true)
        if table != info.table {
            textView.replaceTable(actionName: actionName, at: range, focus: next, with: table)
            if textView.pendingTableFocus == nil {
                textView.editorController?.endTableCellTransition()
            }
        } else if let next {
            beginEditing(column: next.column, row: next.row)
        } else {
            textView.editorController?.endTableCellTransition()
        }
        return range.location
    }

    private func leaveTable(below: Bool, commit: Bool) {
        let table = commit ? tableWithFieldValue() : info.table
        textView?.editorController?.beginTableCellTransition()
        defer { textView?.editorController?.endTableCellTransition() }
        teardownField(commitPendingEdit: false, notifyController: true)
        guard let textView, var range = textView.tableSourceRange(for: self) else { return }
        if table != info.table {
            textView.replaceTable(actionName: "Edit Table", at: range, focus: nil, with: table)
            range.length = table.markdown().utf16.count
        }
        textView.exitTable(below: below, range: range)
    }

    /// Hardware-keyboard and Return-key moves.
    fileprivate func perform(_ move: TableGridMove) {
        guard let cell = editingCell else { return }
        switch tableWithFieldValue().outcome(of: move, fromRow: cell.row, column: cell.column) {
        case .exit(_, let below):
            leaveTable(below: below, commit: true)
        case .focus(let table, let row, let column, let actionName):
            commitAndMove(actionName: actionName, table: table, to: (row, column))
        case .stay:
            break
        }
    }

    fileprivate func cancelEditing() {
        leaveTable(below: true, commit: false)
    }

    // MARK: UITextFieldDelegate

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        perform(.newline)
        return false
    }

    func textFieldDidChangeSelection(_ textField: UITextField) {
        textView?.editorController?.refreshBlockStyle()
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        if !suppressEndEditingCallback {
            textView?.editorController?.tableCellDidEndEditing(textField)
        }
        guard !isFinishingEdit, field === textField else { return }
        commitAndMove(to: nil)
    }

    // MARK: Context menu

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let cell = info.layout.cell(at: location) else { return nil }
        let groups = info.table.contextCommands(row: cell.row, column: cell.column)
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.menu(for: groups)
        }
    }

    private func run(_ command: TableGridCommand) {
        switch command.action {
        case .edit(let edit):
            var table = tableWithFieldValue()
            let focus = edit(&table)
            commitAndMove(actionName: command.title, table: table, to: focus)
        case .revealSource:
            guard let location = commitAndMove(to: nil), let textView else { return }
            textView.markdownCoordinator?.revealTableSource(at: location, in: textView)
        }
    }
}

/// Single-line cell editor with hardware-keyboard grid navigation.
final class TableCellTextField: UITextField {
    weak var grid: TableGridUIView?

    override var keyCommands: [UIKeyCommand]? {
        let commands = [
            UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(nextCell)),
            UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(previousCell)),
            UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(cellAbove)),
            UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(cellBelow)),
            UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancel)),
        ]
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return commands
    }

    @objc private func nextCell() { grid?.perform(.next) }
    @objc private func previousCell() { grid?.perform(.previous) }
    @objc private func cellAbove() { grid?.perform(.up) }
    @objc private func cellBelow() { grid?.perform(.down) }
    @objc private func cancel() { grid?.cancelEditing() }
}
#endif
