#if os(macOS)
//
    //  NativeTextViewCoordinator+CodeBlocks.swift
    //  MarkdownEngine
//
    //  Created by Luca Chen on 16.03.26.
//
    //  Tracks code-block selections in the document so the host can render the
    //  small "copy code" button overlay on top of every fenced code block. Skips
    //  blocks the caret is currently inside (`activeTokenIndices`) to avoid the
    //  button overlapping the cursor while editing.
//

    import AppKit

    extension NativeTextViewCoordinator {
        func cacheCodeBlocks(_ tokens: [MarkdownToken]) {
            cachedCodeBlockTokens = tokens.enumerated().compactMap { index, token in
                token.kind == .codeBlock ? (index, token) : nil
            }
        }

        func scheduleCodeBlockSelection(tokens: [MarkdownToken]? = nil) {
            if let tokens { cacheCodeBlocks(tokens) }
            runtime.send(.request)
        }

        func updateCodeBlockSelection(tokens: [MarkdownToken]? = nil) {
            if let tokens { cacheCodeBlocks(tokens) }
            runtime.send(.measure)
        }

        /// The payload stays here. Only the result of comparing it reaches the pipe.
        func measureCodeBlocks(ensuresLayout: Bool, in textView: NSTextView) {
            let ensuresLayout = ensuresLayout && !cachedCodeBlockTokens.isEmpty
            if ensuresLayout, let tlm = textView.textLayoutManager { tlm.ensureLayout(for: tlm.documentRange) }
            measuredCodeBlockSelections = codeBlockSelections(in: textView)
            runtime.send(.codeBlocksMeasured(
                changed: measuredCodeBlockSelections != lastCodeBlockSelections, ensuredLayout: ensuresLayout,
            ))
        }

        func deliverCodeBlocks() {
            lastCodeBlockSelections = measuredCodeBlockSelections
            onCodeBlockSelectionChange?(measuredCodeBlockSelections)
        }

        private func codeBlockSelections(in textView: NSTextView) -> [CodeBlockSelection] {
            guard !cachedCodeBlockTokens.isEmpty, let textContainer = textView.textContainer else { return [] }
            let fullText = textView.string
            let nsText = fullText as NSString
            let scrollOffset = textView.enclosingScrollView?.contentView.bounds.origin ?? .zero

            let activeTokens = session.activeTokens
            return cachedCodeBlockTokens.compactMap { originalIndex, token in
                guard !activeTokens.contains(originalIndex) else { return nil }
                // Cached tokens can be stale for one async hop after a document swap
                // (shorter new text, queued update still holding the old parse). Skip
                // out-of-bounds tokens; the next parse refreshes the cache.
                guard NSMaxRange(token.range) <= nsText.length,
                      NSMaxRange(token.contentRange) <= nsText.length,
                      var boundingRect = textView.viewRect(forCharacterRange: token.range, using: layoutBridge)
                else { return nil }

                boundingRect.origin.x = textView.frame.origin.x + textView.textContainerOrigin.x - scrollOffset.x
                boundingRect.size.width = textContainer.containerSize.width

                return CodeBlockSelection(
                    code: nsText.substring(with: token.contentRange),
                    id: originalIndex,
                    language: MarkdownTokenizer.extractLanguage(from: token, in: fullText),
                    rect: boundingRect,
                )
            }
        }
    }

#endif
