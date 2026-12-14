#if canImport(AppKit)
    import AppKit

    /// Watches for the end of a press of the primary button, until the watch is released.
    ///
    /// That is the button coming up, or a menu starting to track: a menu the press opened (a
    /// control-click's context menu) takes the mouse-up, which no local monitor then sees.
    final class ReleaseWatch {
        private let monitor: Any?
        private let menuObserver: any NSObjectProtocol

        /// - Parameter onRelease: For a mouse-up, runs before the view gets its `mouseUp`.
        @MainActor
        init(onRelease: @escaping @MainActor () -> Void) {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { event in
                MainActor.assumeIsolated { onRelease() }
                return event
            }
            menuObserver = NotificationCenter.default.addObserver(
                forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
            ) { _ in
                MainActor.assumeIsolated { onRelease() }
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
            NotificationCenter.default.removeObserver(menuObserver)
        }
    }
#endif
