#if os(macOS)
//
    //  NativeTextView+LayoutHost.swift
    //  MarkdownEngine
//

    import AppKit

    extension NativeTextView {
        var mdBackingScale: CGFloat {
            window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        }

        var mdHighlightConfig: MarkdownHighlightConfig { highlightConfig }

        var mdSelectedRanges: [NSRange] { selectedRanges.map(\.rangeValue) }
    }
#endif
