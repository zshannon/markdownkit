#if os(macOS)
//
    //  NativeTextView+DragSelectBoost.swift
    //  MarkdownEngine
//
    //  Created by Luca Chen on 16.03.26.
//
    //  Mouse-down entry point for the text view, plus the autoscroll-boost timer
    //  that keeps drag-selection moving when the cursor sits near a window edge.
//

    import AppKit

    extension NativeTextView {
        override func mouseDown(with event: NSEvent) {
            defer { leaveHiddenSource() }
            if let toggled = toggleTaskCheckboxIfHit(event: event), toggled {
                return
            }
            if remapClickInParagraphSpacing(event: event) {
                return
            }
            dragStartMouseScreenLoc = NSEvent.mouseLocation
            let boostTimer = Timer(timeInterval: 1.0 / configuration.dragSelection.ticksPerSecond,
                                   repeats: true)
            { [weak self] _ in
                self?.performDragBoostTick()
            }
            RunLoop.current.add(boostTimer, forMode: .common)
            defer {
                boostTimer.invalidate()
                dragStartMouseScreenLoc = nil
            }

            super.mouseDown(with: event)
            // A plain click inside a highlight (no drag, no selection) opens its note.
            if event.clickCount == 1, selectedRange().length == 0,
               let hit = highlights.highlight(at: selectedRange().location)
            {
                onHighlightClick?(hit.id)
            }
        }

        /// `super.mouseDown` runs AppKit's own tracking loop, which only pulls drag and up events off the queue;
        /// wheel and trackpad scrolls wait there until the button is released. The boost timer fires inside that
        /// loop, so it takes them out itself and scrolls.
        private func drainScrollEventsDuringDrag(in scrollView: NSScrollView) {
            let mode = RunLoop.current.currentMode ?? .eventTracking
            var dy: CGFloat = 0
            var dx: CGFloat = 0
            while let event = NSApp
                .nextEvent(matching: .scrollWheel, until: .distantPast, inMode: mode, dequeue: true)
            {
                let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
                dy += event.scrollingDeltaY * unit
                dx += event.scrollingDeltaX * unit
            }
            guard dy != 0 || dx != 0 else { return }
            let origin = scrollView.contentView.bounds.origin
            scrollView.contentView.scroll(to: CGPoint(x: origin.x, y: origin.y - dy))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            (scrollView as? ClampedScrollView)?.clampToInsets()
        }

        func performDragBoostTick() {
            guard let window,
                  let scrollView = enclosingScrollView,
                  let start = dragStartMouseScreenLoc else { return }
            drainScrollEventsDuringDrag(in: scrollView)

            let mouseScreen = NSEvent.mouseLocation
            let dragPolicy = configuration.dragSelection
            // Require real drag movement so a static click at the window edge doesn't scroll.
            guard max(abs(mouseScreen.x - start.x), abs(mouseScreen.y - start.y)) > dragPolicy.movementThreshold
            else { return }

            let mouseInWin = window.convertPoint(fromScreen: mouseScreen)
            let direction: CGFloat
            if mouseInWin.y <= dragPolicy.edgeTriggerDistance {
                direction = 1.0
            } else if mouseInWin.y >= window.frame.height - dragPolicy.edgeTriggerDistance {
                direction = -1.0
            } else {
                return
            }

            let origin = scrollView.contentView.bounds.origin
            scrollView.contentView.scroll(to: CGPoint(
                x: origin.x,
                y: origin.y + dragPolicy.scrollStepPerTick * direction,
            ))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            (scrollView as? ClampedScrollView)?.clampToInsets()
        }
    }

#endif
