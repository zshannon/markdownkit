import EffectSwiftTesting
import Foundation
@testable import MarkdownEngineCore
import Testing

@MainActor
struct MarkdownEditorPipelineTests {
    private let cell = TableCellFocus(column: 1, row: 2, tableLocation: 8)
    /// The directive around the caret.
    private let directive = CaretComponent(location: 8, token: 5)
    private let next = TableCellFocus(column: 0, row: 3, tableLocation: 8)
    private let selection = TextSpan(length: 20, location: 2)
    private let shape = TableShape(columns: 2, location: 8, rows: 4)
    /// The source of `shape`, with the caret in it.
    private let table = CaretTable(gridRows: 4, span: TextSpan(length: 30, location: 8), tokens: [5, 6])

    @Test func everyStageOwnsOneDistinctConcept() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        var rows: [PipeOwnershipRow] = []
        pipe.observeTurn = { rows = pipeOwnershipRows($0.frame, prefix: "editor") }
        await pipe.send(\.change, update("a"))
        #expect(rows.map(\.name).sorted() == [
            "editor.caret", "editor.codeBlocks", "editor.component", "editor.document", "editor.documentIdentity",
            "editor.pendingEdit", "editor.presentation", "editor.restyle", "editor.table", "editor.writingTools",
        ])
        #expect(Set(rows.map(\.owns)).count == rows.count)
        for row in rows { #expect(namesOneConcept(row.owns), "\(row.name): \(row.owns)") }
    }

    @Test(arguments: [
        "", "The caret; the drag.", "The caret, the drag.", "The caret. The drag.", "The caret and the drag.",
        "Document identity and the storage revision allowed to reach the binding.",
        "The caret plus the drag.", "The caret/drag.", "The caret as well as the drag.", "Both the caret or the drag.",
    ])
    func aClaimOnTwoConceptsIsRejected(claim: String) {
        #expect(!namesOneConcept(claim))
    }

    // MARK: DocumentSyncStage

    @Test func documentStageDecidesWhatAnUpdateMeans() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        let log = ActionLog(pipe)
        await pipe.send(\.change, each: [
            update("a"),
            update("a", externalChanged: true, matchesNative: true),
            update("a", externalChanged: true),
            update("b", externalChanged: true),
            update("b"),
        ])
        #expect(log.decisions == [
            // The first update names the document the editor already shows.
            .updateDocument(.keep),
            .updateDocument(.adoptBaseline),
            .updateDocument(.replace),
            .updateDocument(.switchDocument(from: "a")),
            .updateDocument(.keep),
        ])
        #expect(pipe.value(\.documentIdentity) == DocumentIdentityStage(documentId: "b"))
        #expect(pipe.value(\.document) == DocumentSyncStage())
    }

    @Test func newestEditSurvivesAppearanceUpdate() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        let log = ActionLog(pipe)
        await pipe.send(\.change, each: [update("a"), edit(1), edit(2), update("a")])
        #expect(log.publications == [2])
    }

    @Test func immediateEditPublishesInItsOwnTurnAndCancelsTheDeferredOne() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .iOS)) { TestClock() }
        let log = ActionLog(pipe)
        await pipe.send(\.change, each: [edit(1), .native(deferred: false, dirty: true, revision: 2)])
        #expect(log.publications == [2])
        #expect(pipe.value(\.publicationReady) == nil)
    }

    @Test func baselineReplacementSwitchAndCleanTextCancelPublication() async {
        for change in [
            DocumentChange.baseline,
            .beginWritingTools(selection: TextSpan()),
            .native(deferred: true, dirty: false, revision: 2),
            update("other"),
            update("a", externalChanged: true),
            update("a", externalChanged: true, matchesNative: true),
        ] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
            let log = ActionLog(pipe)
            await pipe.send(\.change, each: [update("a"), edit(1), change])
            #expect(log.publications.isEmpty)
            #expect(pipe.value(\.document)?.pendingRevision == nil)
        }
    }

    @Test func systemWritingToolsHoldsUpdatesButNeverASwitch() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        let log = ActionLog(pipe)
        await pipe.send(\.change, update("a"))
        await pipe.send(\.systemWritingTools, true)
        await pipe.send(\.change, each: [update("a", externalChanged: true), update("b")])
        #expect(log.decisions == [.updateDocument(.keep), .updateDocument(.switchDocument(from: "a"))])
    }

    // MARK: WritingToolsStage

    @Test func writingToolsHoldsEditsAndClassifiesOnlyOnce() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        let log = ActionLog(pipe)
        await pipe.send(\.change, each: [.beginWritingTools(selection: selection), .editWritingTools(length: 11)])
        #expect(pipe.value(\.writingTools)?.initialSelection == selection)
        #expect(pipe.value(\.holdsUpdates) == true)
        await pipe.send(\.change, each: [.editWritingTools(length: 20), edit(1), update("a", externalChanged: true)])
        #expect(pipe.value(\.writingTools)?.mode == .proofread)
        #expect(log.publications.isEmpty)
        await pipe.send(\.change, .endWritingTools(externalChanged: false))
        #expect(pipe.value(\.writingTools) == WritingToolsStage())
        #expect(pipe.value(\.holdsUpdates) == false)
        #expect(log.decisions == [.finishWritingTools(.native)])
    }

    @Test(arguments: [(11, WritingToolsStage.Mode.proofread), (12, .rewrite)])
    func rewritesReplaceMostOfTheSelection(length: Int, mode: WritingToolsStage.Mode) async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        await pipe.send(\.change, each: [.beginWritingTools(selection: selection), .editWritingTools(length: length)])
        #expect(pipe.value(\.writingTools)?.mode == mode)
    }

    @Test func undoAndExternalTextDecideTheResult() async {
        for (changes, result) in [
            ([DocumentChange.undoWritingTools, .endWritingTools(externalChanged: false)], WritingResult.undo),
            ([.undoWritingTools, .endWritingTools(externalChanged: true)], .external),
            ([.endWritingTools(externalChanged: false)], .native),
        ] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
            let log = ActionLog(pipe)
            await pipe.send(\.restyleChange, .refresh(facts: select(3, activeTokens: [1]).facts, spans: []))
            log.actions = []
            await pipe.send(\.change, each: [.beginWritingTools(selection: selection)] + changes)
            #expect(log.decisions == [.finishWritingTools(result)])
            // Text from outside replaces the document, the user's own result only finishes the session.
            #expect(pipe.session.activeTokens == (result == .external ? [] : [1]))
        }
    }

    @Test func switchingDocumentsDiscardsWritingToolsAndGrid() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        let log = ActionLog(pipe)
        await pipe.send(\.change, each: [
            update("a"), .beginWritingTools(selection: selection), .undoWritingTools,
        ])
        await pipe.send(\.tableIntent, .focusCell(cell))
        await pipe.send(\.change, each: [update("b"), .endWritingTools(externalChanged: false)])
        #expect(pipe.value(\.writingTools) == WritingToolsStage())
        #expect(pipe.value(\.table) == TableSessionStage())
        #expect(log.actions.contains(.updateDocument(.switchDocument(from: "a"))))
        #expect(!log.actions.contains(.finishWritingTools(.undo)))
    }

    // MARK: TableSessionStage

    @Test func tabWithinARenderedTableIsOneIntentAndOneTurn() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        let log = ActionLog(pipe)
        await pipe.send(\.tableIntent, .focusCell(cell))
        log.actions = []
        let turns = pipe.trace.count
        await pipe.send(\.tableIntent, .commitCell(location: 8, next: next, writes: false))
        #expect(pipe.trace.count == turns + 1)
        #expect(log.actions == [.writeTable(.editCell(next)), .present(PresentationWork(controller: true))])
        #expect(pipe.session.table == TableSessionStage(cell: .editing(next)))
    }

    @Test(arguments: [EditorPlatform.iOS, .macOS])
    func tabThatEditsTheTableHopsOnceItHasRendered(platform: EditorPlatform) async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: platform)) { TestClock() }
        let log = ActionLog(pipe)
        await pipe.send(\.tableIntent, .focusCell(cell))
        log.actions = []
        await pipe.send(\.tableIntent, .commitCell(location: 8, next: next, writes: true))
        let holdsKeyboard = platform == .iOS
        #expect(log.tableWrites == [.writeTable(holdsKeyboard: holdsKeyboard, location: 8)])
        #expect(pipe.session.table.isTransitioning)
        #expect(pipe.session.table.active == nil)

        // An overlay pass before the write lands cannot satisfy the hop.
        await pipe.send(\.tableIntent, .rendered([shape], revision: 7))
        #expect(pipe.session.table.pending == next)
        await pipe.send(\.tableIntent, each: [.written(location: 8, revision: 7), .rendered([shape], revision: 7)])
        #expect(log.tableWrites.last == .editCell(next))
        #expect(pipe.session.table == TableSessionStage(cell: .editing(next)))
    }

    @Test func staleMissingAndDismissedHopsReleaseTheKeyboard() async {
        for facts in [
            [TableIntent.dismiss],
            [.written(location: nil, revision: 7)],
            [.written(location: 8, revision: 7), .rendered([shape], revision: 8)],
            [
                .written(location: 8, revision: 7),
                .rendered([TableShape(columns: 2, location: 8, rows: 3)], revision: 7),
            ],
            [.written(location: 9, revision: 7), .rendered([shape], revision: 7)],
        ] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: .iOS)) { TestClock() }
            let log = ActionLog(pipe)
            await pipe.send(\.tableIntent, each: [.commitCell(location: 8, next: next, writes: true)] + facts)
            #expect(pipe.value(\.table) == TableSessionStage())
            #expect(log.tableWrites == [.writeTable(holdsKeyboard: true, location: 8), .releaseKeyboard])
            await pipe.send(\.tableIntent, .rendered([shape], revision: 7))
            #expect(pipe.value(\.tableStep) == nil)
        }
    }

    @Test func aCellThatNeverOpensReleasesTheKeyboard() async {
        for (platform, releases) in [(EditorPlatform.iOS, [TableWrite.releaseKeyboard]), (.macOS, [])] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: platform)) { TestClock() }
            await pipe.send(\.tableIntent, each: [.focusCell(cell), .blurCell(location: 8)])
            #expect(pipe.session.table == TableSessionStage())
            #expect(pipe.value(\.tableStep)?.writes == [.closeCell(location: 8)] + releases)
        }
    }

    @Test func documentSwitchReleasesTheKeyboardHeldForAHop() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .iOS)) { TestClock() }
        let log = ActionLog(pipe)
        await pipe.send(\.change, update("a"))
        await pipe.send(\.tableIntent, .commitCell(location: 8, next: next, writes: true))
        await pipe.send(\.change, update("b"))
        #expect(pipe.session.table == TableSessionStage())
        #expect(log.tableWrites == [.writeTable(holdsKeyboard: true, location: 8), .releaseKeyboard])
        await pipe.send(\.change, update("c"))
        #expect(log.tableWrites.count == 2)
    }

    /// Focusing table B's field makes AppKit end A's, whose commit arrives second.
    @Test func committingTheTableLeftBehindKeepsTheNewCell() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        let log = ActionLog(pipe)
        let other = TableCellFocus(column: 0, row: 0, tableLocation: 90)
        await pipe.send(\.tableIntent, each: [
            .focusCell(cell),
            .commitCell(location: 90, next: other, writes: false),
            .commitCell(location: 8, next: nil, writes: true),
        ])
        #expect(pipe.session.table.active == other)
        #expect(log.tableWrites.last == .writeTable(holdsKeyboard: false, location: 8))
    }

    @Test func leavingStaysInTransitionUntilTheShellHasLeft() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        await pipe.send(\.tableIntent, each: [.focusCell(cell), .leaveTable(below: true, location: 8)])
        #expect(pipe.value(\.tableStep)?.writes == [.leaveTable(below: true, location: 8)])
        #expect(pipe.session.table.isTransitioning)
        await pipe.send(\.tableIntent, .left)
        #expect(pipe.session.table == TableSessionStage())
    }

    @Test func movedTableKeepsFocusButShrinkOrReplacementDoesNot() async {
        let moved = TableShape(columns: 2, location: 10, rows: 3)
        for (shape, replaced) in [
            (TableShape(columns: 1, location: 10, rows: 3), false),
            (TableShape(columns: 2, location: 10, rows: 2), false),
            (moved, true),
        ] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
            await pipe.send(\.tableIntent, each: [.focusCell(cell), .reconcile(moved, from: 8, replaced: false)])
            #expect(pipe.session.table.active?.tableLocation == 10)
            #expect(pipe.value(\.tableStep) == nil)
            await pipe.send(\.tableIntent, .reconcile(shape, from: 10, replaced: replaced))
            #expect(pipe.session.table == TableSessionStage())
            #expect(pipe.value(\.tableStep)?.writes == [.closeCell(location: 10)])
        }
    }

    @Test func caretEntersAGridFromEitherSide() async {
        for (previous, row) in [(0, 0), (60, 3)] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
            let log = ActionLog(pipe)
            await pipe.send(\.isFocused, true)
            await pipe.send(\.rebuilt, rebuilt(at: previous))
            log.actions = []
            await pipe.send(\.selectionChange, select(10, table: table))
            // The grid takes over, so the hidden source is neither restyled nor settled.
            let entered = TableCellFocus(column: 0, row: row, tableLocation: 8)
            #expect(log.actions == [
                .writeTable(.editCell(entered)), .present(PresentationWork(controller: true)),
            ])
        }
    }

    @Test func aDragEntersAGridFromTheSideItBeganOn() async {
        for (start, row) in [(0, 0), (60, 3)] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: .iOS)) { TestClock() }
            let log = ActionLog(pipe)
            await pipe.send(\.isFocused, true)
            await pipe.send(\.rebuilt, rebuilt(at: start))
            for caret in [50, 38, 20, 10] {
                await pipe.send(\.selectionChange, select(caret, interaction: .drag, table: caret > 38 ? nil : table))
            }
            #expect(log.tableWrites.isEmpty)
            await pipe.send(\.selectionChange, select(10, table: table))
            #expect(log.tableWrites == [.editCell(TableCellFocus(column: 0, row: row, tableLocation: 8))])
        }
    }

    @Test func caretStaysOutOfUnrenderedUnfocusedAndRevealedTables() async {
        let unfocused = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        await unfocused.send(\.selectionChange, select(10, table: table))
        #expect(unfocused.value(\.tableStep) == nil)

        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        await pipe.send(\.isFocused, true)
        await pipe.send(\.selectionChange, select(10, table: CaretTable(span: table.span)))
        #expect(pipe.value(\.tableStep) == nil)
        await pipe.send(\.tableIntent, each: [.revealTable(location: 8, source: 8), .left])
        await pipe.send(\.selectionChange, select(12, table: table))
        #expect(pipe.value(\.tableStep) == nil)
        #expect(pipe.session.table.revealed == 8)

        await pipe.send(\.selectionChange, select(50))
        #expect(pipe.session.table.revealed == nil)
        #expect(pipe.value(\.restyleStep)?.plan?.closedReveal == 8)
    }

    /// AppKit keeps the caret in the revealed source while another table's cell is edited.
    /// UIKit ends the text view's editing first, and reports it as `concealTable`.
    @Test func focusingAnotherGridKeepsTheRevealedTableUntilItIsConcealed() async {
        let other = TableCellFocus(column: 0, row: 0, tableLocation: 90)
        for intent in [TableIntent.focusCell(other), .commitCell(location: 90, next: other, writes: false)] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
            let log = ActionLog(pipe)
            await reveal(in: pipe)
            log.actions = []
            await pipe.send(\.tableIntent, intent)
            #expect(pipe.session.table == TableSessionStage(cell: .editing(other), revealed: 8))
            #expect(pipe.session.activeTokens == [5, 6])
            #expect(log.decisions == [.writeTable(.editCell(other))])

            // The caret never left the source, so clicking back into it changes nothing.
            await pipe.send(\.tableIntent, .commitCell(location: 90, next: nil, writes: false))
            log.actions = []
            await pipe.send(\.selectionChange, select(12, table: table))
            #expect(pipe.session.table == TableSessionStage(revealed: 8))
            #expect(pipe.value(\.restyleStep)?.plan == nil)

            await pipe.send(\.tableIntent, .concealTable)
            #expect(pipe.session.table == TableSessionStage())
            #expect(log.decisions.last == .refreshTable(location: 8))
        }
    }

    /// The close is restyled whatever closed it, and before a write can move the source.
    @Test func everyWayOutOfARevealedTableRestylesIt() async {
        let grid = CaretTable(gridRows: 2, span: TextSpan(length: 20, location: 90))
        for (intent, writes) in [
            (TableIntent.concealTable, []),
            (.leaveTable(below: true, location: 90), [TableWrite.leaveTable(below: true, location: 90)]),
            (.revealTable(location: 90, source: 90), [.revealTable(location: 90, source: 90)]),
        ] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
            let log = ActionLog(pipe)
            await reveal(in: pipe)
            log.actions = []
            await pipe.send(\.tableIntent, intent)
            #expect(log.decisions == [.refreshTable(location: 8)] + writes.map(EditorAction.writeTable))
            await pipe.send(\.restyleChange, .refresh(facts: select(12, table: table).facts, spans: []))
            #expect(pipe.value(\.restyleStep)?.plan?.activeTokens == [])
        }
        for change in [
            select(50), select(50, followsLink: true), select(50, interaction: .click), select(95, table: grid),
        ] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
            await reveal(in: pipe)
            await pipe.send(\.selectionChange, change)
            #expect(pipe.session.table.revealed == nil)
            #expect(pipe.value(\.restyleStep)?.plan?.closedReveal == 8)
            #expect(pipe.session.activeTokens.isEmpty)
        }
        // Writing Tools keeps its own edits unstyled, but not a table they closed.
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .iOS)) { TestClock() }
        await reveal(in: pipe)
        await pipe.send(\.change, .beginWritingTools(selection: selection))
        await pipe.send(\.editChange, edited(50))
        #expect(pipe.value(\.restyleStep) == RestyleStep(refreshedTable: 8))
    }

    @Test func editsAboveARevealedTableMoveItWithItsCaret() async {
        let moved = CaretTable(span: TextSpan(length: 30, location: 11), tokens: [7, 8])
        let gone = select(15).facts
        for isEdit in [false, true] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
            await reveal(in: pipe)
            func change(_ facts: RestyleFacts) async {
                if isEdit {
                    await pipe.send(\.editChange, .commit(facts: facts, fallback: TextSpan(), fences: FenceCensus()))
                } else {
                    await pipe.send(\.restyleChange, .refresh(facts: facts, spans: []))
                }
            }
            await change(select(15, table: moved).facts)
            #expect(pipe.session.table.revealed == 11)
            #expect(pipe.value(\.restyleStep)?.plan?.activeTokens == [7, 8])
            #expect(pipe.value(\.restyleStep)?.plan?.closedReveal == nil)
            await change(gone)
            #expect(pipe.session.table.revealed == nil)
            #expect(pipe.value(\.restyleStep)?.plan?.closedReveal == 11)
        }
    }

    /// AppKit reports the moved caret before it reports the edit that moved it.
    @Test(arguments: [EditorPlatform.iOS, .macOS])
    func aCaretThatMovesBeforeItsEditCommitsKeepsTheTableRevealed(platform: EditorPlatform) async {
        let moved = CaretTable(gridRows: 4, span: TextSpan(length: 30, location: 11), tokens: [7, 8])
        let pipe = TestPipe(MarkdownEditorPipeline(platform: platform)) { TestClock() }
        let log = ActionLog(pipe)
        await reveal(in: pipe)
        log.actions = []
        await pipe.send(\.editChange, .prepare(activeTokens: [5, 6], span: TextSpan(length: 3, location: 0)))
        await pipe.send(\.selectionChange, select(15, table: moved))
        #expect(pipe.session.table == TableSessionStage(revealed: 8))
        #expect(pipe.value(\.tableStep) == nil)
        await pipe.send(\.editChange, .commit(
            facts: select(15, table: moved).facts, fallback: TextSpan(), fences: FenceCensus(),
        ))
        #expect(pipe.session.table == TableSessionStage(revealed: 11))
        #expect(pipe.session.activeTokens == [7, 8])
        #expect(pipe.value(\.restyleStep)?.plan?.closedReveal == nil)
        #expect(log.tableWrites.isEmpty)
    }

    /// The write that precedes a reveal still finds the caret where it was.
    @Test func aRevealSurvivesTheEditsThatPrecedeItsCaret() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        await pipe.send(\.tableIntent, .revealTable(location: 8, source: 8))
        await pipe.send(\.editChange, .commit(facts: select(50).facts, fallback: TextSpan(), fences: FenceCensus()))
        #expect(pipe.session.table == TableSessionStage(cell: .leaving, revealed: 8))
        await pipe.send(\.selectionChange, select(8, table: table))
        await pipe.send(\.tableIntent, .left)
        #expect(pipe.session.table == TableSessionStage(revealed: 8))
        #expect(pipe.session.activeTokens == [5, 6])
    }

    @Test func uiKitIgnoresTheCaretWhileAnEditIsPending() async {
        for platform in [EditorPlatform.iOS, .macOS] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: platform)) { TestClock() }
            await pipe.send(\.isFocused, true)
            await pipe.send(\.editChange, .prepare(activeTokens: nil, span: TextSpan(length: 1, location: 9)))
            await pipe.send(\.selectionChange, select(10, table: table))
            #expect((pipe.value(\.tableStep) != nil) == (platform == .macOS))
        }
    }

    // MARK: ComponentSessionStage

    @Test func revealingADirectiveShowsItsSourceUntilItIsConcealed() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        let log = ActionLog(pipe)
        let inside = select(12, component: directive)
        await pipe.send(\.selectionChange, inside)
        #expect(pipe.session.component == ComponentSessionStage())
        #expect(pipe.session.activeTokens.isEmpty)
        for (intent, revealed, tokens) in [
            (ComponentIntent.reveal(source: 8), 8, [5]), (.conceal, nil, []),
        ] as [(ComponentIntent, Int?, Set<Int>)] {
            log.actions = []
            await pipe.send(\.componentIntent, intent)
            #expect(pipe.session.component.revealed == revealed)
            #expect(log.decisions == [.refreshComponent(location: 8)])
            await pipe.send(\.restyleChange, .refresh(facts: inside.facts, spans: []))
            #expect(pipe.value(\.restyleStep)?.plan?.activeTokens == tokens)
            // Asking again changes nothing.
            log.actions = []
            await pipe.send(\.componentIntent, intent)
            #expect(log.actions.isEmpty)
        }
    }

    /// The mouse opens nothing, since it can miss a component and hit its hidden source.
    @Test func aCaretThatMovesIntoHiddenSourceOpensIt() async {
        let inside = CaretComponent(location: 8, position: .inside, token: 5)
        for (change, revealed) in [
            (select(12, component: inside), 8), (select(12, component: inside, interaction: .keyboard), 8),
            (select(12, component: inside, interaction: .click), nil), (
                select(12, component: inside, interaction: .drag),
                nil,
            ),
            (select(12, component: inside, length: 2), nil), (select(20, component: directive), nil),
            (select(8, component: CaretComponent(location: 8, position: .before, token: 5)), nil),
        ] as [(SelectionChange, Int?)] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
            await pipe.send(\.selectionChange, change)
            #expect(pipe.session.component.revealed == revealed)
            #expect(pipe.session.activeTokens == (revealed == nil ? [] : [5]))
            if revealed != nil { #expect(pipe.value(\.restyleStep)?.plan?.activeTokens == [5]) }
        }
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        await pipe.send(\.isEditable, false)
        await pipe.send(\.selectionChange, select(12, component: inside))
        #expect(pipe.session.component == ComponentSessionStage())
    }

    /// UIKit conceals with the focus, which can come back to the same caret.
    @Test func focusOpensTheSourceAroundTheCaret() async {
        let inside = select(12, component: CaretComponent(location: 8, position: .inside, token: 5))
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .iOS)) { TestClock() }
        await pipe.send(\.selectionChange, inside)
        #expect(pipe.session.component.revealed == nil)
        for isFocused in [true, false, true] {
            await pipe.send(\.isFocused, isFocused)
            if !isFocused { await pipe.send(\.componentIntent, .conceal) }
            await pipe.send(\.restyleChange, .focus(facts: inside.facts, spans: []))
            #expect(pipe.session.component.revealed == (isFocused ? 8 : nil))
            #expect(pipe.session.activeTokens == (isFocused ? [5] : []))
        }
    }

    @Test(arguments: [
        (true, 1, true, CaretComponent.Position.inside), (true, 0, true, .inside), (true, 1, true, .behind),
        (true, 0, false, .behind), (true, 1, false, .before), (false, 1, false, .behind), (false, 1, false, .inside),
    ])
    func onlySourceWrittenByHandOpens(
        isTyped: Bool, length: Int, opens: Bool, position: CaretComponent.Position,
    ) async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        let component = CaretComponent(location: 8, position: position, token: 5)
        await pipe.send(
            \.editChange,
            .prepare(activeTokens: isTyped ? [] : nil, span: TextSpan(length: length, location: 12)),
        )
        await pipe.send(\.editChange, .commit(
            facts: select(12, component: component).facts, fallback: TextSpan(), fences: FenceCensus(),
        ))
        #expect(pipe.session.component.revealed == (opens ? 8 : nil))
        #expect(pipe.value(\.restyleStep)?.plan?.activeTokens == (opens ? [5] : []))
    }

    @Test func revealingAnotherDirectiveClosesTheFirst() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        let log = ActionLog(pipe)
        await reveal(directive, in: pipe)
        log.actions = []
        await pipe.send(\.componentIntent, .reveal(source: 90))
        #expect(pipe.session.component.revealed == 90)
        #expect(log.decisions == [.refreshComponent(location: 8), .refreshComponent(location: 90)])
    }

    @Test func leavingARevealedDirectiveRestylesIt() async {
        let other = CaretComponent(location: 90, token: 7)
        for change in [
            select(50), select(50, followsLink: true), select(50, interaction: .click), select(95, component: other),
        ] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
            await reveal(directive, in: pipe)
            await pipe.send(\.selectionChange, select(14, component: directive))
            #expect(pipe.session.component.revealed == 8)
            #expect(pipe.value(\.restyleStep)?.plan == nil)
            await pipe.send(\.selectionChange, change)
            #expect(pipe.session.component.revealed == nil)
            #expect(pipe.value(\.restyleStep)?.plan?.closedComponent == 8)
            #expect(pipe.value(\.restyleStep)?.plan?.closedReveal == nil)
            #expect(pipe.session.activeTokens.isEmpty)
        }
    }

    /// Whatever a drag passes stays as it is, or the text would jump under the finger.
    @Test(arguments: [EditorPlatform.iOS, .macOS])
    func aDragOpensAndClosesNothingUntilItEnds(platform: EditorPlatform) async {
        let inside = CaretComponent(location: 90, position: .inside, token: 7)
        for (end, opened) in [(select(50), nil), (select(95, component: inside), 90)] as [(SelectionChange, Int?)] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: platform)) { TestClock() }
            let log = ActionLog(pipe)
            await pipe.send(\.isFocused, true)
            await pipe.send(\.rebuilt, rebuilt(at: 14))
            await reveal(directive, in: pipe)
            let session = pipe.session
            log.actions = []
            for change in [
                select(14, component: directive, interaction: .drag),
                select(50, activeTokens: [1], interaction: .drag, task: TextSpan(length: 5, location: 48)),
                select(95, component: inside, interaction: .drag),
                select(10, interaction: .drag, table: table),
            ] {
                await pipe.send(\.selectionChange, change)
            }
            #expect(pipe.session == session)
            #expect(!log.decisions.contains { ["refreshComponent", "refreshTable", "restyle"].contains($0.name) })
            #expect(log.tableWrites.isEmpty)

            log.actions = []
            await pipe.send(\.selectionChange, end)
            #expect(pipe.session.component.revealed == opened)
            #expect(pipe.session.activeTokens == (opened == nil ? [] : [7]))
            #expect(pipe.value(\.restyleStep)?.plan?.closedComponent == 8)
            #expect(log.decisions.map(\.name) == ["restyle", "settle"])
            await pipe.send(\.selectionChange, end)
            #expect(pipe.value(\.restyleStep)?.plan == nil)
        }
    }

    @Test func aDragLeavesARevealedTableOpenUntilItEnds() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .iOS)) { TestClock() }
        await pipe.send(\.isFocused, true)
        await reveal(in: pipe)
        await pipe.send(\.selectionChange, select(50, interaction: .drag))
        #expect(pipe.session.table.revealed == 8)
        #expect(pipe.value(\.restyleStep)?.plan == nil)
        await pipe.send(\.selectionChange, select(50))
        #expect(pipe.session.table.revealed == nil)
        #expect(pipe.value(\.restyleStep)?.plan?.closedReveal == 8)
    }

    /// A component that takes another size during a drag restyles around a caret that is only passing by.
    @Test(arguments: [EditorPlatform.iOS, .macOS])
    func aRefreshDuringADragOpensAndClosesNothing(platform: EditorPlatform) async {
        let passed = select(
            95, activeTokens: [1], component: CaretComponent(location: 90, position: .inside, token: 7),
            interaction: .drag,
        )
        for change in [passed, select(50, activeTokens: [1], interaction: .drag)] {
            for isTable in [false, true] {
                let pipe = TestPipe(MarkdownEditorPipeline(platform: platform)) { TestClock() }
                if isTable { await reveal(in: pipe) } else { await reveal(directive, in: pipe) }
                await pipe.send(\.selectionChange, change)
                let session = pipe.session
                // The text keeps its styling through a rebuild, whatever the caret passes then, and the drag goes on.
                for isRebuilt in [false, true] {
                    if isRebuilt {
                        await pipe.send(\.rebuilt, rebuilt(
                            activeTokens: change.facts.activeTokens, at: change.selection.location,
                        ))
                        #expect(pipe.session.activeTokens == session.activeTokens)
                    }
                    await pipe.send(\.restyleChange, .refresh(facts: change.facts, keepsTopLine: true, spans: []))
                    #expect(pipe.session.revealed == session.revealed)
                    #expect(pipe.value(\.restyleStep)?.plan?.activeTokens == session.activeTokens)
                    #expect(pipe.value(\.restyleStep)?.plan?.closedComponent == nil)
                    #expect(pipe.value(\.restyleStep)?.plan?.closedReveal == nil)
                }
                await pipe.send(\.selectionChange, select(50))
                #expect(pipe.session.revealed == RevealedSource())
                #expect(pipe.session.activeTokens.isEmpty)
            }
        }
    }

    /// The app can open a directive whenever it wants to, which puts the caret there.
    @Test func sourceOpenedDuringADragIsStyledAtOnce() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .iOS)) { TestClock() }
        let inside = select(12, component: directive, interaction: .drag)
        await pipe.send(\.isFocused, true)
        await pipe.send(\.selectionChange, inside)
        await pipe.send(\.componentIntent, .reveal(source: 8))
        await pipe.send(\.restyleChange, .refresh(facts: inside.facts, spans: []))
        #expect(pipe.session.component.revealed == 8)
        #expect(pipe.value(\.restyleStep)?.plan?.activeTokens == [5])
    }

    @Test func editsAboveARevealedDirectiveMoveItWithItsCaret() async {
        let moved = CaretComponent(location: 11, token: 6)
        for isEdit in [false, true] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
            await reveal(directive, in: pipe)
            func change(_ facts: RestyleFacts) async {
                if isEdit {
                    await pipe.send(\.editChange, .commit(facts: facts, fallback: TextSpan(), fences: FenceCensus()))
                } else {
                    await pipe.send(\.restyleChange, .refresh(facts: facts, spans: []))
                }
            }
            await change(select(15, component: moved).facts)
            #expect(pipe.session.component.revealed == 11)
            #expect(pipe.value(\.restyleStep)?.plan?.activeTokens == [6])
            #expect(pipe.value(\.restyleStep)?.plan?.closedComponent == nil)
            // The edit left no directive around the caret.
            await change(select(15).facts)
            #expect(pipe.session.component.revealed == nil)
            #expect(pipe.value(\.restyleStep)?.plan?.closedComponent == 11)
        }
    }

    /// AppKit reports the moved caret before it reports the edit that moved it.
    @Test(arguments: [EditorPlatform.iOS, .macOS])
    func aPendingEditKeepsTheDirectiveRevealed(platform: EditorPlatform) async {
        let moved = CaretComponent(location: 11, token: 6)
        let pipe = TestPipe(MarkdownEditorPipeline(platform: platform)) { TestClock() }
        await reveal(directive, in: pipe)
        await pipe.send(\.editChange, .prepare(activeTokens: [5], span: TextSpan(length: 3, location: 0)))
        await pipe.send(\.selectionChange, select(15, component: moved))
        #expect(pipe.session.component.revealed == 8)
        #expect(pipe.value(\.componentStep) == nil)
        await pipe.send(\.editChange, .commit(
            facts: select(15, component: moved).facts, fallback: TextSpan(), fences: FenceCensus(),
        ))
        #expect(pipe.session.component.revealed == 11)
        #expect(pipe.session.activeTokens == [6])
        #expect(pipe.value(\.restyleStep)?.plan?.closedComponent == nil)
    }

    @Test func otherContentsTakeTheRevealedDirectiveWithThem() async {
        for change in [update("b"), update("a", externalChanged: true)] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
            let log = ActionLog(pipe)
            await pipe.send(\.change, update("a"))
            await reveal(directive, in: pipe)
            log.actions = []
            await pipe.send(\.change, change)
            #expect(pipe.session.component == ComponentSessionStage())
            #expect(log.decisions.map(\.name) == ["updateDocument"])
        }
    }

    /// The caret can only be in one of them, but the close of both may reach the same turn.
    @Test func aTableAndADirectiveCloseIndependently() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        await reveal(in: pipe)
        await pipe.send(\.componentIntent, .reveal(source: 90))
        await pipe.send(\.selectionChange, select(200))
        let plan = pipe.value(\.restyleStep)?.plan
        #expect(plan?.closedComponent == 90)
        #expect(plan?.closedReveal == 8)
        #expect(pipe.session.table == TableSessionStage())
        #expect(pipe.session.component == ComponentSessionStage())
    }

    // MARK: CaretStage

    @Test func caretRemembersItsLastMoveUntilARebuild() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        await pipe.send(\.selectionChange, select(4))
        await pipe.send(\.selectionChange, select(9, length: 3))
        #expect(pipe.value(\.caret) == CaretStage(
            current: TextSpan(length: 3, location: 9), previous: TextSpan(location: 4),
        ))
        await pipe.send(\.editChange, edited(12))
        #expect(pipe.value(\.caret)?.current == TextSpan(location: 12))
        await pipe.send(\.rebuilt, rebuilt(at: 2))
        #expect(pipe.value(\.caret) == CaretStage(current: TextSpan(location: 2)))
        await pipe.send(\.change, update("a", externalChanged: true))
        #expect(pipe.value(\.caret) == CaretStage())
    }

    @Test func aDragRemembersWhereItBegan() async {
        let drags = [select(9, interaction: .drag), select(20, interaction: .drag)]
        for (end, caret) in [
            (nil, CaretStage(current: TextSpan(location: 20), isDragging: true, previous: TextSpan(location: 4))),
            (select(20), CaretStage(current: TextSpan(location: 20), previous: TextSpan(location: 4))),
        ] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: .iOS)) { TestClock() }
            await pipe.send(\.selectionChange, each: [select(4)] + drags + [end].compactMap(\.self))
            #expect(pipe.value(\.caret) == caret)
        }
        // An edit and an editor that lets go of its drag end it too.
        for isEdit in [false, true] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: .iOS)) { TestClock() }
            await pipe.send(\.selectionChange, each: drags)
            #expect(pipe.value(\.caret)?.isDragging == true)
            if isEdit {
                await pipe.send(\.editChange, edited(12))
            } else {
                await pipe.send(\.dragCancelled)
            }
            #expect(pipe.value(\.caret)?.isDragging == false)
            await pipe.send(\.selectionChange, drags[0])
            await pipe.send(\.change, update("a"))
            await pipe.send(\.change, update("a", externalChanged: true))
            #expect(pipe.value(\.caret) == CaretStage())
        }
    }

    /// A finger or a mouse button can focus the editor it goes on to drag in, so only losing the focus ends a drag.
    @Test(arguments: [EditorPlatform.iOS, .macOS])
    func aDragEndsWithTheFocus(platform: EditorPlatform) async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: platform)) { TestClock() }
        await pipe.send(\.selectionChange, each: [select(4), select(9, interaction: .drag)])
        await pipe.send(\.isFocused, true)
        #expect(pipe.value(\.caret)?.isDragging == true)
        #expect(pipe.heldCaret != nil)
        await pipe.send(\.isFocused, false)
        #expect(pipe.value(\.caret) == CaretStage(
            current: TextSpan(location: 9), previous: TextSpan(location: 4),
        ))
        #expect(pipe.heldCaret == nil)
    }

    /// The shell styles a rebuild and a refresh with the caret from before the drag, too.
    @Test func aDragHoldsTheCaretThatWasStyled() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .iOS)) { TestClock() }
        let start = StyledCaret(activeTokens: [2], context: CaretContext(location: 4))
        await pipe.send(\.isFocused, true)
        await pipe.send(\.selectionChange, select(4, activeTokens: [2]))
        #expect(pipe.heldCaret == nil)
        await pipe.send(\.selectionChange, select(9, activeTokens: [1], interaction: .drag))
        #expect(pipe.heldCaret == start)
        await pipe.send(\.rebuilt, rebuilt(activeTokens: [1], at: 9))
        #expect(pipe.heldCaret == start)
        await pipe.send(\.selectionChange, select(9, activeTokens: [1]))
        #expect(pipe.heldCaret == nil)
        #expect(pipe.value(\.restyleStep)?.plan?.previousActiveTokens == [2])
        #expect(pipe.value(\.restyleStep)?.plan?.previousCaret == 4)
        #expect(pipe.session.activeTokens == [1])

        await pipe.send(\.selectionChange, select(4, interaction: .drag))
        await pipe.send(\.dragCancelled)
        #expect(pipe.heldCaret == nil)
        await pipe.send(\.rebuilt, rebuilt(activeTokens: [2], at: 4))
        #expect(pipe.session.activeTokens == [2])
    }

    @Test func aKeyboardMoveIsRevealedFromWhereItStarted() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        await pipe.send(\.selectionChange, select(4, length: 6))
        for (interaction, reveals) in [
            (SelectionChange.Interaction.click, false), (.drag, false), (.keyboard, true), (.leftTable, true),
            (.other, false),
        ] {
            await pipe.send(\.selectionChange, select(4, interaction: interaction, length: 6))
            #expect(pipe.value(\.restyleStep)?.settling == .selection(
                previous: TextSpan(length: 6, location: 4), revealsCaret: reveals,
            ))
        }
        await pipe.send(\.editChange, .prepare(activeTokens: nil, span: TextSpan(length: 1, location: 4)))
        await pipe.send(\.selectionChange, select(5, interaction: .keyboard))
        #expect(pipe.value(\.restyleStep)?.settling == .selection(
            previous: TextSpan(length: 6, location: 4), revealsCaret: false,
        ))
    }

    // MARK: PendingEditStage

    @Test func aPreparedEditEndsWhenItCommitsIsRefusedOrIsRebuilt() async {
        let prepared = PreparedEdit(activeTokens: [2], span: selection)
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        func prepare() async {
            await pipe.send(\.editChange, .prepare(activeTokens: [2], span: selection))
            #expect(pipe.value(\.pendingEdit) == PendingEditStage(prepared: prepared))
        }
        await prepare()
        await pipe.send(\.editChange, edited(5))
        #expect(pipe.value(\.finishedEdit)?.prepared == prepared)
        #expect(pipe.value(\.pendingEdit) == PendingEditStage())
        await prepare()
        await pipe.send(\.editChange, .cancel)
        #expect(pipe.value(\.pendingEdit) == PendingEditStage())
        await pipe.send(\.editChange, edited(6))
        #expect(pipe.value(\.finishedEdit)?.prepared == nil)
        await prepare()
        await pipe.send(\.rebuilt, rebuilt(at: 0))
        #expect(pipe.value(\.pendingEdit) == PendingEditStage())
    }

    // MARK: RestylePlanningStage

    @Test func editConsumesOriginalSpanAndTokensEvenOnFenceChange() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        await pipe.send(\.rebuilt, rebuilt(activeTokens: [1], at: 2, fences: FenceCensus(backticks: 2)))
        await pipe.send(\.editChange, .prepare(activeTokens: [2], span: selection))
        await pipe.send(\.selectionChange, select(4, activeTokens: [3]))
        #expect(pipe.value(\.restyleStep)?.plan == nil)
        #expect(pipe.value(\.pendingEdit)?.isPending == true)
        await pipe.send(\.editChange, edited(5, activeTokens: [4], fences: FenceCensus(backticks: 3), generation: 9))
        #expect(pipe.value(\.restyleStep)?.plan == RestylePlan(
            activeTokens: [4], caret: 5, editedSpan: selection, previousActiveTokens: [2], previousCaret: 2,
            scope: .document, showsCaret: true, storageGeneration: 9,
        ))
        #expect(pipe.value(\.pendingEdit)?.isPending == false)
        await pipe.send(\.editChange, edited(6, fences: FenceCensus(backticks: 3), generation: 10))
        #expect(pipe.value(\.restyleStep)?.plan == RestylePlan(
            activeTokens: [], caret: 6, editedSpan: TextSpan(location: 6), previousActiveTokens: [4], previousCaret: 5,
            scope: .edit, showsCaret: true, storageGeneration: 10,
        ))
    }

    /// A component that outgrew its space restyles like everything else, so the pipe says whether the caret shows.
    @Test func aRefreshThatKeepsTheTopLineIsPlannedWithTheCaretOfThePipe() async {
        let facts = select(3, activeTokens: [1]).facts
        for (platform, isEditable, isFocused, showsCaret) in [
            (EditorPlatform.iOS, true, false, false), (.iOS, true, true, true), (.iOS, false, true, false),
            (.macOS, true, false, true), (.macOS, false, true, false),
        ] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: platform)) { TestClock() }
            let log = ActionLog(pipe)
            await pipe.send(\.isEditable, isEditable)
            await pipe.send(\.isFocused, isFocused)
            for keepsTopLine in [true, false] {
                log.actions = []
                let previous = pipe.session.activeTokens
                await pipe.send(\.restyleChange, .refresh(facts: facts, keepsTopLine: keepsTopLine, spans: [selection]))
                #expect(log.decisions == [.restyle(RestylePlan(
                    activeTokens: showsCaret ? [1] : [], caret: 3, keepsTopLine: keepsTopLine,
                    previousActiveTokens: previous, scope: .spans, showsCaret: showsCaret, spans: [selection],
                    storageGeneration: 0,
                ))])
            }
        }
    }

    /// A container that opens or closes changes what everything below it is.
    @Test func directiveFencesWidenAnEditToTheDocument() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        await pipe.send(\.rebuilt, rebuilt(at: 0))
        for (directives, scope) in [
            ([3], .document), ([3], .edit), ([3, -3], .document), ([4, -3], .document), ([4, -3], .edit), (
                [],
                .document,
            ),
        ] as [([Int], RestylePlan.Scope)] {
            await pipe.send(\.editChange, edited(4, fences: FenceCensus(directives: directives)))
            #expect(pipe.value(\.restyleStep)?.plan?.scope == scope)
        }
    }

    @Test func caretOnlyRestylesOnChangeAndDragReplaysOnce() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        await pipe.send(\.rebuilt, rebuilt(activeTokens: [1], at: 2))
        await pipe.send(\.selectionChange, select(3, activeTokens: [1]))
        #expect(pipe.value(\.restyleStep)?.plan == nil)
        await pipe.send(\.selectionChange, select(8, interaction: .drag))
        #expect(pipe.value(\.restyleStep)?.plan == nil)
        await pipe.send(\.selectionChange, select(9, activeTokens: [1]))
        #expect(pipe.value(\.restyleStep)?.plan?.previousCaret == 3)
        await pipe.send(\.selectionChange, select(9, activeTokens: [1]))
        #expect(pipe.value(\.restyleStep)?.plan == nil)
        await pipe.send(\.selectionChange, select(9, activeTokens: [1], task: TextSpan(length: 5, location: 7)))
        #expect(pipe.value(\.restyleStep)?.plan != nil)
        await pipe.send(\.isEditable, false)
        await pipe.send(\.selectionChange, select(9, activeTokens: [1]))
        #expect(pipe.value(\.restyleStep)?.plan?.activeTokens == [])
        #expect(pipe.value(\.restyleStep)?.plan?.previousActiveTokens == [1])
    }

    @Test func onlyUIKitRestylesForAnotherParagraph() async {
        for platform in [EditorPlatform.iOS, .macOS] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: platform)) { TestClock() }
            await pipe.send(\.isFocused, true)
            await pipe.send(\.rebuilt, rebuilt(at: 2))
            await pipe.send(\.selectionChange, select(30, paragraph: TextSpan(length: 5, location: 28)))
            #expect((pipe.value(\.restyleStep)?.plan != nil) == (platform == .iOS))
        }
    }

    @Test func uiKitShowsNoCaretWithoutFocus() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .iOS)) { TestClock() }
        await pipe.send(\.selectionChange, select(3, activeTokens: [1]))
        #expect(pipe.value(\.restyleStep)?.plan == nil)
        await pipe.send(\.isFocused, true)
        await pipe.send(\.restyleChange, .focus(facts: select(3, activeTokens: [1]).facts, spans: []))
        #expect(pipe.value(\.restyleStep)?.plan?.activeTokens == [1])
        #expect(pipe.value(\.restyleStep)?.plan?.showsCaret == true)
        await pipe.send(\.isFocused, false)
        await pipe.send(\.restyleChange, .focus(facts: select(3, activeTokens: [1]).facts, spans: []))
        #expect(pipe.value(\.restyleStep)?.plan?.previousActiveTokens == [1])
        #expect(pipe.session.activeTokens.isEmpty)
    }

    @Test func writingToolsRestylesOnlyRewritesOnMacOS() async {
        for (platform, length, restyles) in [
            (EditorPlatform.iOS, 20, false), (.macOS, 3, false), (.macOS, 20, true),
        ] {
            let pipe = TestPipe(MarkdownEditorPipeline(platform: platform)) { TestClock() }
            let log = ActionLog(pipe)
            await pipe.send(\.change, each: [
                .beginWritingTools(selection: selection), .editWritingTools(length: length),
            ])
            await pipe.send(\.editChange, edited(5))
            #expect((pipe.value(\.restyleStep)?.plan != nil) == restyles)
            #expect(pipe.value(\.restyleStep)?.plan?.editedSpan == (restyles ? selection : nil))
            // The session keeps the caret and scroll position, however either one moves.
            await pipe.send(\.selectionChange, select(6, interaction: .keyboard))
            #expect(!log.actions.contains { if case .settle = $0 { true } else { false } })
            await pipe.send(\.change, .endWritingTools(externalChanged: false))
            await pipe.send(\.editChange, edited(7))
            #expect(pipe.value(\.restyleStep)?.settling == .edit)
        }
    }

    @Test func replacementClearsStyleHistory() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        await pipe.send(\.rebuilt, rebuilt(activeTokens: [4], at: 5, fences: FenceCensus(backticks: 2)))
        await pipe.send(\.change, edit(1))
        #expect(pipe.session.hasStyledDocument)
        await pipe.send(\.change, update("a", externalChanged: true))
        #expect(pipe.value(\.restyle) == RestylePlanningStage())
        #expect(!pipe.session.hasStyledDocument)
    }

    @Test func widthRestyleWaitsForQuietAndCancelsOnContentReset() async {
        let clock = TestClock()
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { clock }
        let log = ActionLog(pipe)
        await pipe.send(\.change, update("a"))
        await pipe.send(\.widthChanged)
        clock.advance(by: .milliseconds(100))
        await pipe.send(\.widthChanged)
        #expect(clock.sleeperCount == 1)
        await pipe.send(\.change, each: [edit(1), .baseline, update("a", externalChanged: true, matchesNative: true)])
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .milliseconds(149))
        await pipe.settle()
        #expect(!log.actions.contains(.restyleWidth))
        clock.advance(by: .milliseconds(1))
        await pipe.settle()
        #expect(log.actions.filter { $0 == .restyleWidth }.count == 1)
        for change in [update("other"), update("other", externalChanged: true)] {
            await pipe.send(\.widthChanged)
            await pipe.send(\.change, change)
            #expect(clock.sleeperCount == 0)
        }
        clock.advance(by: .seconds(1))
        await pipe.settle()
        #expect(log.actions.filter { $0 == .restyleWidth }.count == 1)
    }

    // MARK: CodeBlockDeliveryStage

    @Test func newSubscriberHearsOneMeasurementHoweverOftenItIsRequested() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        let log = ActionLog(pipe)
        await pipe.send(\.codeBlockChange, .request)
        #expect(log.actions.isEmpty)
        await pipe.send(\.codeBlockChange, each: [.attach, .request, .replay, .request])
        #expect(log.actions == [.measureCodeBlocks(ensuresLayout: true)])
        await pipe.send(\.codeBlockChange, .codeBlocksMeasured(changed: false, ensuredLayout: true))
        #expect(log.actions.last == .deliverCodeBlocks)
        log.actions = []
        await pipe.send(\.codeBlockChange, .request)
        await pipe.send(\.codeBlockChange, .codeBlocksMeasured(changed: false, ensuredLayout: false))
        #expect(log.actions == [.measureCodeBlocks(ensuresLayout: false)])
        await pipe.send(\.codeBlockChange, .codeBlocksMeasured(changed: true, ensuredLayout: false))
        #expect(log.actions.last == .deliverCodeBlocks)
        await pipe.send(\.codeBlockChange, .replay)
        await pipe.send(\.codeBlockChange, .codeBlocksMeasured(changed: false, ensuredLayout: false))
        #expect(log.actions.last == .deliverCodeBlocks)
        log.actions = []
        await pipe.send(\.codeBlockChange, each: [.request, .detach])
        #expect(log.actions.isEmpty)
    }

    @Test func writingToolsHoldsMeasurementsUntilItEnds() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        let log = ActionLog(pipe)
        await pipe.send(\.systemWritingTools, true)
        await pipe.send(\.codeBlockChange, each: [.attach, .measure])
        #expect(log.actions.isEmpty)
        await pipe.send(\.systemWritingTools, false)
        #expect(log.actions == [.measureCodeBlocks(ensuresLayout: true)])
    }

    @Test func measuringHappensAtOnceUnlessItHasToWait() {
        for (holdsUpdates, isUpdating) in [(false, false), (false, true), (true, false)] {
            let waits = holdsUpdates || isUpdating
            #expect(CodeBlockDeliveryStage(hasSubscriber: true).receiving(
                .measure, holdsUpdates: holdsUpdates, isDue: false, isUpdating: isUpdating, widthChanged: false,
            ) == (
                CodeBlockDeliveryStage(hasSubscriber: true, isPending: waits),
                waits ? nil : .measure(ensuresLayout: true),
            ))
        }
    }

    @Test func contentResetForgetsLayoutButKeepsTheSubscriber() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        let log = ActionLog(pipe)
        await pipe.send(\.change, update("a"))
        await pipe.send(\.codeBlockChange, .attach)
        await pipe.send(\.codeBlockChange, .codeBlocksMeasured(changed: true, ensuredLayout: true))
        await pipe.send(\.change, update("b"))
        #expect(pipe.value(\.codeBlocks) == CodeBlockDeliveryStage(hasSubscriber: true))
        await pipe.send(\.codeBlockChange, .replay)
        #expect(log.actions.last == .measureCodeBlocks(ensuresLayout: true))
        await pipe.send(\.codeBlockChange, .layoutEnsured)
        await pipe.send(\.widthChanged)
        #expect(log.actions.last == .measureCodeBlocks(ensuresLayout: true))
    }

    // MARK: PresentationFlushStage

    @Test func presentationRequestsShareOneFlush() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        let log = ActionLog(pipe)
        await pipe.send(\.presentationWork, each: [
            PresentationWork(annotations: .all), PresentationWork(tables: true), PresentationWork(components: true),
            PresentationWork(annotations: .visible, tables: true),
        ])
        #expect(log.actions == [.present(PresentationWork(annotations: .all, components: true, tables: true))])
        #expect(pipe.value(\.presentation) == PresentationFlushStage())
    }

    @Test func theWiderAnnotationRequestWins() {
        typealias Annotations = PresentationWork.Annotations
        let requests: [(Annotations, Annotations, Annotations)] = [
            (.none, .none, .none), (.none, .visible, .visible), (.visible, .visible, .visible),
            (.none, .all, .all), (.visible, .all, .all), (.all, .all, .all),
        ]
        for (first, second, merged) in requests {
            #expect(first.merging(second) == merged)
            #expect(second.merging(first) == merged)
        }
    }

    @Test func contentResetDropsOverlayWorkButStillTellsTheController() async {
        #expect(PresentationFlushStage(pending: PresentationWork(annotations: .all, tables: true)).receiving(
            nil, contentReset: true, isDue: false, isUpdating: true, sessionChanged: false,
        ) == (PresentationFlushStage(pending: PresentationWork(controller: true)), nil))

        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        let log = ActionLog(pipe)
        await pipe.send(\.change, each: [update("a"), update("b")])
        #expect(log.actions == [
            .updateDocument(.keep),
            .updateDocument(.switchDocument(from: "a")),
            .present(PresentationWork(controller: true)),
        ])
    }

    @Test func sessionReachesTheControllerAfterAViewUpdate() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        let log = ActionLog(pipe)
        await pipe.send(\.isFocused, true)
        #expect(log.actions == [.present(PresentationWork(controller: true))])
        log.actions = []
        var whenItChanged: [EditorAction] = []
        pipe.observeTurn = { turn in
            let snapshot = MarkdownEditorPipeline.EffectSnapshot(turn: turn)
            if snapshot.sessionChange != nil { whenItChanged += snapshot.actions ?? [] }
            log.actions += snapshot.actions ?? []
        }
        await pipe.send(\.isUpdating, true)
        await pipe.send(\.isFocused, false)
        await pipe.send(\.isUpdating, false)
        #expect(whenItChanged.isEmpty)
        #expect(log.actions == [.present(PresentationWork(controller: true))])
    }

    /// Telling the controller at once covers what it was still owed, not the overlays.
    @Test(arguments: [false, true])
    func aChangedSessionOvertakesPendingOverlays(isUpdating: Bool) {
        let waiting = PresentationWork(controller: true, tables: true)
        #expect(PresentationFlushStage(pending: waiting).receiving(
            nil, contentReset: false, isDue: false, isUpdating: isUpdating, sessionChanged: true,
        ) == (
            PresentationFlushStage(pending: isUpdating ? waiting : PresentationWork(tables: true)),
            isUpdating ? nil : PresentationWork(controller: true),
        ))
    }

    @Test func actionsKeepOneOrderWithinATurn() async {
        let pipe = TestPipe(MarkdownEditorPipeline(platform: .macOS)) { TestClock() }
        let log = ActionLog(pipe)
        await pipe.send(\.selectionChange, select(4, activeTokens: [1], interaction: .keyboard))
        #expect(log.actions.map(\.name) == ["restyle", "settle", "present"])
        log.actions = []
        await pipe.send(\.editChange, edited(5, activeTokens: [2]))
        #expect(log.actions.map(\.name) == ["restyle", "settle", "present"])
    }

    // MARK: Paragraph selection

    @Test func platformsScopeParagraphsDifferently() {
        let text = "one\n\nthree $x$\nfour" as NSString
        let formula = MarkdownToken(
            kind: .inlineLatex, range: text.range(of: "$x$"), contentRange: text.range(of: "x"), markerRanges: [],
        )
        func paragraphs(_ caret: Int, from previous: Int, on platform: EditorPlatform) -> Set<NSRange> {
            Set(restyledParagraphs(in: text, plan: RestylePlan(
                activeTokens: [], caret: caret, previousActiveTokens: [], previousCaret: previous,
                scope: .selection, showsCaret: true, storageGeneration: 0,
            ), platform: platform, tokens: [formula]))
        }
        let third = text.paragraphRange(for: text.range(of: "three"))
        let fourth = text.paragraphRange(for: text.range(of: "four"))
        #expect(paragraphs(fourth.location, from: third.location, on: .iOS) == [third, fourth])
        // At the end of a text whose last line is empty, AppKit also restyles the line above.
        let ended = "one\n" as NSString
        let plan = RestylePlan(
            activeTokens: [], caret: 4, previousActiveTokens: [], scope: .selection, showsCaret: true,
            storageGeneration: 0,
        )
        let above = NSRange(location: 0, length: 4)
        #expect(restyledParagraphs(in: ended, plan: plan, platform: .macOS, tokens: []).contains(above))
        #expect(!restyledParagraphs(in: ended, plan: plan, platform: .iOS, tokens: []).contains(above))
    }

    @Test func editedParagraphsIncludeTheirNeighbors() {
        let text = "a\nb\nc\nd\ne" as NSString
        var plan = RestylePlan(
            activeTokens: [], caret: 4, editedSpan: TextSpan(length: 1, location: 4), previousActiveTokens: [],
            scope: .edit, showsCaret: true, storageGeneration: 0,
        )
        let paragraphs = Set(restyledParagraphs(in: text, plan: plan, platform: .macOS, tokens: []))
        #expect(paragraphs == [2, 4, 6].reduce(into: []) { $0.insert(NSRange(location: $1, length: 2)) })
        plan.editedSpan = TextSpan(length: 40, location: 90)
        #expect(restyledParagraphs(in: text, plan: plan, platform: .macOS, tokens: []).allSatisfy {
            NSMaxRange($0) <= text.length
        })
    }

    @Test func aClosedDirectiveRestylesAllItsLines() {
        let text = "a\n:::note\nb\nc\n:::\nd\ne" as NSString
        let directive = NSRange(location: 2, length: 15)
        let token = MarkdownToken(
            kind: .containerDirective,
            range: directive,
            contentRange: directive,
            markerRanges: [],
        )
        let plan = RestylePlan(
            activeTokens: [], caret: text.length, closedComponent: 2, previousActiveTokens: [], scope: .spans,
            showsCaret: true, storageGeneration: 0,
        )
        #expect(restyledParagraphs(in: text, plan: plan, platform: .macOS, tokens: [token]) == [
            NSRange(location: 2, length: 16),
        ])
    }

    // MARK: Helpers

    /// Records every action in the order a mounted host would perform them.
    @MainActor
    private final class ActionLog {
        var actions: [EditorAction] = []
        /// Without the updates the controller hears about as a consequence.
        var decisions: [EditorAction] {
            actions.filter {
                if case .present = $0 { false } else { true }
            }
        }

        var publications: [UInt64] {
            actions.compactMap { if case let .publishBinding(revision) = $0 { revision } else { nil } }
        }

        var tableWrites: [TableWrite] {
            actions.compactMap { if case let .writeTable(write) = $0 { write } else { nil } }
        }

        init(_ pipe: TestPipe<MarkdownEditorPipeline>) {
            pipe.observeTurn = { [weak self] turn in
                self?.actions += MarkdownEditorPipeline.EffectSnapshot(turn: turn).actions ?? []
            }
        }
    }

    private func edit(_ revision: UInt64) -> DocumentChange {
        .native(deferred: true, dirty: true, revision: revision)
    }

    private func edited(
        _ caret: Int, activeTokens: Set<Int> = [], fences: FenceCensus = FenceCensus(), generation: UInt64 = 0,
    ) -> PendingEditStage.Change {
        .commit(facts: RestyleFacts(
            activeTokens: activeTokens, caret: CaretContext(location: caret), storageGeneration: generation,
        ), fallback: TextSpan(location: caret), fences: fences)
    }

    /// One sentence without a word or mark that could join a second concept to the first.
    private func namesOneConcept(_ claim: String) -> Bool {
        let words = claim.lowercased().split { !$0.isLetter && $0 != "'" }.map(String.init)
        return !words.isEmpty && claim.dropLast().allSatisfy { $0.isLetter || $0 == " " } && claim.last == "."
            && Set(words).isDisjoint(with: ["also", "and", "as", "both", "or", "plus", "with"])
    }

    /// Opens `table` as Markdown the way the shell does.
    private func reveal(in pipe: TestPipe<MarkdownEditorPipeline>) async {
        await pipe.send(\.isFocused, true)
        await pipe.send(\.tableIntent, .revealTable(location: 8, source: 8))
        await pipe.send(\.selectionChange, select(8, table: table))
        await pipe.send(\.tableIntent, .left)
        #expect(pipe.session.table == TableSessionStage(revealed: 8))
        #expect(pipe.session.activeTokens == [5, 6])
    }

    private func reveal(_ component: CaretComponent, in pipe: TestPipe<MarkdownEditorPipeline>) async {
        let inside = select(component.location + 4, component: component)
        await pipe.send(\.isFocused, true)
        await pipe.send(\.selectionChange, inside)
        await pipe.send(\.componentIntent, .reveal(source: component.location))
        await pipe.send(\.restyleChange, .refresh(facts: inside.facts, spans: []))
        #expect(pipe.session.component.revealed == component.location)
        #expect(pipe.session.activeTokens == [component.token])
    }

    private func rebuilt(
        activeTokens: Set<Int> = [], at caret: Int, fences: FenceCensus = FenceCensus(),
    ) -> RebuiltDocument {
        RebuiltDocument(
            activeTokens: activeTokens, caret: CaretContext(location: caret), fences: fences,
            selection: TextSpan(location: caret),
        )
    }

    private func select(
        _ caret: Int,
        activeTokens: Set<Int> = [],
        component: CaretComponent? = nil,
        followsLink: Bool = false,
        interaction: SelectionChange.Interaction = .other,
        length: Int = 0,
        paragraph: TextSpan = TextSpan(),
        table: CaretTable? = nil,
        task: TextSpan? = nil,
    ) -> SelectionChange {
        SelectionChange(
            facts: RestyleFacts(
                activeTokens: activeTokens,
                caret: CaretContext(location: caret, paragraph: paragraph, task: task),
                component: component,
                storageGeneration: 0,
                table: table,
            ),
            followsLink: followsLink,
            interaction: interaction,
            selection: TextSpan(length: length, location: caret),
        )
    }

    private func update(
        _ documentId: String, externalChanged: Bool = false, matchesNative: Bool = false,
    ) -> DocumentChange {
        .update(documentId: documentId, externalChanged: externalChanged, matchesNative: matchesNative)
    }
}

private extension EditorAction {
    var name: String { String(String(describing: self).prefix { $0 != "(" }) }
}

/// In a mounted editor each deferred action takes one main-actor hop, and an
/// edit made by a callback starts another.
@MainActor
func drainEditorCallbacks() async {
    for _ in 0 ..< 2 {
        await Task { @MainActor in }.value
    }
}
