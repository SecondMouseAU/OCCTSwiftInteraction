#if os(macOS)
    import AppKit
    import MetalKit
    import OCCTSwiftViewport
    import SwiftUI

    /// A modifier's claim on the primary drag over the viewport, reported as `DragGesture` does.
    ///
    /// `start` and `location` are in the modified view's points: top-left origin, Y down.
    @MainActor
    struct ViewportDrag {
        /// The higher is asked first when two modifiers cover a press.
        let priority: Int
        /// Travel, in points, before `changed` reports; 0 reports the press itself.
        let minimumDistance: CGFloat
        /// The camera the drag must not leave coasting.
        let viewport: ViewportController?
        /// Whether to take the drag that starts at `start`; `false` leaves it to the viewport.
        let claims: (_ start: CGPoint, _ viewSize: CGSize) -> Bool
        let changed: (_ start: CGPoint, _ location: CGPoint, _ viewSize: CGSize) -> Void
        /// Runs after the last `changed`, and not at all for a press that never reported.
        let ended: () -> Void
    }

    /// Takes claimed drags from AppKit's mouse events before `MetalViewportView` sees them.
    ///
    /// The viewport orbits from its own mouse events (OCCTSwiftViewport#127), which the priority of
    /// a SwiftUI gesture does not reach. See `docs/reference/AreaSelection.md`, "The drag on macOS".
    @MainActor
    final class ViewportDragRouter {
        /// Shared, so that two modifiers on one view are asked in a fixed order: AppKit fixes none
        /// between two event monitors.
        static let shared = ViewportDragRouter()

        /// Travel at which a press is a drag to the viewport, not a click (OCCTSwiftViewport#313).
        static let clickThreshold: CGFloat = 3

        private struct Press {
            weak var view: ViewportDragView?
            let start: CGPoint
            /// `changed` has run, so `ended` is owed.
            var reported = false
            /// Travelled far enough not to be a click.
            var dragged = false
        }

        private let views = NSHashTable<ViewportDragView>.weakObjects()
        private var monitor: Any?
        private var press: Press?
        /// `NSApplication.modalWindow`; a test stands in for it, rather than run a modal session.
        var modalWindow: () -> NSWindow? = { NSApplication.shared.modalWindow }

        func add(_ view: ViewportDragView) {
            views.add(view)
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
            ) { event in
                let consumed = MainActor.assumeIsolated { ViewportDragRouter.shared.handle(event) }
                return consumed ? nil : event
            }
        }

        func remove(_ view: ViewportDragView) {
            if press?.view === view { finish() }
            views.remove(view)
            guard views.allObjects.isEmpty, let monitor else { return }
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }

        /// Whether the event is kept from the window, and so from the viewport.
        private func handle(_ event: NSEvent) -> Bool {
            switch event.type {
            case .leftMouseDown:
                begin(event)
                // The viewport keeps the press, to pick it if it turns out to be a click.
                return false
            case .leftMouseDragged:
                return move(event)
            case .leftMouseUp:
                return release(event)
            default:
                return false
            }
        }

        private func begin(_ event: NSEvent) {
            // A press whose release went elsewhere, to a context menu for one.
            finish()
            // The monitor runs before AppKit holds anything back, so this claims only a press
            // AppKit will hand to a viewport: not one on the navigation cube, on a control laid
            // over the viewport, on a disabled view, under a sheet or a modal session, or one
            // that only activates the window.
            guard let window = event.window, !isHeldBack(window),
                let root = window.contentView?.superview ?? window.contentView,
                let target = root.hitTest(event.locationInWindow), Self.isViewport(target),
                !activatesOnly(window, target, event)
            else { return }
            let candidates = Self.captures(of: target, under: root)
                .sorted { ($0.drag?.priority ?? 0) > ($1.drag?.priority ?? 0) }
            for view in candidates {
                let start = view.convert(event.locationInWindow, from: nil)
                guard view.bounds.contains(start), let drag = view.drag,
                    drag.claims(start, view.bounds.size)
                else { continue }
                press = Press(view: view, start: start)
                if drag.minimumDistance <= 0 { report(start) }
                return
            }
        }

        /// Whether a sheet, or another window's modal session, keeps clicks from `window`.
        private func isHeldBack(_ window: NSWindow) -> Bool {
            if window.attachedSheet != nil { return true }
            guard let modal = modalWindow() else { return false }
            return modal !== window && window.sheetParent !== modal && !window.worksWhenModal
        }

        /// Whether `view` is the Metal view of a `MetalViewportView`.
        private static func isViewport(_ view: NSView) -> Bool {
            (view as? MTKView)?.delegate is ViewportRenderer
        }

        /// Whether the click only makes `window` key, so that AppKit does not hand it to `view`.
        private func activatesOnly(_ window: NSWindow, _ view: NSView, _ event: NSEvent) -> Bool {
            window.canBecomeKey && !window.isKeyWindow && !view.acceptsFirstMouse(for: event)
        }

        /// The capture views whose viewport `target` is: those drawn below it, with no other
        /// viewport between.
        ///
        /// `.background` lays a capture view under its modified view, and subviews are ordered
        /// back to front, so the next viewport in that order is the modified one, not another
        /// inset or stacked over it.
        private static func captures(
            of target: NSView, under root: NSView
        ) -> [ViewportDragView] {
            var captures: [ViewportDragView] = []
            func reaches(_ view: NSView) -> Bool {
                if view === target { return true }
                if let capture = view as? ViewportDragView {
                    captures.append(capture)
                } else if isViewport(view) {
                    captures.removeAll()
                }
                return view.subviews.contains(where: reaches)
            }
            return reaches(root) ? captures : []
        }

        private func move(_ event: NSEvent) -> Bool {
            guard var current = press, let view = current.view, let drag = view.drag,
                event.window === view.window
            else { return false }
            let location = view.convert(event.locationInWindow, from: nil)
            let travel = hypot(location.x - current.start.x, location.y - current.start.y)
            current.dragged = current.dragged || travel >= Self.clickThreshold
            press = current
            if current.reported || travel >= drag.minimumDistance { report(location) }
            return true
        }

        private func release(_ event: NSEvent) -> Bool {
            guard let current = press, event.window === current.view?.window else { return false }
            finish()
            // A click goes on to the viewport, which picks it; a drag's release does not, so that
            // the viewport never takes it for a click.
            return current.dragged
        }

        private func report(_ location: CGPoint) {
            guard var current = press, let view = current.view, let drag = view.drag else { return }
            if !current.reported {
                // The viewport never sees this drag, so it cannot stop a coasting model for it.
                drag.viewport?.cameraController.stopInertia()
                current.reported = true
                press = current
            }
            drag.changed(current.start, location, view.bounds.size)
        }

        private func finish() {
            let finished = press
            press = nil
            if let finished, finished.reported { finished.view?.drag?.ended() }
        }
    }

    /// The modified view's frame, for the router.
    ///
    /// It takes no events itself.
    final class ViewportDragView: NSView {
        var drag: ViewportDrag?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                ViewportDragRouter.shared.remove(self)
            } else {
                ViewportDragRouter.shared.add(self)
            }
        }
    }

    /// Lays a `ViewportDragView` behind a modified view.
    struct ViewportDragCapture: NSViewRepresentable {
        let drag: ViewportDrag

        func makeNSView(context: Context) -> ViewportDragView { ViewportDragView() }

        func updateNSView(_ view: ViewportDragView, context: Context) {
            view.drag = drag
        }

        static func dismantleNSView(_ view: ViewportDragView, coordinator: ()) {
            ViewportDragRouter.shared.remove(view)
        }
    }
#endif
