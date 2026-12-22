#if os(iOS) || os(visionOS)
//
//  MarkdownUITextView+Tables.swift
//  MarkdownEngine
//
//  Text-view side of the UIKit table grid: overlay reconciliation, writing
//  an edited table back (one undoable edit), restoring cell focus after the
//  re-render, and moving the caret out of a table.
//

import UIKit

extension MarkdownUITextView {

    var activeTableCellSession: (column: Int, field: UITextField, row: Int)? {
        for overlay in tableOverlays.values {
            let grid = overlay.gridView
            guard let field = grid.field, let editingCell = grid.editingCell else { continue }
            if window != nil && !field.isFirstResponder { continue }
            return (column: editingCell.column, field: field, row: editingCell.row)
        }
        return nil
    }

    var markdownCoordinator: MarkdownUICoordinator? { delegate as? MarkdownUICoordinator }

    // MARK: Overlays

    /// Coalesces overlay updates to once per runloop turn, after layout settles.
    func updateTableOverlays() {
        guard !pendingTableOverlayUpdate else { return }
        pendingTableOverlayUpdate = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingTableOverlayUpdate = false
            self.performTableOverlayUpdate()
        }
    }

    /// The anchor moves with the storage. Share one scan across a layout pass
    /// when edits have shifted several tables before overlay reconciliation.
    private func tableAnchor(for overlay: TableOverlayUIView, refreshedAnchors: inout [Int: NSRange]?) -> NSRange? {
        let storage = textStorage
        let document = NSRange(location: 0, length: storage.length)
        let anchor = overlay.anchorRange
        var effectiveRange = NSRange()
        if NSLocationInRange(anchor.location, document),
           storage.attribute(.scrollableBlockSourceID, at: anchor.location, effectiveRange: &effectiveRange) as? Int == overlay.sourceID,
           effectiveRange == anchor {
            return anchor
        }
        if refreshedAnchors == nil {
            var anchors: [Int: NSRange] = [:]
            storage.enumerateAttribute(.scrollableBlockSourceID, in: document) { value, range, _ in
                if let id = value as? Int { anchors[id] = range }
            }
            refreshedAnchors = anchors
        }
        guard let shifted = refreshedAnchors?[overlay.sourceID] else { return nil }
        overlay.anchorRange = shifted
        return shifted
    }

    /// Restyling the paragraph above a table can split its render attributes at
    /// the header. Resolve the whole token at the live anchor before writing back.
    func tableSourceRange(for grid: TableGridUIView) -> NSRange? {
        var refreshedAnchors: [Int: NSRange]?
        guard let overlay = grid.superview as? TableOverlayUIView,
              tableOverlays[overlay.sourceID] === overlay,
              let anchor = tableAnchor(for: overlay, refreshedAnchors: &refreshedAnchors) else { return nil }
        let source = string
        guard let range = markdownCoordinator?.tokens(for: source, in: self).first(where: {
            $0.kind == .table && NSLocationInRange(anchor.location, $0.range)
        })?.range,
              range.length == grid.info.sourceRange.length,
              MarkdownTable(source: (source as NSString).substring(with: range)) == grid.info.table
        else { return nil }
        return range
    }

    /// Moves existing overlays to where their tables are now laid out. Cheap
    /// (no layout forced, no redraw), so it runs on every layout pass.
    func repositionTableOverlays() {
        guard let bridge = layoutBridge else { return }
        var refreshedAnchors: [Int: NSRange]?
        for overlay in tableOverlays.values {
            guard let anchor = tableAnchor(for: overlay, refreshedAnchors: &refreshedAnchors) else { continue }
            let anchorRect = bridge.boundingRect(forCharacterRange: anchor, in: textContainer)
            guard !anchorRect.isEmpty else { continue }
            let origin = CGPoint(x: textContainerInset.left + anchorRect.minX, y: textContainerInset.top + anchorRect.minY)
            if abs(overlay.frame.minY - origin.y) > 0.5 || abs(overlay.frame.minX - origin.x) > 0.5 {
                overlay.frame.origin = origin
            }
        }
    }

    /// Creates, positions, and removes overlays to match the `.tableRenderInfo` attributes.
    func performTableOverlayUpdate() {
        guard let bridge = layoutBridge, let tlm = textLayoutManager,
              let tcs = tlm.textContentManager as? NSTextContentStorage else {
            clearPendingTableFocus()
            return
        }
        let storage = textStorage
        let full = NSRange(location: 0, length: storage.length)
        let columnWidth = bounds.width - textContainerInset.left - textContainerInset.right
        guard columnWidth > 0 else {
            clearPendingTableFocus()
            return
        }

        var seen: Set<Int> = []
        storage.enumerateAttribute(.scrollableBlockSourceID, in: full) { value, anchor, _ in
            guard let sourceID = value as? Int,
                  let info = storage.attribute(.tableRenderInfo, at: anchor.location, effectiveRange: nil) as? TableRenderInfo
            else { return }
            seen.insert(sourceID)

            if let start = tcs.location(tcs.documentRange.location, offsetBy: anchor.location),
               let end = tcs.location(start, offsetBy: anchor.length),
               let range = NSTextRange(location: start, end: end) {
                tlm.ensureLayout(for: range)
            }
            let anchorRect = bridge.boundingRect(forCharacterRange: anchor, in: textContainer)
            guard !anchorRect.isEmpty else { return }
            let height = (storage.attribute(.scrollableBlockTotalHeight, at: anchor.location, effectiveRange: nil) as? CGFloat)
                ?? info.layout.size.height
            let frame = CGRect(
                x: textContainerInset.left + anchorRect.minX,
                y: textContainerInset.top + anchorRect.minY,
                width: columnWidth - anchorRect.minX,
                height: height
            )

            // An edited table gets a new sourceID; keep its overlay by start location.
            if tableOverlays[sourceID] == nil,
               let (oldID, moved) = tableOverlays.first(where: {
                   !seen.contains($0.key) && $0.value.tableLocation == info.sourceRange.location
               }) {
                tableOverlays.removeValue(forKey: oldID)
                moved.sourceID = sourceID
                tableOverlays[sourceID] = moved
            }
            if let overlay = tableOverlays[sourceID] {
                overlay.anchorRange = anchor
                overlay.frame = frame
                overlay.update(info: info)
            } else {
                let overlay = TableOverlayUIView(anchorRange: anchor, info: info, sourceID: sourceID, textView: self)
                overlay.frame = frame
                addSubview(overlay)
                tableOverlays[sourceID] = overlay
            }
        }
        var removedEditingOverlay = false
        for (id, overlay) in tableOverlays where !seen.contains(id) {
            if overlay.gridView.editingCell != nil {
                removedEditingOverlay = true
            }
            overlay.gridView.prepareForRemoval()
            overlay.removeFromSuperview()
            tableOverlays.removeValue(forKey: id)
        }
        applyPendingTableFocus()
        let hasActiveCell = tableOverlays.values.contains { $0.gridView.editingCell != nil }
        // The keeper only bridges a cell change; never leave the keyboard
        // attached to it once there is no cell left to focus.
        if pendingTableFocus == nil {
            if removedEditingOverlay && !hasActiveCell {
                editorController?.clearTableCellState(deferred: false)
            }
            if keyboardKeeper.isFirstResponder {
                keyboardKeeper.resignFirstResponder()
            }
            if !hasActiveCell && editorController?.tableCell == nil {
                editorController?.endTableCellTransition()
            }
        }
    }

    func removeAllTableOverlays(
        commitPendingEdits: Bool = false,
        deferControllerUpdates: Bool = false
    ) {
        tableOverlays.values.forEach {
            $0.gridView.prepareForRemoval(commitPendingEdit: commitPendingEdits)
            $0.removeFromSuperview()
        }
        tableOverlays.removeAll()
        pendingTableFocus = nil
        if keyboardKeeper.isFirstResponder {
            keyboardKeeper.resignFirstResponder()
        }
        editorController?.clearTableCellState(deferred: deferControllerUpdates)
    }

    private func clearPendingTableFocus() {
        pendingTableFocus = nil
        if keyboardKeeper.isFirstResponder {
            keyboardKeeper.resignFirstResponder()
        }
        editorController?.endTableCellTransition()
    }

    // MARK: Editing

    /// Replaces the table source at `range` with `table`'s markdown as one
    /// undoable edit, then (optionally) re-enters the grid at `focus`.
    func replaceTable(actionName: String, at range: NSRange, focus: (row: Int, column: Int)?, with table: MarkdownTable) {
        guard NSMaxRange(range) <= (string as NSString).length else { return }
        if let focus {
            pendingTableFocus = TableCellFocus(tableLocation: range.location, row: focus.row, column: focus.column)
        }
        let markdown = table.markdown()
        mdReplace(range, with: markdown)
        undoManager?.setActionName(EngineStrings.localized(actionName))
        markdownCoordinator?.programmaticEditDidChange(in: self, range: NSRange(location: range.location, length: (markdown as NSString).length))
    }

    @discardableResult
    func focusTableCell(tableLocation: Int, row: Int, column: Int) -> Bool {
        guard let overlay = tableOverlays.values.first(where: { $0.tableLocation == tableLocation }) else { return false }
        overlay.gridView.beginEditing(column: column, row: row)
        return true
    }

    /// Attempts once to apply `pendingTableFocus` after overlays reflect the new
    /// source, clearing it either way and ending the cell transition if no grid
    /// is available for that table.
    func applyPendingTableFocus() {
        guard let focus = pendingTableFocus else { return }
        pendingTableFocus = nil
        if !focusTableCell(tableLocation: focus.tableLocation, row: focus.row, column: focus.column) {
            if keyboardKeeper.isFirstResponder {
                keyboardKeeper.resignFirstResponder()
            }
            editorController?.endTableCellTransition()
        }
    }

    /// Caret just above (end of the previous line) or below the table at `range`.
    func exitTable(below: Bool, range: NSRange) {
        let ns = string as NSString
        becomeFirstResponder()
        if below {
            let end = NSMaxRange(range)
            if end >= ns.length { mdReplace(NSRange(location: ns.length, length: 0), with: "\n") }
            selectedRange = NSRange(location: end + 1, length: 0)
        } else if range.location > 0 {
            selectedRange = NSRange(location: range.location - 1, length: 0)
        } else {
            mdReplace(NSRange(location: 0, length: 0), with: "\n")
            selectedRange = NSRange(location: 0, length: 0)
        }
        markdownCoordinator?.textChanged(self)
        scrollRangeToVisible(selectedRange)
    }

    /// Keeps the software keyboard up across a cell change: a hidden field
    /// holds first responder until the next cell's field takes over.
    func holdKeyboard() {
        if keyboardKeeper.superview == nil { addSubview(keyboardKeeper) }
        keyboardKeeper.becomeFirstResponder()
    }
}
#endif
