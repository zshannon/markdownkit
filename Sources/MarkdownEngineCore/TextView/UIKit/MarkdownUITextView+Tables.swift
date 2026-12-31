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
        var grids: [TableGridUIView] { tableOverlays.values.map(\.gridView) }

        var markdownCoordinator: MarkdownUICoordinator? { delegate as? MarkdownUICoordinator }

        // MARK: Overlays

        /// The anchor moves with the storage. Share one scan across a layout pass
        /// when edits have shifted several tables before overlay reconciliation.
        private func tableAnchor(for overlay: TableOverlayUIView, refreshedAnchors: inout [Int: NSRange]?) -> NSRange? {
            let storage = textStorage
            let document = NSRange(location: 0, length: storage.length)
            let anchor = overlay.anchorRange
            var effectiveRange = NSRange()
            if NSLocationInRange(anchor.location, document),
               storage.attribute(
                   .scrollableBlockSourceID,
                   at: anchor.location,
                   effectiveRange: &effectiveRange,
               ) as? Int == overlay.sourceID,
               effectiveRange == anchor
            {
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
            guard let range = markdownCoordinator?.documentTokens(in: self).table(containing: anchor.location)?.range,
                  NSLocationInRange(anchor.location, range),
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
                let origin = CGPoint(
                    x: textContainerInset.left + anchorRect.minX,
                    y: textContainerInset.top + anchorRect.minY,
                )
                if abs(overlay.frame.minY - origin.y) > 0.5 || abs(overlay.frame.minX - origin.x) > 0.5 {
                    overlay.frame.origin = origin
                }
            }
        }

        /// Creates, positions, and removes overlays to match the `.tableRenderInfo` attributes.
        func performTableOverlayUpdate() {
            guard let bridge = layoutBridge, let tlm = textLayoutManager,
                  let tcs = tlm.textContentManager as? NSTextContentStorage
            else {
                reportRenderedTables()
                return
            }
            let storage = textStorage
            let full = NSRange(location: 0, length: storage.length)
            let columnWidth = bounds.width - textContainerInset.left - textContainerInset.right
            guard columnWidth > 0 else {
                reportRenderedTables()
                return
            }

            var seen: Set<Int> = []
            storage.enumerateAttribute(.scrollableBlockSourceID, in: full) { value, anchor, _ in
                guard let sourceID = value as? Int,
                      let info = storage.attribute(
                          .tableRenderInfo,
                          at: anchor.location,
                          effectiveRange: nil,
                      ) as? TableRenderInfo
                else { return }
                seen.insert(sourceID)

                if let start = tcs.location(tcs.documentRange.location, offsetBy: anchor.location),
                   let end = tcs.location(start, offsetBy: anchor.length),
                   let range = NSTextRange(location: start, end: end)
                {
                    tlm.ensureLayout(for: range)
                }
                let anchorRect = bridge.boundingRect(forCharacterRange: anchor, in: textContainer)
                guard !anchorRect.isEmpty else { return }
                let height = (storage.attribute(
                    .scrollableBlockTotalHeight,
                    at: anchor.location,
                    effectiveRange: nil,
                ) as? CGFloat)
                    ?? info.layout.size.height
                let frame = CGRect(
                    x: textContainerInset.left + anchorRect.minX,
                    y: textContainerInset.top + anchorRect.minY,
                    width: columnWidth - anchorRect.minX,
                    height: height,
                )

                // An edited table gets a new sourceID; keep its overlay by start location.
                if tableOverlays[sourceID] == nil,
                   let (oldID, moved) = tableOverlays.first(where: {
                       !seen.contains($0.key) && $0.value.tableLocation == info.sourceRange.location
                   })
                {
                    tableOverlays.removeValue(forKey: oldID)
                    moved.sourceID = sourceID
                    tableOverlays[sourceID] = moved
                }
                if let overlay = tableOverlays[sourceID] {
                    overlay.anchorRange = anchor
                    overlay.frame = frame
                    overlay.update(info: info)
                } else {
                    let overlay = TableOverlayUIView(
                        anchorRange: anchor,
                        info: info,
                        sourceID: sourceID,
                        textView: self,
                    )
                    overlay.frame = frame
                    addSubview(overlay)
                    tableOverlays[sourceID] = overlay
                }
            }
            for (id, overlay) in tableOverlays where !seen.contains(id) {
                sendTable(.removeTable(location: overlay.tableLocation))
                overlay.gridView.prepareForRemoval()
                overlay.removeFromSuperview()
                tableOverlays.removeValue(forKey: id)
            }
            reportRenderedTables()
        }

        func removeAllTableOverlays(commitPendingEdits: Bool = false) {
            discardTableOverlays(commitPendingEdits: commitPendingEdits)
            sendTable(.dismiss)
        }

        /// Removes the grids alone. A document write has already reset the table session.
        func discardTableOverlays(commitPendingEdits: Bool = false) {
            for value in tableOverlays.values {
                value.gridView.prepareForRemoval(commitPendingEdit: commitPendingEdits)
                value.removeFromSuperview()
            }
            tableOverlays.removeAll()
        }

        // MARK: Editing

        /// Replaces the table source at `range` with `table`'s markdown as one
        /// undoable edit.
        func replaceTable(actionName: String, at range: NSRange, with table: MarkdownTable) {
            let markdown = table.markdown()
            guard mdReplace(range, with: markdown) else { return }
            undoManager?.setActionName(EngineStrings.localized(actionName))
            markdownCoordinator?.programmaticEditDidChange(
                in: self,
                range: NSRange(location: range.location, length: (markdown as NSString).length),
            )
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
            guard let coordinator = markdownCoordinator else { return }
            coordinator.textChanged(self)
            // Commits after the table's restyle and scrolls to the caret in its settled layout.
            coordinator.runtime.send(coordinator.selectionChange(
                in: self, interaction: .leftTable, tokens: coordinator.documentTokens(in: self),
            ))
        }

        /// Keeps the software keyboard up across a cell change: a hidden field
        /// holds first responder until the next cell's field takes over.
        func holdKeyboard() {
            if keyboardKeeper.superview == nil { addSubview(keyboardKeeper) }
            keyboardKeeper.becomeFirstResponder()
        }

        /// Takes a closed cell field that still has the focus out of its grid.
        /// UIKit hands the focus on when it resigns, and a hosting view that sees
        /// that inside SwiftUI's update reads its view graph back and meets a
        /// cycle, so the field waits hidden here until the update has finished.
        func park(_ field: UITextField) {
            field.isHidden = true
            addSubview(field)
            parkedFields.append(field)
            guard parkedFields.count == 1 else { return }
            Task { @MainActor [weak self] in self?.releaseParkedFields() }
        }

        func releaseParkedFields() {
            let fields = parkedFields
            parkedFields = []
            for field in fields {
                field.resignFirstResponder()
                field.removeFromSuperview()
            }
        }
    }
#endif
