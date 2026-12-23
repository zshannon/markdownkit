#if os(macOS)
//
    //  NativeTextViewCoordinator+Restyling.swift
    //  MarkdownEngine
//
    //  Created by Luca Chen on 16.03.26.
//
    //  Re-tokenization, paragraph-scoped restyling, and the inline-replacement
    //  pipeline. The TextDelegate extension decides WHEN and on WHICH ranges to
    //  restyle; this extension owns the tokenize cache and the actual call into
    //  `TextStylingService`.
//

    import AppKit

    extension NativeTextViewCoordinator {
        /// Atomically rebuilds contents + base attrs + Markdown styling from `text`.
        /// `revealed` is what to keep showing as Markdown, and `held` what a drag keeps styled. Callers pass
        /// them because a change they just sent may still be queued behind the turn that called them.
        func rebuildTextStorageAndStyle(
            _ textView: NSTextView,
            from text: String,
            held: StyledCaret? = nil,
            invalidateLayout: Bool = false,
            revealed: RevealedSource = RevealedSource(),
            syncsBindingBaseline: Bool = true,
        ) {
            if syncsBindingBaseline {
                lastSyncedText = text
                runtime.send(.baseline)
            }
            applyStyledDocument(
                text, held: held, invalidateLayout: invalidateLayout, revealed: revealed, to: textView,
            )
        }

        /// Shows `text` once a Writing Tools session is over.
        func reload(_ text: String, in view: NativeTextView, syncsBindingBaseline: Bool) {
            if syncsBindingBaseline { view.discardWideTableOverlays() }
            rebuildTextStorageAndStyle(
                view, from: text, held: runtime.heldCaret, revealed: session.revealed,
                syncsBindingBaseline: syncsBindingBaseline,
            )
            if let scrollView = view.enclosingScrollView {
                view.recalcOverscroll(for: scrollView)
                (scrollView as? ClampedScrollView)?.clampToInsets()
            }
            view.refreshPlaceholderVisibility()
            view.repositionAnnotationOverlays()
        }

        private func applyStyledDocument(
            _ displayText: String,
            held: StyledCaret?,
            invalidateLayout: Bool,
            revealed: RevealedSource,
            to textView: NSTextView,
        ) {
            (textView as? NativeTextView)?.needsFullLayoutOnClamp = true
            let textChanged = !(textView.string as NSString).isEqual(to: displayText)
            if textChanged {
                withStorageMutation {
                    textView.string = displayText
                    // The new text takes on the attributes of the old one's first character.
                    textView.textStorage?.removeAttribute(
                        .componentID, range: NSRange(location: 0, length: textView.textStorage?.length ?? 0),
                    )
                }
            }
            let nsDisplay = displayText as NSString
            let fullRange = NSRange(location: 0, length: nsDisplay.length)

            let (baseFont, paragraph) = TextStylingService.makeBaseFontAndStyle(
                fontName: fontName,
                fontSize: fontSize,
                layoutBridge: layoutBridge,
                configuration: configuration,
            )
            let baseAttrs: [NSAttributedString.Key: Any] = [
                .font: baseFont,
                .foregroundColor: configuration.theme.bodyText,
                .paragraphStyle: paragraph,
            ]
            // ── Root cause & fix (2026-07) ────────────────────────────────────────
            // CPU+page-fault instrumentation proved the first per-process open of a large
            // note spent 12.5s of PURE CPU (blocked=2ms), writing 69k attributes to the LIVE
            // TextKit-2 storage and faulting in 315k pages / ~5GB; a later open with warm
            // pages does the identical work in 78ms. So the whole styled string is built on a
            // DETACHED NSMutableAttributedString and handed to the live storage in ONE
            // transfer — the expensive first-touch happens off the layout-connected storage.
            let built = NSMutableAttributedString(string: displayText)
            built.setAttributes(baseAttrs, range: fullRange)

            let parsed = parsedDocument(for: displayText)
            let tokens = parsed.tokens
            cacheCodeBlocks(tokens)
            // Hide caret from styling when read-only, else clicks reveal raw token syntax.
            let caret = styledCaret(
                held: held, in: displayText, revealed: revealed, selection: textView.selectedRange(),
                showsCaret: textView.isEditable, tokens: tokens,
            )

            let ranges = MarkdownStyler.styleAttributes(
                text: displayText,
                fontName: fontName,
                fontSize: fontSize,
                layoutBridge: layoutBridge,
                caretLocation: caret.context?.location ?? -1,
                activeTokenIndices: caret.activeTokens,
                precomputedTokens: tokens,
                components: (textView as? NativeTextView).map {
                    styledComponents(active: caret.activeTokens, in: $0, tokens: tokens)
                } ?? [:],
                configuration: configuration,
            )
            // Per-key `addAttribute` on the live storage interns a short-lived
            // intermediate dict per call into Foundation's weak attribute-dictionary
            // table, which turns quadratic on large notes. Coalescing to
            // non-overlapping runs and writing each with ONE `setAttributes` on the
            // detached string interns one live dict per run.
            let runs = MarkdownStyler.flattenedRuns(ranges, base: baseAttrs,
                                                    documentLength: fullRange.length)
            for (range, attrs) in runs {
                built.setAttributes(attrs, range: range)
            }

            // New text: ONE live-storage mutation carries the whole styled document across
            // (the characters were just replaced anyway). Same text (font/theme change,
            // Writing Tools undo): write the same runs in place instead, so no character
            // edit resets the selection, spelling markers or undo state.
            withStorageMutation {
                textView.textStorage?.beginEditing()
                if textChanged {
                    textView.textStorage?.setAttributedString(built)
                } else {
                    built.enumerateAttributes(in: fullRange, options: []) { attrs, range, _ in
                        textView.textStorage?.setAttributes(attrs, range: range)
                    }
                }
                textView.textStorage?.endEditing()
            }

            textView.typingAttributes = TextStylingService.makeBaseTypingAttributes(
                font: baseFont,
                paragraphStyle: paragraph,
                theme: configuration.theme,
            )

            if let tlm = textView.textLayoutManager {
                if invalidateLayout {
                    tlm.invalidateLayout(for: tlm.documentRange)
                }
                tlm.ensureLayout(for: tlm.documentRange)
                runtime.send(.layoutEnsured)
            }

            // The re-entrant textViewDidChangeSelection was suppressed for this rebuild
            // (isMutatingStorage), so replay its selection-derived side effects that
            // nothing else runs afterwards: spell/grammar/quote toggles and the
            // bold/italic selection state for the loaded caret. Also seed the selection
            // bookkeeping the next real selection change diffs against, so it starts
            // from the loaded document instead of the previous one's stale caret.
            // Active Writing Tools skips it, as the handler itself would.
            let finalSelection = textView.selectedRange()
            observe(textView)
            runtime.send(RebuiltDocument(
                activeTokens: caret.activeTokens,
                caret: caret.context,
                fences: FenceCensus(in: nsDisplay),
                selection: TextSpan(finalSelection),
            ))
            if !session.writingTools.isActive {
                updateAutocorrectSettings(
                    textView,
                    caretLocation: finalSelection.location,
                    codeTokens: parsed.codeTokens,
                    latexTokens: parsed.latexTokens,
                    allTokens: parsed.tokens,
                )
                // Last, because a host may answer the notification by editing the document.
                updateSelectionStates(in: nsDisplay, range: finalSelection)
            }

            runtime.send(.replay)
            if let native = textView as? NativeTextView {
                native.scheduleComponentOverlayUpdate()
                native.scheduleTableOverlayUpdate()
                native.scheduleAnnotationOverlayReposition()
            }
            runtime.present(PresentationWork(controller: true))
        }

        /// Image, preview-card and component sizes and alignment depend on the column width;
        /// restyle those paragraphs once the width has settled (debounced for live resize).
        func restyleWidthDependentParagraphs(in textView: NSTextView) {
            let text = textView.string
            let tokens = parsedDocument(for: text).tokens
            let ns = text as NSString
            let paragraphs = tokens.indices
                .filter { index in
                    let token = tokens[index]
                    return token.kind == .imageLink || token.kind == .frontmatter
                        || (token.kind == .link && token.markerRanges.count > 4)
                        || (token.kind.isDirective && registeredComponent(at: index, in: ns, tokens: tokens) != nil)
                }
                .map { ns.paragraphRange(for: tokens[$0].range) }
            guard !paragraphs.isEmpty else { return }
            restyleParagraphs(paragraphs, in: textView)
        }

        func applyRestyle(
            activeTokens: Set<Int>,
            paragraphs: [NSRange],
            showsCaret: Bool,
            tokens: [MarkdownToken],
            to textView: NativeTextView,
        ) {
            let (baseFont, paragraphStyle) = TextStylingService.makeBaseFontAndStyle(
                fontName: fontName,
                fontSize: fontSize,
                layoutBridge: layoutBridge,
                configuration: configuration,
            )

            textView.needsFullLayoutOnClamp = true
            TextStylingService.restyle(
                textView: textView,
                layoutBridge: layoutBridge,
                paragraphCandidates: paragraphs,
                baseFont: baseFont,
                paragraphStyle: paragraphStyle,
                caretLocation: styledCaretLocation(in: textView, showsCaret: showsCaret),
                activeTokenIndices: activeTokens,
                precomputedTokens: tokens,
                components: styledComponents(
                    active: activeTokens,
                    in: textView,
                    paragraphs: paragraphs,
                    tokens: tokens,
                ),
                configuration: configuration,
            )
            // Reconcile overlays after layout settles.
            textView.scheduleComponentOverlayUpdate()
            textView.scheduleTableOverlayUpdate()
            textView.scheduleAnnotationOverlayReposition()
        }

        func documentTokens(in textView: NSTextView) -> [MarkdownToken] {
            parsedDocument(for: textView.string).tokens
        }

        /// Parse of `text`, which must be the text view's current text (every caller
        /// passes `textView.string`).
        func parsedDocument(for text: String) -> ParsedDocument {
            let length = (text as NSString).length
            let storage = textView?.textStorage
            storageEdits.track(storage)
            if let cachedParsedDocument, cachedParsedLength == length {
                // O(1) hit: no character edit reached the storage since the cached parse.
                if storageEdits.tracks(storage), cachedParseGeneration == storageEdits.generation {
                    return cachedParsedDocument
                }
                // Edited (or untracked) but possibly identical text, e.g. a rebuild that
                // re-set the same string: confirm with NSString.isEqual, a UTF-16 compare,
                // instead of the bridged Swift `==` (Unicode-normalizing, ~10x slower).
                if let cachedParsedText, (cachedParsedText as NSString).isEqual(to: text) {
                    cachedParseGeneration = storageEdits.generation
                    return cachedParsedDocument
                }
            }

            let tokens = MarkdownTokenizer.parseTokensViaAST(in: text)
            var codeTokens: [MarkdownToken] = []
            var latexTokens: [MarkdownToken] = []
            var blockLatexTokens: [MarkdownToken] = []

            codeTokens.reserveCapacity(tokens.count / 2)
            latexTokens.reserveCapacity(tokens.count / 4)
            blockLatexTokens.reserveCapacity(tokens.count / 4)

            for token in tokens {
                switch token.kind {
                case .blockLatex:
                    blockLatexTokens.append(token)
                case .codeBlock, .inlineCode:
                    codeTokens.append(token)
                case .inlineLatex:
                    latexTokens.append(token)
                default:
                    break
                }
            }

            let parsed = ParsedDocument(
                blockLatexTokens: blockLatexTokens,
                codeTokens: codeTokens,
                latexTokens: latexTokens,
                tokens: tokens,
            )
            cachedParsedText = text
            cachedParsedLength = length
            cachedParseGeneration = storageEdits.generation
            cachedParsedDocument = parsed
            return parsed
        }
    }

#endif
