# Architecture

## Source layout

```bash
Sources/
├── MarkdownEngine/                          # core target — zero deps
│   ├── Configuration/                       # MarkdownEditorConfiguration + MarkdownEditorTheme
│   ├── Services/                            # 3 protocols, no-op defaults
│   ├── Parser/                              # two-phase AST: BlockParser → InlineParser → DocumentAST (+ token projection)
│   ├── Styling/                             # MarkdownASTStyler (AST walk) + MarkdownStyler facade for NSImage passes
│   ├── Renderer/                            # LayoutBridge, MarkdownTextLayoutFragment
│   ├── Input/                               # MarkdownInputHandler + MarkdownListHandler
│   ├── TextView/
│   │   ├── NativeTextViewWrapper.swift      # SwiftUI entry point (NSViewRepresentable)
│   │   ├── NativeTextViewContainer.swift    # the scroll view's documentView: header band + text column stacking
│   │   ├── ScrollingHeaderController.swift  # scroll-away header: hosting, collapse/expand, teardown
│   │   ├── ClampedScrollView.swift          # scroll range clamped to real content height
│   │   ├── NativeTextView/                  # AppKit subclass + UX extensions (paste, drag-select, …)
│   │   └── Coordinator/                     # NSTextViewDelegate split by concern (restyling, find, …)
│   └── MarkdownEngine.docc/                 # DocC catalog
├── MarkdownEngineCodeBlocks/                # opt-in SPM product — pulls in HighlighterSwift
│   └── HighlighterSwiftBridge.swift         # SyntaxHighlighter conformance
└── MarkdownEngineLatex/                     # opt-in SPM product — pulls in SwiftMath
    └── SwiftMathBridge.swift                # LatexRenderer conformance
```

The rest of this file is a per-directory tour, in the order text flows
through the engine.

## [`Parser/`](Sources/MarkdownEngine/Parser): text → AST → tokens

A two-phase AST pipeline following CommonMark's model — block structure first,
inline content second. There is no regex tokenizer anymore; the structural
regexes are gone, replaced by hand-written scanners and a real syntax tree.

1. **`BlockParser`** splits the document into a flat, gap-free (tiling)
   sequence of `Block`s: `heading`, `paragraph`, `blockquote`, `list`,
   `fencedCode`, `blockLatex`, `table`, `thematicBreak`, `blank`, and the
   `remark-directive` blocks `leafDirective` and `containerDirective`. Hand-written
   line scanners. It memoizes the last parse (UTF-16 buffer cache) so the
   per-keystroke callers share one line-scan.
2. **`InlineParser`** turns a single inline-bearing block's text into an inline
   AST (`[InlineNode]`) with correct CommonMark precedence: code spans →
   escapes → link family (`![…](…)`, `[…](…)`, `~~…~~`,
   `$…$`) → emphasis (`*`/`_` delimiter runs) → `buildTree`. Each pass claims
   spans only in regions not already claimed, so there are never partial
   overlaps and the tree is a clean containment tree. That invariant is also
   what keeps the pass linear in span count: claimed ranges are consulted
   through a cursor rather than rescanned, and `buildTree` derives containment
   from a sort instead of comparing spans pairwise.
3. **`MarkdownAST` / `DocumentAST.parse`** combines the two into the semantic
   document AST — `[BlockNode]`, each inline-bearing block carrying its parsed
   `[InlineNode]` children in absolute document coordinates. `BlockNode`,
   `InlineNode`, and `ListItem` are defined here.

**Tokens are now a projection of the AST, not the source of truth.**
`MarkdownTokenizer` is just a namespace; its entry point `parseTokensViaAST`
(implemented in **`BlockScopedTokenizer`** — the live tokenization pipeline)
walks each `BlockParser` block and emits the legacy flat `[MarkdownToken]`
shape: block-level tokens (heading, blockquote, fenced code, table, block
LaTeX) come from **`BlockLevelTokenizer`** (hand scanners), inline tokens from
the AST via **`InlineASTAdapter`** (`[InlineNode]` → `[MarkdownToken]`). Token
shapes are reproduced 1:1 from the old regex tokenizer (parity-checked), so the
consumers that still read tokens — the NSImage render passes, code-block
handling, `MarkdownInputHandler`, `ContextMenu`, and `MarkdownDetection`
(caret-aware active-token indices) — keep working unchanged.

**Invariant:** Directives (`MarkdownDirective`) parse the same whatever an editor
has registered with `.components { … }`. The parse caches are shared by every
editor in the process, so the registry stays out of the parser. A container's
body is raw text to the editor around it. The grammar tracks
[`remark-directive` 4.0.0](https://github.com/remarkjs/remark-directive/tree/23b8f416da165b6ddaa4c5e7e82addaf6dcb96a9)
and [`micromark-extension-directive` 4.0.0](https://github.com/micromark/micromark-extension-directive/tree/d56ea8df2d3308f4f302ac2b260a2b700172f63b)
([`directive-text.js`](https://github.com/micromark/micromark-extension-directive/blob/d56ea8df2d3308f4f302ac2b260a2b700172f63b/dev/lib/directive-text.js),
[`directive-leaf.js`](https://github.com/micromark/micromark-extension-directive/blob/d56ea8df2d3308f4f302ac2b260a2b700172f63b/dev/lib/directive-leaf.js),
[`directive-container.js`](https://github.com/micromark/micromark-extension-directive/blob/d56ea8df2d3308f4f302ac2b260a2b700172f63b/dev/lib/directive-container.js),
[`factory-name.js`](https://github.com/micromark/micromark-extension-directive/blob/d56ea8df2d3308f4f302ac2b260a2b700172f63b/dev/lib/factory-name.js),
[`factory-label.js`](https://github.com/micromark/micromark-extension-directive/blob/d56ea8df2d3308f4f302ac2b260a2b700172f63b/dev/lib/factory-label.js),
[`factory-attributes.js`](https://github.com/micromark/micromark-extension-directive/blob/d56ea8df2d3308f4f302ac2b260a2b700172f63b/dev/lib/factory-attributes.js),
[`test/index.js`](https://github.com/micromark/micromark-extension-directive/blob/d56ea8df2d3308f4f302ac2b260a2b700172f63b/test/index.js)).

**Invariant:** Ranges everywhere are absolute UTF-16 `NSRange`s into the source
(the editor is TextKit-2 / `NSTextView`-based, so UTF-16 offsets are the native
currency).

**Invariant:** Parsing is incremental. With `scopedRanges`, `DocumentAST.parse`
parses inlines only for blocks intersecting the edit, and `BlockScopedTokenizer`
memoizes per-block tokens (substring → tokens, FIFO-capped) — so a keystroke
re-parses one block, not the whole document (≈ O(edit)).

## [`Services/`](Sources/MarkdownEngine/Services): how does the engine talk to your app?

`MarkdownEditorServices.swift` declares the three service protocols. Each is
called synchronously when its construct is styled or rendered: `ImageProvider`
from the image render pass, `SyntaxHighlighter` from code styling, `LatexRenderer` from the LaTeX
render passes.

**Invariant:** Service callbacks are synchronous and run on the main actor. If an embedder's
implementation is slow, it caches (both bundled bridges do); the engine never
async-renders.

## [`Styling/`](Sources/MarkdownEngine/Styling): how does the AST become attributes?

`MarkdownASTStyler.styleAttributes()` is the live styler. It walks the document
AST and emits `[StyledRange]`, **composing** attributes on descent: a heading
sets a large bold font, descending into bold adds the bold trait (keeping the
size), into italic adds italic — so nested / combined inline styles stack
instead of overwriting each other. (Composition is what the old flat pass
pipeline got wrong, e.g. the shrinking bold in `# **n*o*des**`.)

`MarkdownStyler.styleAttributes()` (`MarkdownStyler.swift:43`) is now a thin
facade: it builds the `StylingContext`, runs the AST styler for all text
styling, then appends the passes that still render **NSImages** and therefore
still consume tokens — block / inline LaTeX (`+Latex`), image embeds and image
links (`+Images`), and rendered tables (`+Tables`). `MarkdownStyler+TaskCheckboxes`
and `+BulletMarkers` no longer style (the AST styler does); they keep only the
caret / selection range helpers (`taskSyntaxRange`, `bulletSyntaxRange`,
`hrLineRange`) the text-view delegate uses.

`+Components` collapses directives the same way, but leaves the measured size of a live
SwiftUI view free instead of attaching an image. The coordinator resolves which directives
have a component and measures their views first (`ComponentOverlayController.resolve`), so
the styler itself never sees SwiftUI.

If the coordinator passes `scopedRanges`, only the intersecting blocks are
re-styled — the optimization that keeps per-keystroke restyling cheap.

**Invariant:** Markers shrink, they don't disappear. Inactive markers render at
`hiddenMarkerFontSize`; they're never removed from text storage. Every
selection / copy / find / undo bug downstream traces back to violating this.

## [`Renderer/`](Sources/MarkdownEngine/Renderer): TextKit 2 layout

Thin wrappers around `NSTextLayoutManager` (`LayoutBridge.swift`), a custom
`MarkdownTextLayoutFragment` for precise positioning. Images and LaTeX results are cached by the
embedder-supplied bridges, keyed by a fingerprint so they invalidate when
the embedder says so.

## [`Input/`](Sources/MarkdownEngine/Input): typing-time helpers

`MarkdownInputHandler.swift` handles auto-wrap for `$…$` / `$$…$$`.
`MarkdownListHandler.swift` handles list continuation, indent / outdent, and
task-checkbox toggling on Enter / Tab / Backspace. Both run synchronously inside
the text-view delegate.

## [`TextView/`](Sources/MarkdownEngine/TextView): NSTextView + SwiftUI bridge

The entry point is `NativeTextViewWrapper.swift` — an `NSViewRepresentable` that
owns the coordinator and the configured text view.

The scroll view's `documentView` is **always** `NativeTextViewContainer`, never
the text view itself. The container stacks up to three kinds of siblings in a
flipped coordinate space: the optional scroll-away header band at the top (a
clipped `NSHostingView` managed by `ScrollingHeaderController`, reserved height
mirrored into `container.headerHeight`), the `NativeTextView` at
`y = headerHeight` (centered at a fixed width when
`configuration.readingWidth` is set), and — in reading-column mode — the
full-width wide-table breakout overlays. Anything that converts between
text-view-local rects and scroll/document space must lift by the text view's
origin inside the container (`convert(_:to:)` or `frame.origin`); see
`viewRect(forCharacterRange:)` and the find-in-document paths for the pattern.

Two sub-folders matter:

- `NativeTextView/` — extensions on the AppKit subclass (paste, drag-select
  boost, spell policy, caret workarounds, frame/overscroll management)
- `Coordinator/` — `NSTextViewDelegate` glue, split by concern (restyling,
  writing-tools, find, code-blocks, inline selection, autocorrect)

`ComponentOverlayController` keeps one live view per directive that has a component and puts
it over the space the styler left. `EditorComponentSession` is what the user and the views do
with them: stepping into the source, deleting, writing props back.

**Invariant:** A component is found through the storage, never through a remembered range. Its
directive's whole source carries `.componentID`, which moves with the text, survives a rewrite of
the directive, and leads to the view. Whether a directive is open as Markdown is the pipe's to
know (`ComponentSessionStage`).

**Invariant:** Nothing takes another height while the caret is dragged. The stages hold every
`.drag` until another interaction reports where it ended, and `CaretStage` keeps where it began.
A component that takes another size on its own meanwhile restyles with what the drag left open, and
so does a rebuild: both style with the pipe's `heldCaret`, never with the live selection.
AppKit reports the end on mouse up. UIKit says nothing, so `MarkdownUITextView+Caret` watches the
floating cursor and the loupe gesture. `cancelCaretDrag` forgets both, and the pipe's drag with
them, when the document, the rendering mode, the focus or the editor itself goes. On either platform
the pipe ends its drag when the focus or the document goes, and the shell calls `cancelDrag` for the rest.

Application of `[StyledRange]` to text storage happens in
`Coordinator/NativeTextViewCoordinator+Restyling.swift` →
`rebuildTextStorageAndStyle()`, which tokenizes via `parseTokensViaAST` and
calls `MarkdownStyler.styleAttributes()`.

## [`Configuration/`](Sources/MarkdownEngine/Configuration): the tunables

`MarkdownEditorConfiguration` is a struct of structs — one nested group per
concern (headings, codeBlock, blockLatex, overscroll, markers, lists, …) —
passed by reference into the styler via the `StylingContext`.
`MarkdownEditorTheme` is its colour sub-field.
