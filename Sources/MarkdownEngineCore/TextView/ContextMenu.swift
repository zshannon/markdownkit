#if os(macOS)
//
    //  ContextMenu.swift
    //  MarkdownEngine
//
    //  Created by Luca Chen on 20.06.25.
//
    //  Right-click menu with toggleable Markdown formatting actions.
//

    import Cocoa
    import SwiftUI

    extension NativeTextViewWrapper.Coordinator {
        public func textView(_ textView: NSTextView,
                             menu: NSMenu,
                             for _: NSEvent,
                             at charIndex: Int) -> NSMenu?
        {
            let customMenu = menu.copy() as? NSMenu ?? NSMenu()
            if textView.selectedRange().length > 0, let entries = (textView as? NativeTextView)?.selectionMenu?(),
               !entries.isEmpty
            {
                for (offset, entry) in entries.enumerated() { customMenu.insertItem(entry.menuItem(), at: offset) }
                customMenu.insertItem(NSMenuItem.separator(), at: entries.count)
            }
            for (offset, item) in markerMenuItems(for: textView, at: charIndex).enumerated() {
                customMenu.insertItem(item, at: offset)
            }

            // The system's Font submenu, found by its Show Fonts item since its title is translated.
            if let fontIndex = customMenu.items.firstIndex(where: { item in
                item.submenu?.items
                    .contains { $0.action == #selector(NSFontManager.orderFrontFontPanel(_:)) } == true || item
                    .title == "Font"
            }) {
                customMenu.removeItem(at: fontIndex)
                let formatItem = NSMenuItem(title: EngineStrings.localized("Format"), action: nil, keyEquivalent: "")
                formatItem.image = MenuIcons.image(for: "Format")
                let formatSubmenu = NSMenu(title: EngineStrings.localized("Format"))
                let boldItem = NSMenuItem(
                    title: EngineStrings.localized("Bold"),
                    action: #selector(didMarkdownBold(_:)),
                    keyEquivalent: "",
                )
                boldItem.image = MenuIcons.image(for: "Bold")
                boldItem.target = self
                formatSubmenu.addItem(boldItem)
                let italicItem = NSMenuItem(
                    title: EngineStrings.localized("Italic"),
                    action: #selector(didMarkdownItalic(_:)),
                    keyEquivalent: "",
                )
                italicItem.image = MenuIcons.image(for: "Italic")
                italicItem.target = self
                formatSubmenu.addItem(italicItem)
                formatItem.submenu = formatSubmenu
                customMenu.insertItem(formatItem, at: fontIndex)

                let headingItem = NSMenuItem(title: EngineStrings.localized("Heading"), action: nil, keyEquivalent: "")
                headingItem.image = MenuIcons.image(for: "Heading")
                let headingSubmenu = NSMenu(title: EngineStrings.localized("Heading"))
                for level in 1 ... 3 {
                    let item = NSMenuItem(
                        title: "H\(level)",
                        action: #selector(didMarkdownHeading(_:)),
                        keyEquivalent: "",
                    )
                    item.image = MenuIcons.image(for: "H\(level)")
                    item.target = self
                    item.tag = level
                    headingSubmenu.addItem(item)
                }
                headingItem.submenu = headingSubmenu
                customMenu.insertItem(headingItem, at: fontIndex + 1)

                let listItem = NSMenuItem(title: EngineStrings.localized("Lists"), action: nil, keyEquivalent: "")
                listItem.image = MenuIcons.image(for: "Lists")
                let listSubmenu = NSMenu(title: EngineStrings.localized("Lists"))
                let unorderedItem = NSMenuItem(
                    title: EngineStrings.localized("Bullet"),
                    action: #selector(didMarkdownUnorderedList(_:)),
                    keyEquivalent: "",
                )
                unorderedItem.image = MenuIcons.image(for: "Bullet")
                unorderedItem.target = self
                listSubmenu.addItem(unorderedItem)
                let orderedItem = NSMenuItem(
                    title: EngineStrings.localized("Numbered"),
                    action: #selector(didMarkdownOrderedList(_:)),
                    keyEquivalent: "",
                )
                orderedItem.image = MenuIcons.image(for: "Numbered")
                orderedItem.target = self
                listSubmenu.addItem(orderedItem)
                listItem.submenu = listSubmenu
                customMenu.insertItem(listItem, at: fontIndex + 2)
                customMenu.insertItem(NSMenuItem.separator(), at: fontIndex + 3)
            }

            return customMenu
        }

        /// Returns the smallest bold or boldItalic token that fully contains the selection, or nil when the selection
        /// isn't enclosed by emphasis with a bold trait.
        func enclosingBoldToken(for selection: NSRange, in text: String) -> MarkdownToken? {
            let tokens = parsedDocument(for: text).tokens
            return tokens.first { token in
                (token.kind == .bold || token.kind == .boldItalic) && tokenEncloses(token, selection: selection)
            }
        }

        /// Returns the smallest italic or boldItalic token that fully contains the selection, or nil when the selection
        /// isn't enclosed by emphasis with an italic trait.
        func enclosingItalicToken(for selection: NSRange, in text: String) -> MarkdownToken? {
            let tokens = parsedDocument(for: text).tokens
            return tokens.first { token in
                (token.kind == .italic || token.kind == .boldItalic) && tokenEncloses(token, selection: selection)
            }
        }

        func isSelectionBold(in nsText: NSString, range: NSRange) -> Bool {
            enclosingBoldToken(for: range, in: nsText as String) != nil
        }

        func isSelectionItalic(in nsText: NSString, range: NSRange) -> Bool {
            enclosingItalicToken(for: range, in: nsText as String) != nil
        }

        private func tokenEncloses(_ token: MarkdownToken, selection: NSRange) -> Bool {
            selection.location >= token.range.location
                && NSMaxRange(selection) <= NSMaxRange(token.range)
        }

        /// Programmatic edits bypass shouldChangeTextIn's range tracking. Supply the
        /// entire replacement for the synchronous textDidChange restyle.
        private func replaceFromMenu(_ range: NSRange, in tv: NSTextView, with replacement: String) -> Bool {
            tv.breakUndoCoalescing()
            defer {
                // Drops the span if AppKit refused the edit. Otherwise the edit has already used it.
                runtime.send(.cancel)
                tv.breakUndoCoalescing()
            }
            runtime.send(.prepare(
                activeTokens: nil, span: TextSpan(length: replacement.utf16.count, location: range.location),
            ))
            return tv.mdReplace(range, with: replacement)
        }

        /// Replaces the marker characters of an emphasis token with `replacement` on each side, preserving the inner
        /// content.
        private func unwrapToken(_ token: MarkdownToken, leftReplacement: String, rightReplacement: String) {
            guard let tv = textView else { return }
            let nsText = tv.string as NSString
            let content = nsText.substring(with: token.contentRange)
            let newText = leftReplacement + content + rightReplacement
            if replaceFromMenu(token.range, in: tv, with: newText) {
                let newSelectionLocation = token.range.location + leftReplacement.utf16.count
                tv.setSelectedRange(NSRange(location: newSelectionLocation, length: content.utf16.count))
            }
        }

        func isSelectionHeading(in nsText: NSString, level: Int, range: NSRange) -> Bool {
            let lineRange = nsText.lineRange(for: range)
            let line = nsText.substring(with: lineRange)
            let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmedLine.hasPrefix(String(repeating: "#", count: level) + " ")
        }

        func isSelectionList(in nsText: NSString, range: NSRange) -> Bool {
            let lineRange = nsText.lineRange(for: range)
            let line = nsText.substring(with: lineRange)
            return line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ")
                || line.hasPrefix("\t• ") || line.hasPrefix("1. ")
        }

        private func applyHeading(level: Int) {
            guard let tv = textView else { return }
            let nsText = tv.string as NSString
            let range = tv.selectedRange()
            let lineRange = nsText.lineRange(for: range)
            let originalLine = nsText.substring(with: lineRange)
            let rawLine = originalLine.trimmingCharacters(in: .whitespacesAndNewlines)
            var content = rawLine
            while content.hasPrefix("#") { content.removeFirst() }
            content = content.trimmingCharacters(in: .whitespaces)
            let prefix = String(repeating: "#", count: level) + " "
            // lineRange(for:) includes the trailing line terminator; preserve it so
            // applying a heading to a non-final line doesn't swallow the newline and
            // merge the line with the next one (mirrors applyList's suffix handling).
            let suffix = originalLine.hasSuffix("\n") ? "\n" : ""
            let newLine = prefix + content + suffix
            if replaceFromMenu(lineRange, in: tv, with: newLine) {
                let newSel = NSRange(location: lineRange.location + prefix.utf16.count, length: content.utf16.count)
                tv.setSelectedRange(newSel)
            }
        }

        @objc func didMarkdownHeading(_ sender: NSMenuItem) {
            applyHeading(level: sender.tag)
        }

        private func applyList(prefix: String) {
            guard let tv = textView else { return }
            let nsText = tv.string as NSString
            let selRange = tv.selectedRange()
            let startLine = nsText.lineRange(for: selRange)
            let originalLine = nsText.substring(with: startLine)
            let lineText = originalLine.trimmingCharacters(in: .newlines)
            var content = lineText
            if content.hasPrefix(prefix) {
                content = String(content.dropFirst(prefix.count))
            }
            let newLine = prefix + content
            let suffix = originalLine.hasSuffix("\n") ? "\n" : ""
            let replacement = newLine + suffix
            if replaceFromMenu(startLine, in: tv, with: replacement) {
                let newSel = NSRange(location: startLine.location + prefix.utf16.count, length: content.utf16.count)
                tv.setSelectedRange(newSel)
            }
        }

        @objc func didMarkdownUnorderedList(_: Any?) {
            applyList(prefix: "- ")
        }

        @objc func didMarkdownOrderedList(_: Any?) {
            applyList(prefix: "1. ")
        }

        @objc func didMarkdownBold(_: Any?) {
            guard let tv = textView else { return }
            let range = tv.selectedRange()

            if let token = enclosingBoldToken(for: range, in: tv.string) {
                // Toggle off: bold → plain, boldItalic → italic.
                let (left, right) = token.kind == .boldItalic ? ("*", "*") : ("", "")
                unwrapToken(token, leftReplacement: left, rightReplacement: right)
                return
            }

            if range.length == 0 {
                insertEmptyMarkers("**")
                return
            }

            wrapSelection(with: "**")
        }

        @objc func didMarkdownItalic(_: Any?) {
            guard let tv = textView else { return }
            let range = tv.selectedRange()

            if let token = enclosingItalicToken(for: range, in: tv.string) {
                // Toggle off: italic → plain, boldItalic → bold.
                let (left, right) = token.kind == .boldItalic ? ("**", "**") : ("", "")
                unwrapToken(token, leftReplacement: left, rightReplacement: right)
                return
            }

            if range.length == 0 {
                insertEmptyMarkers("*")
                return
            }

            wrapSelection(with: "*")
        }

        private func insertEmptyMarkers(_ marker: String) {
            guard let tv = textView else { return }
            let range = tv.selectedRange()
            let insertion = marker + marker
            if replaceFromMenu(range, in: tv, with: insertion) {
                tv.setSelectedRange(NSRange(location: range.location + marker.utf16.count, length: 0))
            }
        }

        private func wrapSelection(with marker: String) {
            guard let tv = textView else { return }
            let nsText = tv.string as NSString
            let range = tv.selectedRange()
            let original = nsText.substring(with: range)
            let leadingWS = original.prefix { $0.isWhitespace }.count
            let trailingWS = original.reversed().prefix { $0.isWhitespace }.count
            let coreStart = original.index(original.startIndex, offsetBy: leadingWS)
            let coreEnd = original.index(original.endIndex, offsetBy: -trailingWS)
            let core = coreStart <= coreEnd ? String(original[coreStart ..< coreEnd]) : ""
            let leading = String(original[..<coreStart])
            let trailing = String(original[coreEnd...])
            let newText = leading + marker + core + marker + trailing
            if replaceFromMenu(range, in: tv, with: newText) {
                let newRange = NSRange(
                    location: range.location + leading.utf16.count + marker.utf16.count,
                    length: core.utf16.count,
                )
                tv.setSelectedRange(newRange)
            }
        }
    }

    // MARK: - Menu Item Validation

    extension NativeTextViewWrapper.Coordinator: NSMenuItemValidation {
        public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
            guard let tv = textView else { return true }
            let nsText = tv.string as NSString
            let range = tv.selectedRange()
            switch menuItem.action {
            case #selector(didMarkdownBold(_:)):
                menuItem.state = enclosingBoldToken(for: range, in: tv.string) != nil ? .on : .off
                return true
            case #selector(didMarkdownHeading(_:)):
                return !isSelectionHeading(in: nsText, level: menuItem.tag, range: range)
            case #selector(didMarkdownItalic(_:)):
                menuItem.state = enclosingItalicToken(for: range, in: tv.string) != nil ? .on : .off
                return true
            case #selector(didMarkdownOrderedList(_:)),
                 #selector(didMarkdownUnorderedList(_:)):
                return !isSelectionList(in: nsText, range: range)
            default:
                return true
            }
        }
    }

#endif
