/// A UTF-16 range as plain integers, so stages never touch Foundation.
struct TextSpan: Equatable, Sendable {
    var length = 0
    var location = 0

    var end: Int { location + length }
}

enum EditorPlatform: Sendable {
    case iOS
    case macOS
}

/// The syntax around a caret that has no token of its own, yet reveals or
/// collapses as the caret crosses it.
struct CaretContext: Equatable, Sendable {
    var bullet: TextSpan?
    let location: Int
    var paragraph = TextSpan()
    var rule: TextSpan?
    var task: TextSpan?

    func restyles(after previous: Self?, platform: EditorPlatform) -> Bool {
        bullet != previous?.bullet || rule != previous?.rule || task != previous?.task
            || platform == .iOS && paragraph != previous?.paragraph
    }
}

/// What the editor styles around its caret, which is nothing while it shows none.
struct StyledCaret: Equatable, Sendable {
    var activeTokens: Set<Int> = []
    var context: CaretContext?
}

/// The directive around or beside the caret, if the editor has a component for it.
struct CaretComponent: Equatable, Sendable {
    enum Position: Sendable {
        /// At the start of the source.
        case before
        /// At the end of the source.
        case behind
        /// Among characters that are hidden unless the source is revealed.
        case inside
    }

    let location: Int
    var position = Position.behind
    /// The token to show as Markdown if this directive is the revealed one.
    let token: Int
}

/// The table source holding the caret, in an editor that shows tables as grids.
struct CaretTable: Equatable, Sendable {
    /// Nil until the table's grid is on screen.
    var gridRows: Int?
    let span: TextSpan
    /// The tokens to show as Markdown if this table is the revealed one.
    var tokens: Set<Int> = []
}

/// The fences that decide how far a block reaches. Whatever is below one restyles with it.
struct FenceCensus: Equatable, Sendable {
    var backticks = 0
    /// The colons of every line that opens a container directive, and of every line that closes
    /// one as a negative count, in document order.
    var directives: [Int] = []
}

/// What the shell read from the text view when something changed.
struct RestyleFacts: Equatable, Sendable {
    /// Without those of `component` and `table`, since only the pipe knows whether they are revealed.
    let activeTokens: Set<Int>
    let caret: CaretContext
    var component: CaretComponent?
    let storageGeneration: UInt64
    var table: CaretTable?
}

/// The shell styled the whole document from scratch.
struct RebuiltDocument: Equatable, Sendable {
    let activeTokens: Set<Int>
    /// Nil if the editor shows no caret.
    let caret: CaretContext?
    let fences: FenceCensus
    let selection: TextSpan
}

struct SelectionChange: Equatable, Sendable {
    enum Interaction: Sendable {
        case click
        case drag
        case keyboard
        /// The shell put the caret beside a table whose grid it left.
        case leftTable
        case other

        /// Whether a caret that lands in a directive's hidden source opens it. The mouse can
        /// miss a component and hit the characters behind it.
        var opensComponents: Bool {
            switch self {
            case .click, .drag: false
            case .keyboard, .leftTable, .other: true
            }
        }

        /// Moves the platform's text view does not scroll to by itself.
        var revealsCaret: Bool {
            switch self {
            case .click, .drag, .other: false
            case .keyboard, .leftTable: true
            }
        }
    }

    let facts: RestyleFacts
    /// A click on a rendered link navigates without revealing its source.
    var followsLink = false
    var interaction = Interaction.other
    let selection: TextSpan
}

/// Document contents stay in the coordinator. These are the results of its
/// literal comparisons of binding, last synchronized text and native storage.
enum DocumentChange: Equatable, Sendable {
    case baseline
    case beginWritingTools(selection: TextSpan)
    case editWritingTools(length: Int)
    case endWritingTools(externalChanged: Bool)
    case native(deferred: Bool, dirty: Bool, revision: UInt64)
    case undoWritingTools
    case update(documentId: String, externalChanged: Bool, matchesNative: Bool)
}
