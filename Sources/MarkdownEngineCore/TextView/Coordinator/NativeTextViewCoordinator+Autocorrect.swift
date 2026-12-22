#if os(macOS)
//
    //  NativeTextViewCoordinator+Autocorrect.swift
    //  MarkdownEngine
//
    //  Created by Luca Chen on 16.03.26.
//
    //  Toggles AppKit's auto-correct, spell-check, grammar-check and quote
    //  substitution off when the caret enters tokens where those features are
    //  unwanted (code blocks, LaTeX, links, the attributes of a directive). The decision is cached so it only
    //  fires when the state actually changes.
//

    import AppKit

    extension NativeTextViewCoordinator {
        func updateAutocorrectSettings(
            _ textView: NSTextView,
            caretLocation: Int,
            codeTokens: [MarkdownToken]? = nil,
            latexTokens: [MarkdownToken]? = nil,
            allTokens: [MarkdownToken]? = nil,
        ) {
            // Prefer precomputed tokens to avoid the expensive textView.string bridge on long docs.
            let inCode: Bool = if let codeTokens {
                MarkdownDetection.isInsideCodeBlock(location: caretLocation, codeTokens: codeTokens)
            } else {
                MarkdownDetection.isInsideCodeBlock(location: caretLocation, in: textView.string)
            }
            let inLatex: Bool = if let latexTokens {
                MarkdownDetection.isInsideLatex(location: caretLocation, latexTokens: latexTokens)
            } else {
                MarkdownDetection.isInsideLatex(location: caretLocation, in: textView.string)
            }
            let inSpellcheckSuppressedToken: Bool = if let allTokens {
                allTokens.contains { token in
                    (token.kind == .link || token.kind == .imageLink)
                        && NSLocationInRange(caretLocation, token.range)
                }
            } else {
                isInsideSpellcheckSuppressedToken(location: caretLocation, in: textView.string)
            }
            // Curly quotes would end up in the value of `{title="x"}`, which isn't a token until its brace closes.
            let inAttributes = MarkdownDirective.isInAttributes(at: caretLocation, in: textView.string as NSString)
            let shouldDisableSpelling = inAttributes || inCode || inLatex || inSpellcheckSuppressedToken

            if cachedSpellingDisabled == shouldDisableSpelling {
                return
            }
            cachedSpellingDisabled = shouldDisableSpelling

            // Inside a suppress zone (code/LaTeX/link), force everything off.
            // Outside, restore to the user's preference — captured via the toggle
            // overrides in `NativeTextView+SpellingToggles.swift` — so a manual
            // "off" survives caret movement through suppress zones.
            textView.isAutomaticSpellingCorrectionEnabled = shouldDisableSpelling
                ? false
                : userPrefersAutomaticSpellingCorrection
            textView.isContinuousSpellCheckingEnabled = shouldDisableSpelling
                ? false
                : userPrefersContinuousSpellChecking
            textView.isGrammarCheckingEnabled = shouldDisableSpelling
                ? false
                : userPrefersGrammarChecking
            textView.isAutomaticQuoteSubstitutionEnabled = !shouldDisableSpelling
            textView.isAutomaticDashSubstitutionEnabled = false
        }

        func isInsideCode(range: NSRange, in text: String) -> Bool {
            let parsed = parsedDocument(for: text)
            return MarkdownDetection.isInsideCodeBlock(range: range, codeTokens: parsed.codeTokens)
        }

        func isInsideLatex(location: Int, in text: String) -> Bool {
            let parsed = parsedDocument(for: text)
            if MarkdownDetection.isInsideLatex(location: location, latexTokens: parsed.latexTokens) {
                return true
            }
            return MarkdownDetection.isInsideLatex(location: location, latexTokens: parsed.blockLatexTokens)
        }

        func isInsideSpellcheckSuppressedToken(location: Int, in text: String) -> Bool {
            let parsed = parsedDocument(for: text)
            return parsed.tokens.contains { token in
                guard token.kind == .link || token.kind == .imageLink else {
                    return false
                }
                return NSLocationInRange(location, token.range)
            }
        }

        func isInsideSpellcheckSuppressedToken(range: NSRange, in text: String) -> Bool {
            let parsed = parsedDocument(for: text)
            return parsed.tokens.contains { token in
                guard token.kind == .link || token.kind == .imageLink else {
                    return false
                }
                return NSIntersectionRange(token.range, range).length > 0
            }
        }
    }

#endif
