#if canImport(AppKit)
    import AppKit

    /// A local monitor for the primary button coming up, removed when the watch is released.
    final class MouseUpWatch {
        private let monitor: Any?

        /// - Parameter onMouseUp: Runs before the view under the pointer gets its `mouseUp`.
        @MainActor
        init(onMouseUp: @escaping @MainActor () -> Void) {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { event in
                MainActor.assumeIsolated { onMouseUp() }
                return event
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
#endif
