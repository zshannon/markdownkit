#if os(macOS)
//
    //  NativeTextViewCoordinator+TextDelegate.swift
    //  MarkdownEngine
//
    //  Created by Luca Chen on 16.03.26.
//
    //  The hot NSTextViewDelegate path: keystroke handling, selection-change
    //  reaction, link-click forwarding, and the typing-attributes shim that
    //  prevents AppKit from leaking heading paragraphStyle into the trailing
    //  extra-line fragment. Restyle scoping (which paragraphs to re-tokenize on
    //  each event) lives here too — it sets up the inputs that
    //  `+Restyling.swift` then consumes.
//

    import AppKit

    public extension NativeTextViewCoordinator {
        /// Force base typingAttributes on every change so AppKit's auto-inheritance
        /// can't bleed a heading paragraphStyle into the trailing extra-line
        /// fragment's metrics.
        func textView(
            _: NSTextView,
            shouldChangeTypingAttributes _: [String: Any],
            toAttributes newTypingAttributes: [NSAttributedString.Key: Any],
        ) -> [NSAttributedString.Key: Any] {
            let (baseFont, baseParagraphStyle) = TextStylingService.makeBaseFontAndStyle(
                fontName: fontName,
                fontSize: fontSize,
                layoutBridge: layoutBridge,
                configuration: configuration,
            )
            var result = newTypingAttributes
            result[.paragraphStyle] = baseParagraphStyle
            result[.font] = baseFont
            result[.foregroundColor] = configuration.theme.bodyText
            return result
        }

        func textDidChange(_ notification: Notification) {
            guard !isMutatingStorage, let tv = notification.object as? NSTextView else { return }
            // Before the early returns: the first keystroke must hide the placeholder.
            if let native = tv as? NativeTextView {
                native.needsFullLayoutOnClamp = true
                native.refreshPlaceholderVisibility()
                MainActor.assumeIsolated { native.markerBar.textDidChange() }
            }
            let edited = tv.textStorage?.editedRange
            runtime.send(.editWritingTools(length: edited?.length ?? 0))
            guard !tv.hasMarkedText() else { return }
            syncNative(deferred: true, in: tv)

            let text = tv.string
            let nsText = text as NSString
            let caret = NSRange(location: min(tv.selectedRange().location, nsText.length), length: 0)
            let parsed = parsedDocument(for: text)
            updateAutocorrectSettings(
                tv,
                caretLocation: caret.location,
                codeTokens: parsed.codeTokens,
                latexTokens: parsed.latexTokens,
                allTokens: parsed.tokens,
            )
            observe(tv)
            runtime.send(.commit(
                facts: restyleFacts(in: tv, selection: caret, tokens: parsed.tokens),
                fallback: TextSpan(edited.flatMap { $0.location == NSNotFound ? nil : $0 } ?? caret),
                fences: FenceCensus(in: nsText),
            ))
        }

        internal func settleEdit(in textView: NativeTextView) {
            scheduleCodeBlockSelection(tokens: documentTokens(in: textView))
            guard let scrollView = textView.enclosingScrollView else { return }
            textView.recalcOverscroll(for: scrollView, forceFullLayout: false)
            (scrollView as? ClampedScrollView)?.clampToInsets()
            textView.revealInsertionPointAfterEdit()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isMutatingStorage, let tv = notification.object as? NSTextView else { return }
            MainActor.assumeIsolated { (tv as? NativeTextView)?.markerBar.selectionDidChange() }
            guard !session.writingTools.isActive, let native = tv as? NativeTextView else { return }
            let selection = tv.selectedRange()
            let interaction: SelectionChange.Interaction = switch NSApp.currentEvent?.type {
            case .keyDown: .keyboard
            case .leftMouseDown, .leftMouseUp: .click
            case .leftMouseDragged, .periodic: .drag
            default: .other
            }
            observe(tv)
            runtime.send(selectionChange(
                // Mouse focus landing on a rendered link: navigate, do not reveal its source.
                followsLink: interaction != .keyboard
                    && selection.location < (tv.string as NSString).length
                    && tv.textStorage?.attribute(.link, at: selection.location, effectiveRange: nil) != nil,
                in: native,
                interaction: interaction,
                tokens: documentTokens(in: tv),
            ))
        }

        /// Runs after the restyle, since revealing markers can change the line's height.
        /// `previous` tells a keyboard move which edge of the selection moved.
        internal func settleSelection(in textView: NativeTextView, previous: NSRange?, revealsCaret: Bool) {
            let selection = textView.selectedRange()
            let text = textView.string
            let parsed = parsedDocument(for: text)
            updateSelectionStates(in: text as NSString, range: selection)
            updateAutocorrectSettings(
                textView,
                caretLocation: selection.location,
                codeTokens: parsed.codeTokens,
                latexTokens: parsed.latexTokens,
                allTokens: parsed.tokens,
            )
            scheduleCodeBlockSelection(tokens: parsed.tokens)
            // Arrow keys and friends: AppKit's own reveal doesn't follow the caret here.
            if revealsCaret { textView.revealSelectionEdge(previous: previous) }
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange,
                      replacementString: String?) -> Bool
        {
            if isMutatingStorage || session.writingTools.isActive { return true }
            let text = textView.string
            let nsText = text as NSString
            guard affectedCharRange.location <= nsText.length, NSMaxRange(affectedCharRange) <= nsText.length else {
                return false
            }
            let span = TextSpan(length: replacementString?.utf16.count ?? 0, location: affectedCharRange.location)
            if textView.undoManager?.isUndoing == true || textView.undoManager?.isRedoing == true {
                runtime.send(.prepare(activeTokens: nil, span: span))
                return true
            }
            if let native = textView as? NativeTextView,
               !native
                   .permitsEditAroundComponents(affectedCharRange, replacement: replacementString ?? "")
            { return false
            }
            let parsed = parsedDocument(for: text)
            let activeTokens = activeIndices(
                in: nsText, revealed: session.revealed, selection: textView.selectedRange(), tokens: parsed.tokens,
            )
            runtime.send(.prepare(activeTokens: activeTokens, span: span))

            // Block LaTeX auto-wrap: insert newlines to keep $$ on its own line
            if MarkdownInputHandler.handleBlockLatexAutoWrap(
                textView: textView,
                affectedCharRange: affectedCharRange,
                replacementString: replacementString,
                blockLatexTokens: parsed.blockLatexTokens,
            ) {
                return false
            }

            return MarkdownInputHandler.handleListInsertion(textView: textView, affectedCharRange: affectedCharRange,
                                                            replacementString: replacementString,
                                                            codeTokens: parsed.codeTokens)
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertBacktab(_:)) {
                return handleBacktab(textView)
            }
            guard let native = textView as? NativeTextView else { return false }
            return switch commandSelector {
            case #selector(NSResponder.moveLeft(_:)): native.stepIntoComponent(.left)
            case #selector(NSResponder.moveRight(_:)): native.stepIntoComponent(.right)
            case #selector(NSResponder.moveUp(_:)): native.stepIntoComponent(.up)
            default: false
            }
        }

        /// An editor inside a component keeps its own history. The window's belongs to the text around it,
        /// which undoes what the component wrote by replacing this editor's contents.
        func undoManager(for view: NSTextView) -> UndoManager? {
            if let proxy = (view as? NativeTextView)?.collaborativeUndoProxy {
                return proxy
            }
            return (view as? NativeTextView)?.isInComponent == true ? ownUndoManager : view.nextResponder?.undoManager
        }

        func textView(_: NSTextView, clickedOnLink link: Any, at _: Int) -> Bool {
            // Without a handler AppKit opens the URL itself (browser, mail, ...).
            guard onLinkClick != nil else { return false }
            let target = (link as? URL)?.absoluteString ?? (link as? String) ?? "\(link)"
            // Once AppKit is done with the mouse; the handler may take this editor down.
            cancelLinkClick()
            linkClickTask = Task { @MainActor [weak self] in
                guard !Task.isCancelled, let self else { return }
                // Before the handler, which may run a modal loop that takes another click.
                linkClickTask = nil
                onLinkClick?(target)
            }
            return true
        }

        /// Drops a click the handler has yet to hear of, when its document leaves the editor.
        func cancelLinkClick() {
            linkClickTask?.cancel()
            linkClickTask = nil
        }

        internal func updateSelectionStates(in nsText: NSString, range selRange: NSRange) {
            let bus = configuration.services.bus
            let center = NotificationCenter.default
            if let name = bus.selectionBoldDidChange {
                center.post(
                    name: name, object: nil,
                    userInfo: ["isBold": isSelectionBold(in: nsText, range: selRange)],
                )
            }
            if let name = bus.selectionItalicDidChange {
                center.post(
                    name: name, object: nil,
                    userInfo: ["isItalic": isSelectionItalic(in: nsText, range: selRange)],
                )
            }
        }

        internal func handleBacktab(_ textView: NSTextView) -> Bool {
            let nsText = textView.string as NSString
            let caretLoc = textView.selectedRange().location
            let lineRange = nsText.lineRange(for: NSRange(location: caretLoc, length: 0))
            let line = nsText.substring(with: lineRange)

            let pattern = #"^([\t ]*)((\d+)\.|[-•*+])\s"#
            let regex = try? NSRegularExpression(pattern: pattern)
            if let regex,
               let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count))
            {
                let wsRangeLocal = match.range(at: 1)
                let wsString = (line as NSString).substring(with: wsRangeLocal)
                let wsDocStart = lineRange.location + wsRangeLocal.location
                let depth = MarkdownLists.indentLevel(from: wsString)
                // Legacy `\t• ` top-level depth=1 (synthetic tab); new format depth=0.
                let markerString = (line as NSString).substring(with: match.range(at: 2))
                let isLegacyBulletGlyph = markerString.first == "•"
                let minDepth = isLegacyBulletGlyph ? 1 : 0
                if depth <= minDepth {
                    return true
                }

                if wsRangeLocal.length > 0 {
                    if wsString.hasPrefix("\t") {
                        MarkdownLists.performEdit(textView, replace: NSRange(location: wsDocStart, length: 1), with: "")
                        textView.setSelectedRange(NSRange(location: max(0, caretLoc - 1), length: 0))
                        return true
                    } else {
                        var removeCount = 0
                        for ch in wsString {
                            if ch == " ", removeCount < 2 { removeCount += 1 } else { break }
                        }
                        if removeCount == 0 { removeCount = min(2, wsRangeLocal.length) }
                        MarkdownLists.performEdit(
                            textView,
                            replace: NSRange(location: wsDocStart, length: removeCount),
                            with: "",
                        )
                        textView.setSelectedRange(NSRange(location: max(0, caretLoc - removeCount), length: 0))
                        return true
                    }
                } else {
                    return true
                }
            }

            if line.hasPrefix("\t") {
                MarkdownLists.performEdit(textView, replace: NSRange(location: lineRange.location, length: 1), with: "")
                textView.setSelectedRange(NSRange(location: max(0, caretLoc - 1), length: 0))
                return true
            }
            return false
        }
    }

#endif
