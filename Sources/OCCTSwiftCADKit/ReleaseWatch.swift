#if canImport(AppKit)
    import AppKit

    /// Watches for the end of a press of the primary button, until the watch is released.
    ///
    /// That is the button coming up, or a menu starting to track: a menu the press opened (a
    /// control-click's context menu) takes the mouse-up, which no local monitor then sees.
    @MainActor
    final class ReleaseWatch {
        private let registrations: ReleaseRegistrations

        /// - Parameter onRelease: For a mouse-up, runs before the view gets its `mouseUp`.
        init(onRelease: @escaping @MainActor () -> Void) {
            let monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { event in
                MainActor.assumeIsolated { onRelease() }
                return event
            }
            // `queue: .main`, because AppKit does not promise which thread posts this.
            let menuObserver = NotificationCenter.default.addObserver(
                forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated { onRelease() }
            }
            registrations = ReleaseRegistrations(monitor: monitor, menuObserver: menuObserver)
        }

        deinit {
            // The last reference may be let go on any thread; the removal is AppKit's, so it
            // goes to the main one.
            let registrations = registrations
            if Thread.isMainThread {
                registrations.remove()
            } else {
                DispatchQueue.main.async { registrations.remove() }
            }
        }
    }

    /// What a `ReleaseWatch` registered, apart from it so that its `deinit` can hand it to the
    /// main thread. `@unchecked`: the two tokens are opaque and only ever handed back.
    private struct ReleaseRegistrations: @unchecked Sendable {
        let monitor: Any?
        let menuObserver: any NSObjectProtocol

        func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            NotificationCenter.default.removeObserver(menuObserver)
        }
    }
#endif
