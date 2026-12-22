#if os(macOS)
//
    //  NativeTextView+Tables.swift
    //  MarkdownEngine
//
    //  Text-view side of the table grid: writing an edited table back into the
    //  document (one undoable edit), restoring cell focus after the re-render,
    //  and moving the caret out of a table.
//

    import AppKit

    extension NativeTextView {
        var grids: [TableGridView] { wideTableOverlays.values.map(\.gridView) }

        var coordinator: NativeTextViewCoordinator? { delegate as? NativeTextViewCoordinator }

        /// Whether the editor is part of a view on top of another editor's text.
        var isInComponent: Bool {
            var ancestor = enclosingScrollView?.superview
            while let view = ancestor {
                if view is NativeTextViewContainer { return true }
                ancestor = view.superview
            }
            return false
        }

        /// The rendered range can be stale until the next overlay pass. Follow
        /// the anchor in storage, then verify the entire live table before editing.
        func tableSourceRange(for grid: TableGridView) -> NSRange? {
            guard let storage = textStorage,
                  let overlay = grid.enclosingScrollView as? WideTableOverlay,
                  wideTableOverlays[overlay.sourceID] === overlay else { return nil }
            let document = NSRange(location: 0, length: storage.length)
            var location = grid.info.sourceRange.location
            if !NSLocationInRange(location, document)
                || storage.attribute(.scrollableBlockSourceID, at: location, effectiveRange: nil) as? Int != overlay
                .sourceID
            {
                location = NSNotFound
                storage.enumerateAttribute(.scrollableBlockSourceID, in: document) { value, range, stop in
                    guard value as? Int == overlay.sourceID else { return }
                    location = range.location
                    stop.pointee = true
                }
            }
            let source = string
            guard location != NSNotFound,
                  let range = coordinator?.documentTokens(in: self).table(containing: location)?.range,
                  NSLocationInRange(location, range),
                  range.length == grid.info.sourceRange.length,
                  MarkdownTable(source: (source as NSString).substring(with: range)) == grid.info.table
            else { return nil }
            return range
        }

        /// Replaces the table source at `range` with `table`'s markdown as one
        /// undoable edit.
        func replaceTable(actionName: String, at range: NSRange, with table: MarkdownTable) {
            let markdown = table.markdown()
            breakUndoCoalescing()
            guard mdReplace(range, with: markdown) else { return }
            undoManager?.setActionName(EngineStrings.localized(actionName))
            breakUndoCoalescing()
            restyleTable(at: NSRange(location: range.location, length: (markdown as NSString).length))
        }

        /// Re-renders the table at `range` and its overlay. A programmatic replace
        /// leaves no edited range for `textDidChange` to scope its restyle to.
        func restyleTable(at range: NSRange) {
            let ns = string as NSString
            guard NSMaxRange(range) <= ns.length else { return }
            // Formulas in other tables may read this one.
            let dependents = MarkdownFormulas.dependentTableParagraphs(in: string, excluding: range)
            coordinator?.restyleParagraphs([range] + dependents, in: self)
            updateWideTableOverlays()
        }

        /// Moves the caret just before (end of the previous line) or after the
        /// table at `range` and gives focus back to the text view. Leaving below
        /// a table that ends the document appends a newline so there is a line
        /// to land on.
        func exitTable(below: Bool, range: NSRange) {
            let ns = string as NSString
            window?.makeFirstResponder(self)
            if below {
                let end = NSMaxRange(range)
                if end >= ns.length {
                    mdReplace(NSRange(location: ns.length, length: 0), with: "\n")
                }
                setSelectedRange(NSRange(location: end + 1, length: 0))
            } else if range.location > 0 {
                setSelectedRange(NSRange(location: range.location - 1, length: 0))
            } else {
                // Table opens the document: make room above it.
                mdReplace(NSRange(location: 0, length: 0), with: "\n")
                setSelectedRange(NSRange(location: 0, length: 0))
            }
            scrollRangeToVisible(selectedRange())
        }
    }
#endif
