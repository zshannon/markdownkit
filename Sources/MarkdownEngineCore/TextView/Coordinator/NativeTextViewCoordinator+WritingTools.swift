#if os(macOS)
//
    //  NativeTextViewCoordinator+WritingTools.swift
    //  MarkdownEngine
//
    //  Created by Luca Chen on 16.03.26.
//
    //  macOS 15+ Writing Tools integration: pauses styling during the session, re-syncs results on end, fixes child
    //  window position, and recovers from Apple's stale-accept-action bug after mid-session Cmd+Z.
//

    import AppKit

    extension NativeTextViewCoordinator {
        @available(macOS 15.0, *)
        public func textViewWritingToolsWillBegin(_ textView: NSTextView) {
            beginWritingTools(in: textView)
            captureChildWindow(of: textView)
        }

        @available(macOS 15.0, *)
        public func textViewWritingToolsDidEnd(_: NSTextView) {
            endWritingTools()
        }

        // MARK: - Child window (Done/Original panel) position fix

        /// The panel opens some time after the session does, and nothing announces it.
        private func captureChildWindow(of textView: NSTextView) {
            wtChildWindowTask?.cancel()
            wtChildWindowTask = Task { @MainActor [weak self, weak textView] in
                for _ in 0 ..< 20 {
                    guard await (try? Task.sleep(for: .milliseconds(50))) != nil, !Task.isCancelled,
                          let self, let textView, session.writingTools.isActive else { return }
                    captureChildWindowIfNeeded(textView: textView)
                    if wtChildWindow != nil { return }
                }
            }
        }

        func cancelChildWindowFix() {
            wtChildWindowTask?.cancel()
            wtChildWindowTask = nil
        }

        private func captureChildWindowIfNeeded(textView: NSTextView) {
            guard wtChildWindow == nil,
                  let mainWindow = textView.window,
                  let childWin = mainWindow.childWindows?.first(where: { $0.isVisible }) else { return }
            wtChildWindow = childWin
            wtInitialChildOrigin = childWin.frame.origin
        }

        func fixWritingToolsChildWindowIfNeeded(textView _: NSTextView) {
            guard let childWin = wtChildWindow,
                  let correctOrigin = wtInitialChildOrigin else { return }

            let frame = childWin.frame
            let needsFix = abs(frame.origin.x - correctOrigin.x) > 0.5 || abs(frame.origin.y - correctOrigin.y) > 0.5
            if needsFix {
                var fixed = frame
                fixed.origin = correctOrigin
                childWin.setFrame(fixed, display: false)
            }
        }
    }

#endif
