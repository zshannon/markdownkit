#if os(macOS)
//
    //  NativeTextView+SpellingPolicy.swift
    //  MarkdownEngine
//
    //  Created by Luca Chen on 16.03.26.
//
    //  Spell-check suppression inside code spans, code blocks, LaTeX, and other
    //  coordinator-flagged tokens — anything that should be exempt from the
    //  default underline pass.
//

    import AppKit

    extension NativeTextView {
        override func setSpellingState(_ value: Int, range charRange: NSRange) {
            let coordinator = delegate as? NativeTextViewCoordinator
            if value != 0 {
                if string.contains("`") {
                    let inCode = coordinator?.isInsideCode(range: charRange, in: string)
                        ?? MarkdownDetection.isInsideCodeBlock(range: charRange, in: string)
                    if inCode {
                        return
                    }
                }
                if string.contains("$") {
                    let inLatex = coordinator?.isInsideLatex(location: charRange.location, in: string)
                        ?? MarkdownDetection.isInsideLatex(location: charRange.location, in: string)
                    if inLatex {
                        return
                    }
                }
                let inSpellcheckSuppressedToken = coordinator?.isInsideSpellcheckSuppressedToken(
                    range: charRange,
                    in: string,
                ) ?? false
                if inSpellcheckSuppressedToken {
                    return
                }
                // The words of a component's source are hidden, or no prose.
                if charRange.location < (textStorage?.length ?? 0),
                   textStorage?.attribute(.componentID, at: charRange.location, effectiveRange: nil) != nil
                {
                    return
                }
            }
            super.setSpellingState(value, range: charRange)
        }
    }

#endif
