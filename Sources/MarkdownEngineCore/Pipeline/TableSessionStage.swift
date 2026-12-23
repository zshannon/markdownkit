import EffectSwift

/// UTF-16 table start and zero-based grid coordinates.
struct TableCellFocus: Equatable, Sendable {
    let column: Int
    let row: Int
    var tableLocation: Int
}

/// A grid on screen.
struct TableShape: Equatable, Sendable {
    let columns: Int
    let location: Int
    let rows: Int

    func contains(_ cell: TableCellFocus) -> Bool {
        cell.tableLocation == location && cell.column >= 0 && cell.column < columns
            && cell.row >= 0 && cell.row < rows
    }
}

/// One user action on a grid, or one fact the shell reports after carrying out a `TableWrite`.
/// Locations are the ones the grids were last rendered at.
enum TableIntent: Equatable, Sendable {
    case blurCell(location: Int)
    case commitCell(location: Int, next: TableCellFocus?, writes: Bool)
    case concealTable
    case dismiss
    case focusCell(TableCellFocus)
    case leaveTable(below: Bool, location: Int)
    case left
    case reconcile(TableShape, from: Int, replaced: Bool)
    case removeTable(location: Int)
    case rendered([TableShape], revision: UInt64)
    case revealTable(location: Int, source: Int)
    case written(location: Int?, revision: UInt64)
}

/// The edited table itself stays with its grid, which stages it before sending the intent.
enum TableWrite: Equatable, Sendable {
    case closeCell(location: Int)
    case editCell(TableCellFocus)
    case leaveTable(below: Bool, location: Int)
    case releaseKeyboard
    case revealTable(location: Int, source: Int)
    case writeTable(holdsKeyboard: Bool, location: Int)
}

/// What one turn did to the tables.
struct TableStep: Equatable, Sendable {
    /// Where the source starts that no longer shows as Markdown.
    var closedReveal: Int?
    /// The caret went into a grid instead of the source it landed in.
    var enteredGrid = false
    var writes: [TableWrite] = []
}

struct TableSessionStage: Equatable, Sendable {
    enum Cell: Equatable, Sendable {
        case editing(TableCellFocus)
        /// The table just written has yet to render, at `revision` once the shell has written it.
        case hopping(revision: UInt64? = nil, to: TableCellFocus)
        case idle
        /// The shell is moving the caret out of a grid.
        case leaving
    }

    var active: TableCellFocus? { if case let .editing(cell) = cell { cell } else { nil } }
    var cell = Cell.idle
    var isEditing: Bool { cell != .idle }
    var isTransitioning: Bool { pending != nil || cell == .leaving }
    var pending: TableCellFocus? { if case let .hopping(_, cell) = cell { cell } else { nil } }
    /// Where the table shown as Markdown starts. The caret is inside it, even while
    /// AppKit edits a cell of another table. UIKit ends the reveal with the focus.
    var revealed: Int?

    /// The caret's table after an edit or a restyle. Text changed above a revealed
    /// table moves it with its caret, until the caret is in no table at all.
    func following(_ table: CaretTable?) -> (Self, TableStep?) {
        // While the shell reveals a table, its caret has yet to get there.
        guard revealed != nil, cell != .leaving else { return (self, nil) }
        var next = self
        next.revealed = table?.span.location
        return table == nil ? step(to: next) : (next, nil)
    }

    func receiving(_ intent: TableIntent?, platform: EditorPlatform) -> (Self, TableStep?) {
        var next = self
        switch intent {
        case let .blurCell(location):
            next.close(location)
            // The hidden field may still hold the keyboard for the cell that never opened.
            return step(
                to: next, writes: [.closeCell(location: location)] + (platform == .iOS ? [.releaseKeyboard] : []),
            )
        case let .commitCell(location, cell, writes):
            // Focusing a cell in another table commits this one after the hop.
            next.close(location)
            guard writes else {
                guard let cell else { return step(to: next, writes: [.closeCell(location: location)]) }
                next.cell = .editing(cell)
                return step(to: next, writes: [.editCell(cell)])
            }
            if let cell { next.cell = .hopping(to: cell) }
            return step(to: next, writes: [
                .writeTable(holdsKeyboard: next.holdsKeyboard(on: platform), location: location),
            ])
        case .concealTable:
            next.revealed = nil
        case .dismiss:
            return idle(on: platform)
        case let .focusCell(cell):
            next.cell = .editing(cell)
            return step(to: next, writes: [.editCell(cell)])
        case let .leaveTable(below, location):
            // The caret lands beside this grid, which is outside any revealed table.
            return step(to: Self(cell: .leaving), writes: [.leaveTable(below: below, location: location)])
        case .left:
            if cell == .leaving { next.cell = .idle }
        case let .reconcile(shape, previous, replaced):
            guard var cell = active, cell.tableLocation == previous else { break }
            cell.tableLocation = shape.location
            next.cell = .editing(cell)
            guard replaced || !shape.contains(cell) else { break }
            next.cell = .idle
            return step(to: next, writes: [.closeCell(location: shape.location)])
        case let .removeTable(location):
            next.close(location)
        case let .rendered(grids, revision):
            guard case let .hopping(written?, cell) = cell else { break }
            // A later character edit must not send this hop to another table at the same offset.
            guard revision == written, grids.contains(where: { $0.contains(cell) }) else { return idle(on: platform) }
            next.cell = .editing(cell)
            return step(to: next, writes: [.editCell(cell)])
        case let .revealTable(location, source):
            return step(
                to: Self(cell: .leaving, revealed: source),
                writes: [.revealTable(location: location, source: source)],
            )
        case let .written(location, revision):
            guard var cell = pending else { break }
            guard let location else { return idle(on: platform) }
            cell.tableLocation = location
            next.cell = .hopping(revision: revision, to: cell)
        case nil:
            break
        }
        return step(to: next)
    }

    /// Other contents take every table with them, so nothing is left to restyle. Only
    /// the keyboard held for a hop has to be let go.
    func resetting(platform: EditorPlatform) -> (Self, TableStep?) {
        Self(cell: cell).idle(on: platform)
    }

    /// Closes revealed source the caret has left, and hands a caret that lands in
    /// a table's hidden source to its grid. A drag does neither until it ends.
    func selecting(
        _ change: SelectionChange,
        isEditPending: Bool,
        isFocused: Bool,
        platform: EditorPlatform,
        previousCaret: Int?,
    ) -> (Self, TableStep?) {
        guard change.interaction != .drag else { return (self, nil) }
        // The edit may have moved the revealed table, which `following` finds once it commits.
        if isEditPending, platform == .iOS || revealed != nil { return (self, nil) }
        var next = self
        if revealed != change.facts.table?.span.location { next.revealed = nil }
        guard next.revealed == nil, isFocused, cell != .leaving, change.selection.length == 0,
              let table = change.facts.table, let rows = table.gridRows else { return step(to: next) }
        // Coming from below → last row, otherwise → first row.
        let row = (previousCaret ?? 0) > table.span.end ? rows - 1 : 0
        let entered = TableCellFocus(column: 0, row: row, tableLocation: table.span.location)
        next.cell = .editing(entered)
        return step(enteredGrid: true, to: next, writes: [.editCell(entered)])
    }

    private mutating func close(_ location: Int) {
        if active?.tableLocation == location { cell = .idle }
    }

    /// UIKit drops the keyboard between two fields unless a hidden field holds it
    /// until the written table has rendered its next cell.
    private func holdsKeyboard(on platform: EditorPlatform) -> Bool {
        platform == .iOS && pending != nil
    }

    private func idle(on platform: EditorPlatform) -> (Self, TableStep?) {
        step(to: Self(revealed: revealed), writes: holdsKeyboard(on: platform) ? [.releaseKeyboard] : [])
    }

    private func step(enteredGrid: Bool = false, to next: Self, writes: [TableWrite] = []) -> (Self, TableStep?) {
        let step = TableStep(
            closedReveal: next.revealed == revealed ? nil : revealed, enteredGrid: enteredGrid, writes: writes,
        )
        return (next, step == TableStep() ? nil : step)
    }
}

extension TableSessionStage: PipeStageOwnership {
    var owns: String { "The tables open for editing." }
}
