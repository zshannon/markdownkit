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
    func updateCodeBlockSelection(textView: NSTextView, tokens: [MarkdownToken]? = nil) {
        if let tokens = tokens {
            cachedCodeBlockTokens = tokens.enumerated()
                .filter { $0.element.kind == .codeBlock }
                .map { (index: $0.offset, token: $0.element) }
        }
        guard !isRebuildingDocument, let onCodeBlockSelectionChange else { return }
        guard !cachedCodeBlockTokens.isEmpty, let textContainer = textView.textContainer else {
            guard lastCodeBlockSelections != [] else { return }
            lastCodeBlockSelections = []
            onCodeBlockSelectionChange([])
            return
        }

        let fullText = textView.string
        let nsText = fullText as NSString
        let scrollOffset = textView.enclosingScrollView?.contentView.bounds.origin ?? .zero

        // One-shot full-document layout per document; fixes stale Y from TextKit 2's lazy layout without per-update cost.
        // Not on open: `rebuildTextStorageAndStyle` claims the flag up front, its own ensureLayout is this one.
        if !didEnsureLayoutForCurrentDocument, let tlm = textView.textLayoutManager {
            tlm.ensureLayout(for: tlm.documentRange)
            didEnsureLayoutForCurrentDocument = true
        }

        let selections: [CodeBlockSelection] = cachedCodeBlockTokens.compactMap { originalIndex, token in
            guard !activeTokenIndices.contains(originalIndex) else { return nil }
            // Cached tokens can be stale for one async hop after a document swap
            // (shorter new text, queued update still holding the old parse). Skip
            // out-of-bounds tokens; the next parse refreshes the cache.
            guard NSMaxRange(token.range) <= nsText.length,
                  NSMaxRange(token.contentRange) <= nsText.length else { return nil }
            guard var boundingRect = textView.viewRect(forCharacterRange: token.range, using: layoutBridge) else { return nil }

            boundingRect.origin.x = textView.frame.origin.x + textView.textContainerOrigin.x - scrollOffset.x
            boundingRect.size.width = textContainer.containerSize.width

            return CodeBlockSelection(
                code: nsText.substring(with: token.contentRange),
                id: originalIndex,
                language: MarkdownTokenizer.extractLanguage(from: token, in: fullText),
                rect: boundingRect
            )
        }

        guard selections != lastCodeBlockSelections else { return }
        lastCodeBlockSelections = selections
        onCodeBlockSelectionChange(selections)
    }
}

#endif
