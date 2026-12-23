#if os(iOS) || os(visionOS)
//
    //  MarkdownUICoordinator.swift
    //  MarkdownEngine
//
    //  UITextViewDelegate glue for the UIKit editor. Mirrors the restyle
    //  scoping of the AppKit coordinator (`+TextDelegate`, `+Restyling`):
    //  re-tokenize the document, recompute which tokens the caret activates,
    //  and restyle only the paragraphs whose presentation can have changed.
//

    import SwiftUI
    import UIKit

    @MainActor
    public final class MarkdownUICoordinator: NSObject, UITextViewDelegate {
        var componentRegistry: MarkdownComponentRegistry?
        var configuration: MarkdownEditorConfiguration = .default
        var editorView: MarkdownUITextView? { textView }
        var fallbackController: MarkdownEditorController?
        var fontName: String
        var fontSize: CGFloat
        /// The storage is being changed by the engine, whose delegate echoes carry no user edit.
        var isMutatingStorage = false
        /// Images and link previews last styled; a change restyles the document.
        var lastContentFingerprint: AnyHashable?
        var lastSyncedText: String
        var onLinkClick: ((String) -> Void)?
        /// The native text last offered to the binding, and the storage generation it was read at.
        var publication: (revision: UInt64, text: String)?
        private(set) lazy var runtime = MarkdownEditorRuntime(host: self, platform: .current)
        /// Character-edit generation of the text view's storage: token-cache hits
        /// in O(1) instead of an O(doc) string compare per call (several per
        /// keystroke). (Adapted from swift-markdown-engine #96.)
        let storageEdits = TextStorageEditCounter()
        @Binding var text: String
        weak var textView: MarkdownUITextView?
        /// The view value SwiftUI last updated with, applied once the pipe has judged its document.
        var wrapper: NativeTextViewWrapper?
        var wtPostUndoSnapshot: String?
        var wtUndoObserver: NotificationObservers?

        private var cachedTokens: (text: String, length: Int, generation: UInt64, tokens: [MarkdownToken])?
        init(text: Binding<String>, fontName: String, fontSize: CGFloat) {
            _text = text
            self.fontName = fontName
            self.fontSize = fontSize
            lastSyncedText = text.wrappedValue
        }

        // MARK: Tokens

        /// Tokens of `text`, which must be `tv`'s current text.
        func tokens(for text: String, in tv: UITextView) -> [MarkdownToken] {
            storageEdits.track(tv.textStorage)
            let length = (text as NSString).length
            if let cachedTokens, cachedTokens.length == length {
                if cachedTokens.generation == storageEdits.generation { return cachedTokens.tokens }
                // Edited but possibly identical text: a UTF-16 compare, not the
                // Unicode-normalizing Swift `==`.
                if (cachedTokens.text as NSString).isEqual(to: text) {
                    self.cachedTokens?.generation = storageEdits.generation
                    return cachedTokens.tokens
                }
            }
            let tokens = MarkdownTokenizer.parseTokensViaAST(in: text)
            cachedTokens = (text, length, storageEdits.generation, tokens)
            return tokens
        }

        private func baseFontAndStyle(_ tv: MarkdownUITextView) -> (PlatformFont, NSMutableParagraphStyle) {
            let (font, style) = TextStylingService.makeBaseFontAndStyle(
                fontName: fontName, fontSize: fontSize,
                layoutBridge: tv.layoutBridge, configuration: configuration,
            )
            return (font, style)
        }

        private func hasActiveCaret(_ tv: MarkdownUITextView) -> Bool {
            tv.isEditable && tv.isFirstResponder
        }

        func documentTokens(in view: UITextView) -> [MarkdownToken] {
            tokens(for: view.string, in: view)
        }

        // MARK: Full rebuild

        /// Replaces the contents with `text` (if different) and styles the whole document.
        func load(_ text: String, into tv: MarkdownUITextView, syncsBindingBaseline: Bool = true) {
            textView = tv
            if syncsBindingBaseline {
                lastSyncedText = text
                runtime.send(.baseline)
            }
            let changed = !(tv.string as NSString).isEqual(to: text)
            // Wherever UIKit leaves a caret it was dragging, that was in the old text.
            withStorageMutation { tv.cancelCaretDrag() }
            if changed {
                withStorageMutation {
                    tv.text = text
                    tv.selectedRange = NSRange(location: 0, length: 0)
                    // The new text takes on the attributes of the old one's first character.
                    tv.textStorage.removeAttribute(
                        .componentID,
                        range: NSRange(location: 0, length: tv.textStorage.length),
                    )
                }
            }
            rebuildAll(tv, revealed: changed ? RevealedSource() : session.revealed)
            runtime.present(PresentationWork(controller: true))
        }

        /// Shows `text` once a Writing Tools session is over. Restoring an undo is no
        /// document write, so the pipe has not reset its table session.
        func reload(_ text: String, in view: MarkdownUITextView, syncsBindingBaseline: Bool) {
            if !(view.string as NSString).isEqual(to: text) {
                view.removeAllTableOverlays()
                runtime.send(ComponentIntent.conceal)
                runtime.send(TableIntent.concealTable)
            }
            load(text, into: view, syncsBindingBaseline: syncsBindingBaseline)
        }

        /// `revealed` is what to keep showing as Markdown, and `held` what a drag keeps styled. Callers pass
        /// them because a change they just sent may still be queued behind the turn that called them.
        func rebuildAll(_ tv: MarkdownUITextView, held: StyledCaret? = nil, revealed: RevealedSource) {
            let (baseFont, paragraph) = baseFontAndStyle(tv)
            tv.baseFont = baseFont
            tv.configuration = configuration
            let string = tv.string
            let ns = string as NSString
            let full = NSRange(location: 0, length: ns.length)
            let tokens = tokens(for: string, in: tv)
            let caret = styledCaret(
                held: held, in: string, revealed: revealed, selection: tv.selectedRange,
                showsCaret: hasActiveCaret(tv), tokens: tokens,
            )

            let baseAttrs: [NSAttributedString.Key: Any] = [
                .font: baseFont,
                .foregroundColor: configuration.theme.bodyText,
                .paragraphStyle: paragraph,
            ]
            let ranges = MarkdownStyler.styleAttributes(
                text: string,
                fontName: fontName,
                fontSize: fontSize,
                layoutBridge: tv.layoutBridge,
                caretLocation: caret.context?.location ?? -1,
                activeTokenIndices: caret.activeTokens,
                precomputedTokens: tokens,
                components: styledComponents(active: caret.activeTokens, in: tv, tokens: tokens),
                configuration: configuration,
            )
            // Write each character range once, left to right, with one complete
            // attribute dict per run: overlapping per-range writes re-split the run
            // array and intern an intermediate dict per call, which goes quadratic on
            // large notes. (Ported from swift-markdown-engine #107.)
            let runs = MarkdownStyler.flattenedRuns(ranges, base: baseAttrs, documentLength: full.length)
            let storage = tv.textStorage
            withStorageMutation {
                storage.beginEditing()
                storage.setAttributes(baseAttrs, range: full)
                for (range, attrs) in runs {
                    storage.setAttributes(attrs, range: range)
                }
                storage.endEditing()
            }

            tv.typingAttributes = TextStylingService.makeBaseTypingAttributes(
                font: baseFont, paragraphStyle: paragraph, theme: configuration.theme,
            )
            if let tlm = tv.textLayoutManager {
                tlm.invalidateLayout(for: tlm.documentRange)
            }
            // Once the styling is in, because an observer may answer the session by editing.
            observe(tv)
            runtime.send(RebuiltDocument(
                activeTokens: caret.activeTokens,
                caret: caret.context,
                fences: FenceCensus(in: ns),
                selection: TextSpan(tv.selectedRange),
            ))
            tv.setNeedsLayout()
            tv.scheduleComponentOverlayUpdate()
            tv.scheduleTableOverlayUpdate()
            tv.scheduleAnnotationOverlayReposition()
        }

        // MARK: Scoped restyle

        func applyRestyle(
            activeTokens: Set<Int>,
            paragraphs: [NSRange],
            showsCaret: Bool,
            tokens: [MarkdownToken],
            to tv: MarkdownUITextView,
        ) {
            let (baseFont, paragraphStyle) = baseFontAndStyle(tv)
            TextStylingService.restyle(
                textView: tv,
                layoutBridge: tv.layoutBridge,
                paragraphCandidates: paragraphs,
                baseFont: baseFont,
                paragraphStyle: paragraphStyle,
                caretLocation: styledCaretLocation(in: tv, showsCaret: showsCaret),
                activeTokenIndices: activeTokens,
                precomputedTokens: tokens,
                components: styledComponents(active: activeTokens, in: tv, paragraphs: paragraphs, tokens: tokens),
                configuration: configuration,
            )
            tv.scheduleComponentOverlayUpdate()
            tv.scheduleTableOverlayUpdate()
            tv.scheduleAnnotationOverlayReposition()
        }

        /// Only the AppKit wrapper restyles for width on its own. UIKit rebuilds on layout.
        func restyleWidthDependentParagraphs(in _: MarkdownUITextView) {}

        /// The UIKit wrapper offers no code block subscription.
        func deliverCodeBlocks() {}
        func measureCodeBlocks(ensuresLayout _: Bool, in _: MarkdownUITextView) {}

        // MARK: UITextViewDelegate

        public func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange,
                             replacementText: String) -> Bool
        {
            guard let tv = textView as? MarkdownUITextView, !isMutatingStorage else { return true }
            if session.writingTools.isActive {
                runtime.send(.editWritingTools(length: replacementText.utf16.count))
                return true
            }
            let span = TextSpan(length: replacementText.utf16.count, location: range.location)
            if tv.undoManager?.isUndoing == true || tv.undoManager?.isRedoing == true {
                runtime.send(.prepare(activeTokens: nil, span: span))
                return true
            }
            guard tv.permitsEditAroundComponents(range, replacement: replacementText) else { return false }
            let string = tv.string
            let tokens = tokens(for: string, in: tv)
            let activeTokens = activeIndices(
                in: string as NSString, revealed: session.revealed, selection: tv.selectedRange, tokens: tokens,
            )
            runtime.send(.prepare(activeTokens: activeTokens, span: span))
            if MarkdownInputHandler.handleBlockLatexAutoWrap(
                textView: tv, affectedCharRange: range, replacementString: replacementText,
                blockLatexTokens: tokens.filter { $0.kind == .blockLatex },
            ) { textChanged(tv); return false }
            if !MarkdownInputHandler.handleListInsertion(
                textView: tv, affectedCharRange: range, replacementString: replacementText,
                codeTokens: tokens.filter { $0.kind == .codeBlock || $0.kind == .inlineCode },
            ) {
                textChanged(tv)
                return false
            }
            return true
        }

        public func textViewDidChange(_ textView: UITextView) {
            (textView as? MarkdownUITextView)?.markerBar.textDidChange()
            guard let tv = textView as? MarkdownUITextView, !isMutatingStorage else { return }
            textChanged(tv)
        }

        func updateTextBinding(_ binding: Binding<String>) {
            _text = binding
        }

        @available(visionOS 2.4, *)
        public func textViewWritingToolsWillBegin(_ textView: UITextView) {
            beginWritingTools(in: textView)
        }

        @available(visionOS 2.4, *)
        public func textViewWritingToolsDidEnd(_: UITextView) {
            endWritingTools()
        }

        /// Syncs and restyles after any text mutation (typed, programmatic, or undo).
        func textChanged(_ tv: MarkdownUITextView, defersPublication: Bool = false) {
            guard tv.markedTextRange == nil else { return }
            syncNative(deferred: defersPublication, in: tv)

            let ns = tv.string as NSString
            let caret = NSRange(location: min(tv.selectedRange.location, ns.length), length: 0)
            observe(tv)
            runtime.send(.commit(
                facts: restyleFacts(in: tv, selection: caret, tokens: documentTokens(in: tv)),
                fallback: TextSpan(caret),
                fences: FenceCensus(in: ns),
            ))
        }

        func settleEdit(in tv: MarkdownUITextView) {
            tv.editorController?.refreshBlockStyle(tokens: documentTokens(in: tv))
        }

        /// Runs after the restyle, since a table just written changes height with it.
        func settleSelection(in tv: MarkdownUITextView, previous _: NSRange?, revealsCaret: Bool) {
            if revealsCaret { tv.scrollRangeToVisible(tv.selectedRange) }
        }

        public func textViewDidBeginEditing(_ textView: UITextView) {
            runtime.observe(isFocused: true)
            // A finger held on the text focuses it and goes on to drag the caret.
            guard let tv = textView as? MarkdownUITextView, tv.markedTextRange == nil,
                  !tv.followCaretDrag() else { return }
            focusChanged(in: tv)
        }

        public func textViewDidEndEditing(_ textView: UITextView) {
            runtime.observe(isFocused: false)
            guard let tv = textView as? MarkdownUITextView else { return }
            // UIKit doesn't end the drag of a keyboard that goes away.
            tv.cancelCaretDrag()
            tv.markerBar.hide()
            runtime.send(ComponentIntent.conceal)
            runtime.send(TableIntent.concealTable)
            focusChanged(in: tv)
        }

        private func focusChanged(in tv: MarkdownUITextView) {
            guard !isMutatingStorage else { return }
            let selection = tv.selectedRange
            observe(tv)
            runtime.send(.focus(
                facts: restyleFacts(in: tv, selection: selection, tokens: documentTokens(in: tv)),
                spans: selection.length > 0 ? [TextSpan(selection)] : [],
            ))
        }

        public func textViewDidChangeSelection(_ textView: UITextView) {
            guard let tv = textView as? MarkdownUITextView else { return }
            tv.markerBar.selectionDidChange()
            guard !isMutatingStorage, !session.writingTools.isActive else { return }
            tv.editorController?.refreshBlockStyle()
            // Revealing / collapsing source above a table moves it.
            tv.scheduleTableOverlayUpdate()
            guard tv.markedTextRange == nil else { return }
            observe(tv)
            runtime.send(selectionChange(
                in: tv, interaction: tv.followCaretDrag() ? .drag : .other, tokens: documentTokens(in: tv),
            ))
        }

        // MARK: Tables

        /// Syncs and restyles after the engine itself changed `range` (a table
        /// write-back, a file drop): those edits carry no typed edited range.
        func programmaticEditDidChange(
            defersPublication: Bool = false, in tv: MarkdownUITextView, range: NSRange,
        ) {
            textChanged(tv, defersPublication: defersPublication)
            // Formulas in other tables may read the edited one.
            restyleParagraphs(
                [range] + MarkdownFormulas.dependentTableParagraphs(in: tv.string, excluding: range), in: tv,
            )
        }

        /// Shows the table starting at `location` as raw markdown with the caret in it.
        func revealTableSource(at location: Int, in tv: MarkdownUITextView) {
            tv.becomeFirstResponder()
            tv.selectedRange = NSRange(location: location, length: 0)
            refreshTable(at: location, in: tv)
        }

        public func textView(
            _: UITextView,
            primaryActionFor textItem: UITextItem,
            defaultAction: UIAction,
        ) -> UIAction? {
            guard case let .link(url) = textItem.content, let onLinkClick else { return defaultAction }
            return UIAction { _ in onLinkClick(url.absoluteString) }
        }
    }
#endif
