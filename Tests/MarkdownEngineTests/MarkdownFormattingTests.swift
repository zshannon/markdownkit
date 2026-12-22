//
//  MarkdownFormattingTests.swift
//

import Foundation
@testable import MarkdownEngineCore
import Testing

@Suite("Formatting commands")
struct MarkdownFormattingTests {
    private func apply(_ edit: MarkdownFormattingEdit, to text: String) -> (String, NSRange) {
        ((text as NSString).replacingCharacters(in: edit.range, with: edit.replacement), edit.selection)
    }

    @Test func boldWrapsAndUnwrapsTheSelection() {
        let text = "make this bold"
        let wrapped = apply(
            MarkdownFormatting.toggle(.bold, in: text, selection: NSRange(location: 10, length: 4)),
            to: text,
        )
        #expect(wrapped.0 == "make this **bold**")
        #expect(wrapped.1 == NSRange(location: 12, length: 4))
        let unwrapped = apply(MarkdownFormatting.toggle(.bold, in: wrapped.0, selection: wrapped.1), to: wrapped.0)
        #expect(unwrapped.0 == text)
        #expect(unwrapped.1 == NSRange(location: 10, length: 4))
    }

    @Test func caretInAWordWrapsTheWord() {
        let text = "a word here"
        let result = apply(
            MarkdownFormatting.toggle(.italic, in: text, selection: NSRange(location: 4, length: 0)),
            to: text,
        )
        #expect(result.0 == "a *word* here")
        #expect(result.1 == NSRange(location: 5, length: 0))
    }

    @Test func caretOnSpaceInsertsAnEmptyPair() {
        let text = "a  b"
        let result = apply(
            MarkdownFormatting.toggle(.code, in: text, selection: NSRange(location: 2, length: 0)),
            to: text,
        )
        #expect(result.0 == "a `` b")
        #expect(result.1 == NSRange(location: 3, length: 0))
    }

    @Test func italicDoesNotUnwrapBold() {
        let text = "**x**"
        let result = apply(
            MarkdownFormatting.toggle(.italic, in: text, selection: NSRange(location: 2, length: 1)),
            to: text,
        )
        #expect(result.0 == "***x***")
    }

    @Test func selectionIncludingMarkersUnwraps() {
        let text = "~~gone~~"
        let result = apply(
            MarkdownFormatting.toggle(.strikethrough, in: text, selection: NSRange(location: 0, length: 8)),
            to: text,
        )
        #expect(result.0 == "gone")
    }

    @Test func highlightWrapsAndUnwraps() {
        let text = "a key word"
        let on = apply(MarkdownFormatting.toggle(.mark, in: text, selection: NSRange(location: 2, length: 3)), to: text)
        #expect(on.0 == "a ==key== word")
        let off = apply(MarkdownFormatting.toggle(.mark, in: on.0, selection: on.1), to: on.0)
        #expect(off.0 == text)
    }

    @Test func headingReplacesListPrefixAndToggles() {
        let text = "- item\nnext"
        let heading = apply(
            MarkdownFormatting.setBlock(.heading, in: text, selection: NSRange(location: 3, length: 0)),
            to: text,
        )
        #expect(heading.0 == "## item\nnext")
        #expect(heading.1 == NSRange(location: 4, length: 0))
        let body = apply(MarkdownFormatting.setBlock(.heading, in: heading.0, selection: heading.1), to: heading.0)
        #expect(body.0 == "item\nnext")
    }

    @Test func numberedListNumbersEveryLine() {
        let text = "a\nb\nc"
        let result = apply(
            MarkdownFormatting.setBlock(.numbered, in: text, selection: NSRange(location: 0, length: 5)),
            to: text,
        )
        #expect(result.0 == "1. a\n2. b\n3. c")
    }

    @Test func checklistKeepsIndentation() {
        let text = "\t- todo"
        let result = apply(
            MarkdownFormatting.setBlock(.task, in: text, selection: NSRange(location: 4, length: 0)),
            to: text,
        )
        #expect(result.0 == "\t- [ ] todo")
        #expect(MarkdownFormatting.blockStyle(at: 3, in: result.0) == .task)
    }

    @Test func blockStyleDetection() {
        let text = "# T\n### S\n> q\n3. n\nplain"
        #expect(MarkdownFormatting.blockStyle(at: 1, in: text) == .title)
        #expect(MarkdownFormatting.blockStyle(at: 5, in: text) == .subheading)
        #expect(MarkdownFormatting.blockStyle(at: 11, in: text) == .quote)
        #expect(MarkdownFormatting.blockStyle(at: 15, in: text) == .numbered)
        #expect(MarkdownFormatting.blockStyle(at: 20, in: text) == .body)
    }

    @Test func indentAndOutdent() {
        let text = "- a\n- b"
        let indented = apply(
            MarkdownFormatting.indent(true, in: text, selection: NSRange(location: 0, length: 7)),
            to: text,
        )
        #expect(indented.0 == "\t- a\n\t- b")
        let back = apply(MarkdownFormatting.indent(false, in: indented.0, selection: indented.1), to: indented.0)
        #expect(back.0 == text)
    }

    @Test func tableGoesOnItsOwnLines() {
        let text = "before"
        let result = apply(
            MarkdownFormatting.insertTable(in: text, selection: NSRange(location: 6, length: 0)),
            to: text,
        )
        #expect(result.0 == "before\n\n|     |     |\n|-----|-----|\n|     |     |\n|     |     |\n\n")
        #expect(MarkdownTable(source: String(result.0.dropFirst(8)).trimmingCharacters(in: .newlines)) != nil)
        #expect(result.1.location == 10)
    }
}

@Suite("Table cell editing helpers")
@MainActor
struct TableCellEditingTests {
    @Test func columnNames() {
        #expect(MarkdownEditorController.columnName(0) == "A")
        #expect(MarkdownEditorController.columnName(25) == "Z")
        #expect(MarkdownEditorController.columnName(26) == "AA")
        #expect(MarkdownEditorController.TableCell(row: 2, column: 1).address == "B2")
        #expect(MarkdownEditorController.TableCell(row: 0, column: 1).address == nil)
    }

    #if os(iOS)
        @Test func formulaCellsAreEditedAsEqualsFormulas() {
            #expect(TableGridUIView.editableText("[?](#SUM(A1:A2))") == "=SUM(A1:A2)")
            #expect(TableGridUIView.editableText("total [?](#SUM(A1:A2))") == "total [?](#SUM(A1:A2))")
            #expect(TableGridUIView.editableText("plain") == "plain")
        }
    #endif
}

@Suite("HTML comment lines")
struct HTMLCommentLineTests {
    @Test func detectsSingleLineComments() {
        #expect(MarkdownASTStyler.isHTMLComment("<!-- budget -->"))
        #expect(MarkdownASTStyler.isHTMLComment("  <!--budget-->\n"))
        #expect(!MarkdownASTStyler.isHTMLComment("text <!-- x -->"))
        #expect(!MarkdownASTStyler.isHTMLComment("<!-- open"))
    }
}

@Suite("Checklists")
struct ChecklistTests {
    private func run(_ action: MarkdownFormatting.ChecklistAction, _ text: String, at location: Int) -> String {
        guard let edit = MarkdownFormatting.checklist(
            action,
            in: text,
            selection: NSRange(location: location, length: 0),
        ) else { return text }
        return (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }

    @Test func toggleChecksThenUnchecks() {
        let text = "- [ ] milk\n- [ ] eggs"
        let once = run(.toggleChecked, text, at: 2)
        #expect(once == "- [x] milk\n- [ ] eggs")
        #expect(run(.toggleChecked, once, at: 2) == text)
    }

    @Test func toggleOnPlainLineMakesAnItem() {
        #expect(run(.toggleChecked, "buy milk", at: 0) == "- [ ] buy milk")
    }

    @Test func checkAllAndUncheckAllStayInsideTheList() {
        let text = "Intro\n\n- [ ] a\n- [x] b\n\nAfter"
        #expect(run(.checkAll, text, at: 9) == "Intro\n\n- [x] a\n- [x] b\n\nAfter")
        #expect(run(.uncheckAll, text, at: 9) == "Intro\n\n- [ ] a\n- [ ] b\n\nAfter")
    }

    @Test func checkedItemsMoveDownWithTheirChildren() {
        let text = "- [x] done\n  - [ ] sub\n- [ ] todo\n"
        #expect(run(.moveCheckedToBottom, text, at: 0) == "- [ ] todo\n- [x] done\n  - [ ] sub\n")
    }

    @Test func deleteCheckedRemovesOnlyChecked() {
        let text = "- [x] a\n- [ ] b\n- [X] c"
        #expect(run(.deleteChecked, text, at: 0) == "- [ ] b")
    }

    @Test func tappingWithAutoSortMovesTheItemDown() throws {
        let text = "- [ ] a\n- [ ] b\n- [ ] c\n"
        let edit = try #require(MarkdownFormatting.toggleCheckbox(at: 3, in: text, moveCheckedToBottom: true))
        let result = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        #expect(result == "- [ ] b\n- [ ] c\n- [x] a\n")
    }

    @Test func progressCountsItems() {
        let p = MarkdownFormatting.checklistProgress(in: "- [x] a\n- [ ] b\n* [X] c\ntext")
        #expect(p.done == 2 && p.total == 3)
    }
}

@Suite("Active inline styles")
struct InlineStyleDetectionTests {
    private func styles(at location: Int, length: Int = 0, in text: String) -> Set<MarkdownFormatting.InlineStyle> {
        let selection = NSRange(location: location, length: length)
        let ast = MarkdownFormatting.inlineStyles(for: selection, in: text)
        let tokens = MarkdownTokenizer.parseTokensViaAST(in: text)
        let fast = MarkdownFormatting.inlineStyles(for: selection, in: text, tokens: tokens)
        #expect(ast == fast, "AST \(ast) != token fast path \(fast) for \(text.debugDescription) at \(selection)")
        return ast
    }

    @Test func allFiveStylesAndPlainText() {
        #expect(styles(at: 2, in: "plain text") == [])
        #expect(styles(at: 3, in: "**bold**") == [.bold])
        #expect(styles(at: 2, in: "*italic*") == [.italic])
        #expect(styles(at: 3, in: "__bold__") == [.bold])
        #expect(styles(at: 2, in: "_italic_") == [.italic])
        #expect(styles(at: 3, in: "~~strike~~") == [.strikethrough])
        #expect(styles(at: 3, in: "==mark==") == [.mark])
        #expect(styles(at: 2, in: "`code`") == [.code])
    }

    @Test func boldMarkerBoundaries() {
        let text = "**b**"
        #expect(styles(at: 0, in: text) == []) // |**b**
        #expect(styles(at: 1, in: text) == []) // *|*b**
        #expect(styles(at: 2, in: text) == [.bold]) // **|b**
        #expect(styles(at: 3, in: text) == [.bold]) // **b|**
        #expect(styles(at: 4, in: text) == []) // **b*|*
        #expect(styles(at: 5, in: text) == []) // **b**|
        #expect(styles(at: 1, in: "***b***") == []) // *|**b***
        #expect(styles(at: 2, in: "***b***") == []) // **|*b***
        #expect(styles(at: 5, in: "***b***") == []) // ***b*|*
        #expect(styles(at: 6, in: "***b***") == []) // ***b**|*
    }

    @Test func nestedAndCombinedStyles() {
        #expect(styles(at: 4, in: "***ab***") == [.bold, .italic])
        #expect(styles(at: 2, in: "**a *b* c**") == [.bold])
        #expect(styles(at: 5, in: "**a *b* c**") == [.bold, .italic])
        #expect(styles(at: 5, in: "~~**x**~~") == [.strikethrough, .bold])
        #expect(styles(at: 5, in: "==**x**==") == [.mark, .bold])
        #expect(styles(at: 4, in: "**`c`**") == [.bold, .code])
    }

    @Test func inlineCodeSuppressesInnerMarkupAndIncludesPadding() {
        #expect(styles(at: 3, in: "`**x**`") == [.code])
        #expect(styles(at: 3, in: "`****`") == [.code])
        #expect(styles(at: 1, in: "` x `") == [.code])
        #expect(styles(at: 4, in: "` x `") == [.code])
        #expect(styles(at: 1, in: "`` `x` ``") == [])
        #expect(styles(at: 2, in: "`` `x` ``") == [.code])
        #expect(styles(at: 7, in: "`` `x` ``") == [.code])
        #expect(styles(at: 8, in: "`` `x` ``") == [])
    }

    @Test func headingsListsBlockquotesAndLinks() {
        #expect(styles(at: 1, in: "# **title**") == [])
        #expect(styles(at: 5, in: "# **title**") == [.bold])
        #expect(styles(at: 5, in: "- **item**") == [.bold])
        #expect(styles(at: 8, in: "- [ ] ~~done~~") == [.strikethrough])
        #expect(styles(at: 5, in: "> ==note==") == [.mark])
        #expect(styles(at: 4, in: "[**go**](https://example.com)") == [.bold])
        #expect(styles(at: 12, in: "[**go**](https://example.com)") == [])
    }

    @Test func emptyPairsInsideInlineBlocks() {
        #expect(styles(at: 4, in: "a **** b") == [.bold])
        #expect(styles(at: 3, in: "a ** b") == [.italic])
        #expect(styles(at: 3, in: "a `` b") == [.code])
        #expect(styles(at: 4, in: "a ~~~~ b") == [.strikethrough])
        #expect(styles(at: 4, in: "a ==== b") == [.mark])
        #expect(styles(at: 5, in: "a ****** b") == [.bold, .italic])
        #expect(styles(at: 3, in: "a **** b") == [])
        #expect(styles(at: 2, in: "****") == []) // thematic break, not empty bold
        #expect(MarkdownFormatting.inlineStyles(for: NSRange(location: 2, length: 0), inInlineText: "****") == [.bold])
    }

    @Test func nonEmptySelectionsRequireFullContainment() {
        let bold = "a **bold** b"
        #expect(styles(at: 4, length: 4, in: bold) == [.bold])
        #expect(styles(at: 2, length: 8, in: bold) == [.bold])
        #expect(styles(at: 2, length: 4, in: bold) == [.bold])
        #expect(styles(at: 0, length: 6, in: bold) == [])
        #expect(styles(at: 4, length: 8, in: bold) == [])

        let mixed = "**a *b* c**"
        #expect(styles(at: 5, length: 1, in: mixed) == [.bold, .italic])
        #expect(styles(at: 2, length: 5, in: mixed) == [.bold])
    }

    @Test func opaqueBlocksAndLeavesReturnEmpty() {
        #expect(styles(at: 6, in: "```\n**x**\n```") == [])
        #expect(styles(at: 6, in: "```\n****\n```") == [])
        #expect(styles(at: 6, in: "```\n**x**") == [])
        #expect(styles(at: 6, in: "```\n****") == [])
        #expect(styles(at: 5, in: "$$\n**x**\n$$") == [])
        #expect(styles(at: 4, in: "$a **b** c$") == [])
        #expect(styles(at: 3, in: "$****$") == [])
        #expect(styles(at: 4, in: "![**a**](x.png)") == [])
        #expect(styles(at: 10, in: "---\ntitle: **x**\n---\nbody") == [])
        #expect(styles(at: 14, in: "| **a** | b |\n|---|---|\n| 1 | 2 |") == [])
        #expect(styles(at: 10, in: "**hello**\n") == [])
        #expect(styles(at: 100, in: "**hello**") == [])
    }

    @Test func inlineTableTextStyles() {
        #expect(MarkdownFormatting
            .inlineStyles(for: NSRange(location: 3, length: 0), inInlineText: "**cell**") == [.bold])
        #expect(MarkdownFormatting.inlineStyles(for: NSRange(location: 2, length: 0), inInlineText: "`c`") == [.code])
        #expect(MarkdownFormatting.inlineStyles(for: NSRange(location: 1, length: 0), inInlineText: "**") == [.italic])
        #expect(MarkdownFormatting.inlineStyles(for: NSRange(location: 2, length: 0), inInlineText: "plain") == [])
    }

    @Test func adjacentSpansEscapesAndNestedEmptyPairs() {
        // InlineParser follows CommonMark's rule of 3, so `**a****b**` and
        // `*a**b*` each parse as one enclosing span; `` `a``b` `` skips the
        // length-2 run and parses as one code span.
        #expect(styles(at: 4, in: "**a****b**") == [.bold])
        #expect(styles(at: 3, in: "*a**b*") == [.italic])
        #expect(styles(at: 3, in: "`a``b`") == [.code])
        // InlineParser rejects `~~`/`==` followed by a longer run of the same
        // char, so these parse as plain text and match empty-pair fallback.
        #expect(styles(at: 5, in: "~~a~~~~b~~") == [.strikethrough])
        #expect(styles(at: 5, in: "==a====b==") == [.mark])
        // True marker-boundary cases where touchesMarker suppresses empty pairs.
        #expect(styles(at: 5, in: "~~a~~ ~~b~~") == [])
        #expect(styles(at: 5, in: "==a== ==b==") == [])
        #expect(styles(at: 3, in: "*a**") == [])
        #expect(styles(at: 5, in: "**a****") == [])
        #expect(styles(at: 7, in: "***a******b***") == [])
        #expect(styles(at: 2, in: "\\**") == [])
        #expect(styles(at: 2, in: "\\``") == [])
        #expect(styles(at: 9, in: "**hello ** world**") == [.bold, .italic])
    }

    @Test func linkURLsBlockLatexListsAndMultilineCode() {
        #expect(styles(at: 29, in: "[text](https://example.com/****)") == [])
        #expect(styles(at: 27, in: "[go](https://example.com/a**b)") == [])
        #expect(styles(at: 8, in: "$$x$$ **bold**") == [])
        #expect(styles(at: 9, in: "$$\nx\n$$ **bold**") == [])
        #expect(styles(at: 7, in: "$$$$ **bold**") == [])
        #expect(styles(at: 6, in: "- a `b\n- c` d") == [])
        #expect(styles(at: 10, in: "- `a\n- **b**`") == [.bold])
        #expect(styles(at: 6, in: "`foo\nbar\nbaz`") == [.code])
    }

    @Test func plainProseSkipsTokenProvider() {
        var calls = 0
        let result = MarkdownFormatting.inlineStyles(for: NSRange(location: 3, length: 0), in: "plain text line") {
            calls += 1
            return []
        }
        #expect(result == [])
        #expect(calls == 0)
    }
}
