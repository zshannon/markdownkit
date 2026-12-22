//
//  MarkdownInputHandler.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 18.02.26.
//

// Handles Markdown typing shortcuts, like continuing lists and keeping block
// LaTeX on its own line while you type.
#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

@MainActor
enum MarkdownInputHandler {
    static func handleListInsertion(
        textView: PlatformTextView,
        affectedCharRange: NSRange,
        replacementString: String?,
        codeTokens: [MarkdownToken]? = nil,
    ) -> Bool {
        MarkdownLists.handleInsertion(textView: textView, affectedCharRange: affectedCharRange,
                                      replacementString: replacementString, codeTokens: codeTokens)
    }

    // MARK: - Block LaTeX Auto-Wrap

    private static func insertTextProgrammatically(
        _ textView: PlatformTextView,
        text: String,
        at range: NSRange,
        cursorAfter: Int,
    ) {
        textView.mdReplace(range, with: text)
        textView.setSelectedRange(NSRange(location: cursorAfter, length: 0))
    }

    /// Keeps block LaTeX ($$...$$) on its own line by inserting newlines; returns true if handled.
    static func handleBlockLatexAutoWrap(
        textView: PlatformTextView,
        affectedCharRange: NSRange,
        replacementString: String?,
        blockLatexTokens: [MarkdownToken]? = nil,
    ) -> Bool {
        let resolvedTokens: [MarkdownToken] = if let blockLatexTokens {
            blockLatexTokens
        } else {
            MarkdownTokenizer.parseTokensViaAST(in: textView.string).filter { $0.kind == .blockLatex }
        }
        return handleBlockAutoWrap(textView: textView, affectedCharRange: affectedCharRange,
                                   replacementString: replacementString, tokens: resolvedTokens)
    }

    /// Shared auto-wrap logic: ensures a block-level token stays on its own line.
    static func handleBlockAutoWrap(
        textView: PlatformTextView,
        affectedCharRange: NSRange,
        replacementString: String?,
        tokens: [MarkdownToken],
    ) -> Bool {
        guard let replacement = replacementString,
              !replacement.isEmpty,
              replacement != "\n" else { return false }

        let text = textView.string as NSString
        // The ends of the text count as line breaks.
        func isLineBreak(_ location: Int) -> Bool {
            location < 0 || location >= text.length || text.character(at: location) == 0x0A
        }

        for token in tokens {
            let tokenEnd = NSMaxRange(token.range)

            // Typing right after closing marker
            if affectedCharRange.location == tokenEnd {
                // Only an empty line is free to take the text.
                if tokenEnd < text.length, isLineBreak(tokenEnd), isLineBreak(tokenEnd + 1) {
                    insertTextProgrammatically(textView, text: replacement,
                                               at: NSRange(location: tokenEnd + 1, length: 0),
                                               cursorAfter: tokenEnd + 1 + replacement.utf16.count)
                } else {
                    insertTextProgrammatically(textView, text: "\n" + replacement,
                                               at: affectedCharRange,
                                               cursorAfter: affectedCharRange.location + 1 + replacement.utf16.count)
                }
                return true
            }

            // Typing right before opening marker
            if affectedCharRange.location == token.range.location {
                if token.range.location > 0, isLineBreak(token.range.location - 1),
                   isLineBreak(token.range.location - 2)
                {
                    insertTextProgrammatically(textView, text: replacement,
                                               at: NSRange(location: token.range.location - 1, length: 0),
                                               cursorAfter: token.range.location - 1 + replacement.utf16.count)
                } else {
                    insertTextProgrammatically(textView, text: replacement + "\n",
                                               at: affectedCharRange,
                                               cursorAfter: affectedCharRange.location + replacement.utf16.count)
                }
                return true
            }
        }

        return false
    }
}
