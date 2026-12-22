#if os(macOS)
    import AppKit

    typealias PlatformTableGridView = TableGridView
#else
    import UIKit

    typealias PlatformTableGridView = TableGridUIView
#endif

/// The table a grid wants written. It stays here while the pipe decides, since
/// document contents never enter the pipe.
struct StagedTableEdit {
    let actionName: String
    let table: MarkdownTable
}

/// Grid sessions belong to the mounted editor, including when it has no
/// toolbar or the caller replaces its controller while a field is focused.
@MainActor
extension PlatformEditorTextView {
    /// The active cell's field. While focus moves between tables, the one left behind is still open too.
    var editingCellField: PlatformCellField? {
        session.table.active.flatMap { grid(at: $0.tableLocation)?.field }
    }

    func grid(at location: Int) -> PlatformTableGridView? {
        grids.first { $0.info.sourceRange.location == location }
    }

    func sendTable(_ intent: TableIntent) {
        mdEditTracker?.runtime.send(intent)
    }

    func perform(_ write: TableWrite) {
        switch write {
        case let .closeCell(location):
            grid(at: location)?.closeField()
        case let .editCell(cell):
            guard let grid = grid(at: cell.tableLocation) else {
                sendTable(.blurCell(location: cell.tableLocation))
                return
            }
            grid.openField(column: cell.column, row: cell.row)
        case let .leaveTable(below, location):
            if let range = writeStagedEdit(at: location) { exitTable(below: below, range: range) }
            sendTable(.left)
        case .releaseKeyboard:
            #if !os(macOS)
                keyboardKeeper.resignFirstResponder()
            #endif
        case let .revealTable(location, source):
            _ = writeStagedEdit(at: location)
            mdEditTracker?.revealTableSource(at: source, in: self)
            sendTable(.left)
        case let .writeTable(holdsKeyboard, location):
            let range = writeStagedEdit(at: location, holdsKeyboard: holdsKeyboard)
            guard let tracker = mdEditTracker else { return }
            sendTable(.written(location: range?.location, revision: tracker.storageGeneration(of: self)))
        }
    }

    /// Tells the pipe which grids are on screen, so a pending hop can land.
    func reportRenderedTables() {
        guard let tracker = mdEditTracker else { return }
        sendTable(.rendered(grids.map(\.shape), revision: tracker.storageGeneration(of: self)))
    }

    /// Coalesces overlay updates to one per view update, after layout settles.
    func scheduleTableOverlayUpdate() {
        guard let tracker = mdEditTracker else { return performTableOverlayUpdate() }
        tracker.runtime.present(PresentationWork(tables: true))
    }

    /// Closes the grid's field and returns where its table is now, once any staged edit is in.
    private func writeStagedEdit(at location: Int, holdsKeyboard: Bool = false) -> NSRange? {
        guard let grid = grid(at: location) else { return nil }
        let edit = grid.stagedEdit
        grid.stagedEdit = nil
        grid.closeField(holdsKeyboard: holdsKeyboard)
        guard var range = tableSourceRange(for: grid) else { return nil }
        guard let edit else { return range }
        replaceTable(actionName: edit.actionName, at: range, with: edit.table)
        range.length = edit.table.markdown().utf16.count
        return range
    }
}

@MainActor
extension PlatformTableGridView {
    var shape: TableShape {
        TableShape(columns: info.table.columnCount, location: info.sourceRange.location, rows: info.table.rowCount)
    }

    /// Starts editing a cell, clamped to the table.
    func beginEditing(column: Int, row: Int) {
        textView?.sendTable(.focusCell(focus(
            column: min(column, shape.columns - 1), row: min(row, shape.rows - 1),
        )))
    }

    /// Commits the edited cell, or `table` when a command replaces it, and continues at `next`.
    func commit(
        actionName: String = "Edit Table", table: MarkdownTable? = nil, to next: (row: Int, column: Int)?,
    ) {
        guard let writes = stage(actionName: actionName, table: table ?? tableWithFieldValue()) else { return }
        textView?.sendTable(.commitCell(
            location: shape.location, next: next.map { focus(column: $0.column, row: $0.row) }, writes: writes,
        ))
    }

    func leaveTable(below: Bool, commits: Bool) {
        guard stage(actionName: "Edit Table", table: commits ? tableWithFieldValue() : info.table) != nil
        else { return }
        textView?.sendTable(.leaveTable(below: below, location: shape.location))
    }

    func reconcile(replacing previous: TableRenderInfo) {
        textView?.sendTable(.reconcile(
            shape, from: previous.sourceRange.location, replaced: info.table != previous.table,
        ))
    }

    func revealSource() {
        guard stage(actionName: "Edit Table", table: tableWithFieldValue()) != nil,
              let source = textView?.tableSourceRange(for: self) else { return }
        textView?.sendTable(.revealTable(location: shape.location, source: source.location))
    }

    /// Writes a changed cell from a grid that is about to go. The rebuild that removes
    /// it restyles the document, and by the pipe's next turn there is no grid to ask.
    func writeFieldBeforeRemoval() {
        let table = tableWithFieldValue()
        guard table != info.table, let textView, let range = textView.tableSourceRange(for: self) else { return }
        #if os(macOS)
            textView.breakUndoCoalescing()
            defer { textView.breakUndoCoalescing() }
        #endif
        guard textView.mdReplace(range, with: table.markdown()) else { return }
        textView.undoManager?.setActionName(EngineStrings.localized("Edit Table"))
        #if !os(macOS)
            // AppKit reports the edit itself.
            textView.mdEditTracker?.syncNative(deferred: true, in: textView)
        #endif
    }

    private func focus(column: Int, row: Int) -> TableCellFocus {
        TableCellFocus(column: max(column, 0), row: max(row, 0), tableLocation: shape.location)
    }

    /// Whether `table` differs from the rendered one, or nil (and a closed field)
    /// if the document no longer holds the table this grid shows.
    private func stage(actionName: String, table: MarkdownTable) -> Bool? {
        guard textView?.tableSourceRange(for: self) != nil else {
            textView?.sendTable(.blurCell(location: shape.location))
            return nil
        }
        stagedEdit = table == info.table ? nil : StagedTableEdit(actionName: actionName, table: table)
        return stagedEdit != nil
    }
}
