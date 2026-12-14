#if canImport(AppKit)
    import AppKit
    import Foundation
    import OCCTSwift
    import OCCTSwiftViewport
    import Testing
    import os

    @testable import OCCTSwiftCADKit

    /// The click that activates a window, with its empty pick at the press (OCCTSwiftViewport up
    /// to 1.3.8) and at the release (OCCTSwiftViewport#313).
    ///
    /// Releases go through `NSApplication.sendEvent`, which is what runs a local event monitor.
    /// `.serialized`, so one test's release cannot start the clock on another's held press.
    @Suite("Activating click (OCCTSwiftInteraction#99)", .serialized)
    @MainActor
    struct ActivatingClickTests {

        /// Longer than the service's window, so a clock started at the press would have run out.
        private static let longHold = Duration.seconds(
            CADViewportService.activatingClickWindow + 0.2)

        private func serviceWithSelection() throws -> CADViewportService {
            let box = try #require(Shape.box(width: 10, height: 8, depth: 6))
            let service = CADViewportService()
            service.load(box, id: "box")
            let face = try #require(service.resolveFacePick(bodyID: "box", triangleIndex: 0))
            service.select(.face(face))
            return service
        }

        private func deliverEmptyPick(to service: CADViewportService) async {
            service.controller.handlePick(result: nil)
            // `onPick` hops to the main actor before the service sees the pick.
            await Task { @MainActor in }.value
        }

        private func releaseButton() throws {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
            NSApplication.shared.sendEvent(event)
        }

        @Test("A click held past the window keeps the selection when it picks on release")
        func heldClickPickedOnRelease() async throws {
            let service = try serviceWithSelection()

            service.noteMouseDown(windowWasActive: false)
            try await Task.sleep(for: Self.longHold)
            try releaseButton()
            #expect(service.activatingClickDeadline != .distantFuture, "the release was seen")
            #expect(service.activatingClickRelease == nil)
            // Not through `onPick`: its hop could let a loaded run outlast the window.
            service.handlePick(nil)

            #expect(service.activatingClickDeadline == nil, "the pick was handled")
            #expect(service.selection.count == 1)
        }

        @Test("A pick at the press keeps the selection, and the release does not arm it again")
        func pickAtThePressThenRelease() async throws {
            let service = try serviceWithSelection()

            service.noteMouseDown(windowWasActive: false)
            await deliverEmptyPick(to: service)
            #expect(service.activatingClickDeadline == nil, "the pick was handled")
            #expect(service.selection.count == 1)
            try releaseButton()
            #expect(service.activatingClickDeadline == nil)

            await deliverEmptyPick(to: service)
            #expect(service.selection.isEmpty)
        }

        @Test("An activating press that drags does not swallow the next empty click")
        func draggedPressThenOrdinaryClick() async throws {
            let service = try serviceWithSelection()

            // No pick: OCCTSwiftViewport#313 delivers none for a drag.
            service.noteMouseDown(windowWasActive: false)
            try releaseButton()

            service.noteMouseDown(windowWasActive: true)
            #expect(service.activatingClickRelease == nil)
            await deliverEmptyPick(to: service)
            #expect(service.selection.isEmpty)
        }

        @Test("A menu that takes the release starts the clock too")
        func menuTakesTheRelease() throws {
            let service = try serviceWithSelection()

            service.noteMouseDown(windowWasActive: false)
            NotificationCenter.default.post(
                name: NSMenu.didBeginTrackingNotification, object: NSMenu())

            #expect(service.activatingClickDeadline != .distantFuture)
            #expect(service.activatingClickRelease == nil)
        }

        @Test("A watch let go off the main thread takes its observers with it")
        func watchReleasedOffTheMainThread() async {
            var releases = 0
            let watch = OSAllocatedUnfairLock<ReleaseWatch?>(
                uncheckedState: ReleaseWatch { releases += 1 })

            // The only reference is the lock's, so `deinit` runs off the main thread.
            await Task.detached { watch.withLock { $0 = nil } }.value
            // The removal was queued on the main thread ahead of this.
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            NotificationCenter.default.post(
                name: NSMenu.didBeginTrackingNotification, object: NSMenu())

            #expect(releases == 0)
        }

        @Test("An unanswered press expires after the release, for a clear that has no press")
        func draggedPressThenControllerClear() async throws {
            let service = try serviceWithSelection()

            service.noteMouseDown(windowWasActive: false)
            try releaseButton()
            try await Task.sleep(for: Self.longHold)

            // `clearSelection()` on the controller calls `onPick(nil)` with no mouse-down.
            service.controller.clearSelection()
            await Task { @MainActor in }.value
            #expect(service.selection.isEmpty)
        }
    }
#endif
