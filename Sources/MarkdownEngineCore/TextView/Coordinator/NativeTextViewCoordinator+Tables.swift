#if os(macOS)
//
    //  NativeTextViewCoordinator+Tables.swift
    //  MarkdownEngine
//
    //  Tables stay rendered (and edited through `TableGridView`) unless the user
    //  picked "Edit as Markdown" for one.
//

    import AppKit

    extension NativeTextViewCoordinator {
        /// Shows the table starting at `location` as raw markdown and puts the caret in it.
        func revealTableSource(at location: Int, in textView: NativeTextView) {
            textView.window?.makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location: location, length: 0))
            refreshTable(at: location, in: textView)
        }
    }
#endif
