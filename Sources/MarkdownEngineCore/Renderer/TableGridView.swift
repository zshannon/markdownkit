#if os(macOS)
//
    //  TableGridView.swift
    //  MarkdownEngine
//
    //  WYSIWYG table editing. Draws the rendered table and edits one cell at a
    //  time in an inline field that shows the cell's raw inline markdown
    //  (the same raw-while-editing blend as the rest of the editor). Committing
    //  a cell, or any structural change from the context menu, rewrites the
    //  table's source as a single undoable edit via `NativeTextView.replaceTable`.
//
    //  Markers (see `TableGridMarkers`) appear with the pointer: handles above
    //  columns and left of rows open their menus, "+" buttons on the borders
    //  insert there, and the bars below and right add a row / column. Dragging
    //  a column border sets that column's width (`{cols="…"}` after the
    //  table); double-clicking it fits the column to its content again.
//
    //  Keys while editing a cell:
//    Tab / Shift-Tab   next / previous cell (Tab past the last cell adds a row)
//    Return            cell below (adds a row from the last row)
//    Up / Down         cell above / below; leaves the table at its edges
//    Esc               discard the cell's changes and leave the table
//

    import AppKit

    final class TableGridView: NSView, NSTextFieldDelegate, NSViewToolTipOwner {
        private(set) var editingCell: (row: Int, column: Int)?
        private(set) var field: TableCellField?
        private(set) var info: TableRenderInfo
        var stagedEdit: StagedTableEdit?
        weak var textView: NativeTextView?

        private var hoverTracking: NSTrackingArea?
        /// Pointer position while it's over the grid (drives the markers).
        private var pointer: CGPoint?
        /// A column border being dragged: the column left of it and the new right edge.
        private var resizing: (column: Int, edge: CGFloat)?

        init(info: TableRenderInfo, textView: NativeTextView) {
            self.info = info
            self.textView = textView
            super.init(frame: CGRect(origin: .zero, size: info.layout.size))
            updateFormulaToolTips()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError("init(coder:) not supported") }

        override var isFlipped: Bool { true }

        func update(info: TableRenderInfo) {
            let previous = self.info
            self.info = info
            setFrameSize(info.layout.size)
            updateFormulaToolTips()
            window?.invalidateCursorRects(for: self)
            if editingCell != nil { reconcile(replacing: previous) }
            if let editingCell, editingCell.row < info.table.rowCount, editingCell.column < info.table.columnCount {
                positionField(for: editingCell)
            }
            needsDisplay = true
        }

        // MARK: Formula tooltips

        /// Hovering a computed cell shows its formula.
        private func updateFormulaToolTips() {
            removeAllToolTips()
            for (row, columns) in info.formulas.enumerated() {
                for (column, formula) in columns.enumerated() where formula != nil {
                    addToolTip(info.layout.cellRect(row: row, column: column), owner: self, userData: nil)
                }
            }
        }

        func view(_: NSView, stringForToolTip _: NSView.ToolTipTag, point: NSPoint,
                  userData _: UnsafeMutableRawPointer?) -> String
        {
            for (row, columns) in info.formulas.enumerated() {
                for (column, formula) in columns.enumerated() {
                    if let formula,
                       info.layout.cellRect(row: row, column: column).contains(point) { return "=" + formula }
                }
            }
            return ""
        }

        // MARK: Drawing

        override func draw(_: NSRect) {
            info.image.draw(
                in: bounds,
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: nil,
            )
            if let cell = editingCell {
                NSColor.controlAccentColor.setStroke()
                // A field grown past its cell gets the ring around its full width.
                var box = info.layout.cellRect(row: cell.row, column: cell.column)
                if let field { box = box.union(CGRect(
                    x: field.frame.minX,
                    y: box.minY,
                    width: field.frame.width,
                    height: box.height,
                )) }
                let ring = NSBezierPath(rect: box.insetBy(dx: 1, dy: 1))
                ring.lineWidth = 2
                ring.stroke()
            }
            drawMarkers()
        }

        private var visibleMarkers: [TableGridMarker] {
            guard resizing == nil, textView?.isEditable ?? false else { return [] }
            return info.layout.visibleMarkers(pointer: pointer, editing: editingCell)
        }

        private func drawMarkers() {
            let layout = info.layout
            let accent = textView?.configuration.theme.link ?? .controlAccentColor
            let muted = textView?.configuration.theme.mutedText ?? .secondaryLabelColor
            if let resizing {
                // Guide at the dragged edge.
                accent.setFill()
                NSRect(x: resizing.edge - 1, y: layout.tableRect.minY, width: 2, height: layout.tableRect.height).fill()
                return
            }
            let markers = visibleMarkers
            let hot = pointer.flatMap { layout.marker(at: $0, among: markers) }
            layout.drawMarkers(markers, highlighted: hot, accent: accent, muted: muted)
        }

        // MARK: Hover

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let hoverTracking { removeTrackingArea(hoverTracking) }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil,
            )
            addTrackingArea(area)
            hoverTracking = area
        }

        override func mouseMoved(with event: NSEvent) {
            pointer = convert(event.locationInWindow, from: nil)
            needsDisplay = true
        }

        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

        override func mouseExited(with _: NSEvent) {
            pointer = nil
            needsDisplay = true
        }

        override func resetCursorRects() {
            let layout = info.layout
            guard textView?.isEditable ?? false else { return }
            for i in 1 ... layout.columnCount {
                let x = layout.columnLeft[i] - TableGridLayout.borderWidth / 2
                addCursorRect(
                    NSRect(x: x - 3, y: layout.tableRect.minY, width: 6, height: layout.tableRect.height),
                    cursor: .resizeLeftRight,
                )
            }
        }

        // MARK: Mouse

        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            let layout = info.layout
            if let marker = layout.marker(at: point, among: visibleMarkers) {
                press(marker, at: point)
                return
            }
            if textView?.isEditable ?? false, let border = layout.columnBorder(near: point) {
                if event.clickCount == 2 {
                    var table = tableWithFieldValue()
                    table.columnWidths[border - 1] = .auto
                    commit(actionName: "Fit Column Width", table: table, to: nil)
                } else {
                    dragBorder(border, from: event)
                }
                return
            }
            guard let cell = layout.cell(at: point) else { return }
            if let editingCell, editingCell == cell { return }
            commit(to: cell)
        }

        private func press(_ marker: TableGridMarker, at _: CGPoint) {
            switch marker {
            case let .columnHandle(c):
                popUp(info.table.columnCommands(c), below: info.layout.rect(for: marker))
            case let .rowHandle(r):
                popUp(info.table.rowCommands(r), below: info.layout.rect(for: marker))
            default:
                guard let result = info.layout.apply(marker, to: tableWithFieldValue()) else { return }
                commit(actionName: result.actionName, table: result.table, to: result.focus)
            }
        }

        private func popUp(_ groups: [[TableGridCommand]], below rect: CGRect) {
            let menu = menu(for: groups)
            menu.popUp(positioning: nil, at: CGPoint(x: rect.minX, y: rect.maxY + 4), in: self)
        }

        /// Follows the drag of column border `border` (right edge of column
        /// `border - 1`) and writes the new width on release.
        private func dragBorder(_ border: Int, from _: NSEvent) {
            let column = border - 1
            let left = info.layout.columnLeft[column]
            let minEdge = left + TableGridLayout.minColumnWidth
            var edge = info.layout.columnLeft[border]
            resizing = (column, edge)
            needsDisplay = true
            window?
                .trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .infinity,
                             mode: .eventTracking)
                { next, stop in
                    guard let next else { stop.pointee = true; return }
                    edge = max(minEdge, self.convert(next.locationInWindow, from: nil).x)
                    self.resizing = (column, edge)
                    self.needsDisplay = true
                    if next.type == .leftMouseUp { stop.pointee = true }
                }
            resizing = nil
            needsDisplay = true
            let width = edge - left
            guard abs(width - info.layout.columnWidth(column)) >= 1 else { return }
            var table = tableWithFieldValue()
            table.setColumnWidth(column, to: width, availableWidth: info.availableWidth)
            commit(actionName: "Resize Column", table: table, to: nil)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let point = convert(event.locationInWindow, from: nil)
            guard let cell = info.layout.cell(at: point) else { return nil }
            return contextMenu(for: cell)
        }

        // MARK: Editing

        /// Puts the field in a cell and focuses it, reporting back only if AppKit refuses.
        func openField(column: Int, row: Int) {
            let table = info.table
            guard let textView, row < table.rowCount, column < table.columnCount else {
                // The table shrank before a queued request reached it.
                textView?.sendTable(.blurCell(location: shape.location))
                return
            }
            closeField()
            let cell = (row: row, column: column)

            let field = TableCellField(string: table[cell.row, cell.column])
            field.delegate = self
            let baseFont = textView.baseFont
            field.font = cell.row == 0
                ?
                (PlatformFont
                    .md(descriptor: baseFont.fontDescriptor, traits: .bold, size: baseFont.pointSize) ?? baseFont)
                : baseFont
            field.textColor = textView.configuration.theme.bodyText
            field.alignment = MarkdownStyler.tableTextAlignment(table.alignments[cell.column])
            let background = textView.configuration.theme.background ?? NSColor.textBackgroundColor
            field.backgroundColor = cell.row == 0
                ? background.blended(withFraction: 0.08, of: textView.configuration.theme.mutedText) ?? background
                : background
            addSubview(field)
            self.field = field
            editingCell = cell
            positionField(for: cell)
            needsDisplay = true

            guard window?.makeFirstResponder(field) == true else {
                closeField()
                textView.sendTable(.blurCell(location: shape.location))
                return
            }
            // Caret at the end, like clicking into a text cell in Numbers.
            field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
            scrollToVisible(info.layout.cellRect(row: cell.row, column: cell.column))
        }

        private func positionField(for cell: (row: Int, column: Int)) {
            guard let field else { return }
            // NSTextField insets its text ~2pt; widen so field text lines up with the rendered text.
            let textWidth = (field.stringValue as NSString).size(withAttributes: [.font: field.font as Any]).width + 8
            field.frame = info.layout.editorFrame(
                row: cell.row, column: cell.column, textWidth: textWidth,
                alignment: info.table.alignments[cell.column],
            ).insetBy(dx: -2, dy: 0)
        }

        func controlTextDidChange(_: Notification) {
            if let editingCell { positionField(for: editingCell) }
            needsDisplay = true
            textView?.editorController?.refreshBlockStyle()
        }

        func prepareForRemoval(commitPendingEdit: Bool = false) {
            if commitPendingEdit { writeFieldBeforeRemoval() }
            closeField(resignsFocus: true)
        }

        /// Removes the field, discarding its text. `holdsKeyboard` only means something to UIKit.
        func closeField(holdsKeyboard _: Bool = false, resignsFocus: Bool = false) {
            guard let field else { return }
            field.delegate = nil
            let editor = field.currentEditor()
            let firstResponder = window?.firstResponder
            field.abortEditing()
            if resignsFocus,
               let window,
               firstResponder === field || (editor != nil && firstResponder === editor),
               window.firstResponder === field || (editor != nil && window.firstResponder === editor)
            {
                window.makeFirstResponder(nil)
            }
            field.removeFromSuperview()
            self.field = nil
            editingCell = nil
            needsDisplay = true
        }

        /// The table with the field's current value applied.
        func tableWithFieldValue() -> MarkdownTable {
            var table = info.table
            if let field, let cell = editingCell {
                let raw = (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
                // A typed `=SUM(A1:A2)` becomes the formula link `[?](#SUM(A1:A2))`.
                table[cell.row, cell.column] = MarkdownFormulas.cellSource(fromTyped: raw)
            }
            return table
        }

        // MARK: NSTextFieldDelegate

        func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let cell = editingCell else { return false }
            let move: TableGridMove
            switch selector {
            case #selector(NSResponder.insertTab(_:)): move = .next
            case #selector(NSResponder.insertBacktab(_:)): move = .previous
            case #selector(NSResponder.insertNewline(_:)): move = .newline
            case #selector(NSResponder.moveUp(_:)): move = .up
            case #selector(NSResponder.moveDown(_:)): move = .down
            case #selector(NSResponder.cancelOperation(_:)):
                leaveTable(below: true, commits: false)
                return true
            default:
                return false
            }
            switch tableWithFieldValue().outcome(of: move, fromRow: cell.row, column: cell.column) {
            case let .focus(table, row, column, actionName):
                commit(actionName: actionName, table: table, to: (row, column))
            case let .exit(_, below):
                leaveTable(below: below, commits: true)
            case .stay:
                break
            }
            return true
        }

        /// Focus left the field some other way (click elsewhere): keep the edit.
        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field, notification.object as? NSTextField === field else { return }
            commit(to: nil)
        }

        // MARK: Context menu

        private func contextMenu(for cell: (row: Int, column: Int)) -> NSMenu {
            menu(for: info.table.contextCommands(row: cell.row, column: cell.column))
        }

        private func menu(for groups: [[TableGridCommand]]) -> NSMenu {
            let menu = NSMenu()
            for (index, group) in groups.enumerated() {
                if index > 0 { menu.addItem(.separator()) }
                for command in group {
                    let item = TableMenuItem(
                        title: EngineStrings.localized(command.title),
                        action: #selector(runCommand(_:)),
                        keyEquivalent: "",
                    )
                    item.image = MenuIcons.image(for: command.title)
                    item.target = self
                    item.isEnabled = command.isEnabled
                    item.state = command.isChecked ? .on : .off
                    item.command = command
                    menu.addItem(item)
                }
            }
            return menu
        }

        @objc private func runCommand(_ sender: TableMenuItem) {
            guard let command = sender.command else { return }
            switch command.action {
            case let .edit(edit):
                var table = tableWithFieldValue()
                let focus = edit(&table)
                commit(actionName: command.title, table: table, to: focus)
            case .revealSource:
                revealSource()
            }
        }
    }

    /// Single-line, borderless cell editor.
    final class TableCellField: NSTextField {
        convenience init(string: String) {
            self.init(frame: .zero)
            stringValue = string
            isBordered = false
            isBezeled = false
            drawsBackground = true
            focusRingType = .none
            lineBreakMode = .byClipping
            usesSingleLineMode = true
            cell?.wraps = false
            cell?.isScrollable = true
        }
    }

    private final class TableMenuItem: NSMenuItem {
        var command: TableGridCommand?
    }
#endif
