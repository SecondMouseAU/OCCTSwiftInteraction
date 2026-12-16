#if os(macOS)
    import AppKit
    import MetalKit
    import OCCTSwift
    import OCCTSwiftTools
    import OCCTSwiftViewport
    import SwiftUI
    import Testing
    import simd

    @testable import OCCTSwiftAIS

    /// A window nobody sees or can type into, that records the events that reach it.
    ///
    /// It cannot become key unless `keyable`, so AppKit hands it every click. `keyable`, it is a
    /// window that is not yet key.
    private final class HiddenWindow: NSWindow {
        var received: [NSEvent.EventType] = []
        var keyable = false
        /// Stands in for a sheet over the window, without showing one.
        var attached: NSWindow?

        override var canBecomeKey: Bool { keyable }
        override var canBecomeMain: Bool { false }
        override var attachedSheet: NSWindow? { attached }

        override func sendEvent(_ event: NSEvent) {
            received.append(event.type)
            super.sendEvent(event)
        }
    }

    /// A real `MetalViewportView` in a `HiddenWindow`, off every screen.
    ///
    /// Mouse events are constructed here and handed to `NSApplication.sendEvent`, which runs local
    /// event monitors and then the window, as for real ones. Nothing is posted to the system.
    /// Points are the view's: top-left origin, Y down.
    @MainActor
    private final class Stage {
        static let size = CGSize(width: 400, height: 300)

        let context: InteractiveContext
        let object: OCCTSwiftTools.InteractiveObject
        let window: HiddenWindow
        private var time: TimeInterval = 1
        /// The modifier keys held during the events sent from here on.
        var modifiers: NSEvent.ModifierFlags = []

        var viewport: ViewportController { context.viewport }

        init(
            inertia: Bool = false,
            takesPresses: Bool = true,
            _ modified: (AnyView, InteractiveContext, OCCTSwiftTools.InteractiveObject) -> AnyView
        ) async throws {
            var configuration = ViewportConfiguration.cad
            configuration.gestureConfiguration.enableInertia = inertia
            let context = InteractiveContext(
                viewport: ViewportController(configuration: configuration))
            let object = context.display(try #require(Shape.box(width: 2, height: 2, depth: 2)))
            self.context = context
            self.object = object

            _ = NSApplication.shared
            window = HiddenWindow(
                contentRect: CGRect(origin: CGPoint(x: -30000, y: -30000), size: Self.size),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.ignoresMouseEvents = true

            let bodies = Binding(get: { context.bodies }, set: { context.bodies = $0 })
            let viewport = AnyView(
                MetalViewportView(controller: context.viewport, bodies: bodies))
            window.contentView = NSHostingView(
                rootView: modified(viewport, context, object)
                    .frame(width: Self.size.width, height: Self.size.height))
            // Ordered in so that the window delivers events, behind everything and off screen.
            window.orderBack(nil)

            // The renderer, and with it the Metal view, arrive once SwiftUI has laid out.
            let centre = CGPoint(x: Self.size.width / 2, y: Self.size.height / 2)
            for _ in 0..<200 where !hasMetalView(window.contentView) {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(hasMetalView(window.contentView))
            try #require((hitView(at: centre) is MTKView) == takesPresses)
            try #require(abs(context.viewport.lastAspectRatio - 4.0 / 3.0) < 0.001)
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
        }

        private func hasMetalView(_ view: NSView?) -> Bool {
            guard let view else { return false }
            return view is MTKView || view.subviews.contains(where: hasMetalView)
        }

        private func hitView(at point: CGPoint) -> NSView? {
            window.contentView?.superview?.hitTest(windowPoint(point))
        }

        private func windowPoint(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x, y: Self.size.height - point.y)
        }

        private func send(_ type: NSEvent.EventType, _ point: CGPoint) throws {
            time += 0.02
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: windowPoint(point), modifierFlags: modifiers,
                    timestamp: time,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: type == .leftMouseUp ? 0 : 1))
            NSApplication.shared.sendEvent(event)
        }

        func press(_ point: CGPoint) throws { try send(.leftMouseDown, point) }

        func release(_ point: CGPoint) throws { try send(.leftMouseUp, point) }

        /// Drags through `points` in four steps a leg, from a press already made at `start`.
        func move(from start: CGPoint, through points: [CGPoint]) throws {
            var last = start
            for point in points {
                for step in 1...4 {
                    let t = CGFloat(step) / 4
                    try send(
                        .leftMouseDragged,
                        CGPoint(
                            x: last.x + (point.x - last.x) * t, y: last.y + (point.y - last.y) * t))
                }
                last = point
            }
        }

        func drag(from start: CGPoint, to end: CGPoint) throws {
            try press(start)
            try move(from: start, through: [end])
            try release(end)
        }

        func screen(_ world: SIMD3<Float>) throws -> CGPoint {
            let camera = viewport.cameraState
            let matrix =
                camera.projectionMatrix(aspectRatio: viewport.lastAspectRatio) * camera.viewMatrix
            return try #require(
                ProjectionUtility.worldToScreen(
                    point: world, vpMatrix: matrix, viewportSize: Self.size))
        }

        /// Where the box's corners are drawn.
        func corners() throws -> [CGPoint] {
            var corners: [CGPoint] = []
            for x in [-1, 1] as [Float] {
                for y in [-1, 1] as [Float] {
                    for z in [-1, 1] as [Float] {
                        corners.append(try screen(SIMD3(x, y, z)))
                    }
                }
            }
            return corners
        }

        /// The box corner drawn highest, so that a flipped Y misses it.
        func topCorner() throws -> CGPoint {
            try #require(try corners().min { $0.y < $1.y })
        }
    }

    /// An AppKit control that counts the drags it is given.
    private final class DragCounter: NSView {
        var drags = 0

        override func mouseDown(with event: NSEvent) {}
        override func mouseDragged(with event: NSEvent) { drags += 1 }
    }

    private struct OverlaidControl: NSViewRepresentable {
        let view: DragCounter

        func makeNSView(context: Context) -> DragCounter { view }
        func updateNSView(_ view: DragCounter, context: Context) {}
    }

    /// Whether constructed events drive SwiftUI gestures: they do on macOS 27.
    ///
    /// On the CI runner's macOS 26.7 they drive none, with these modifiers or without.
    private let swiftUIGesturesRespond = ProcessInfo.processInfo.isOperatingSystemAtLeast(
        OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0))

    /// A Metal view that is nobody's viewport.
    private struct BareMetalView: NSViewRepresentable {
        func makeNSView(context: Context) -> MTKView { MTKView() }
        func updateNSView(_ view: MTKView, context: Context) {}
    }

    @Suite("Viewport drags on macOS", .serialized)
    @MainActor
    struct ViewportDragTests {

        private func areaStage(
            tool: AreaSelectionTool
        ) async throws -> (Stage, AreaSelectionController) {
            var controller: AreaSelectionController?
            let stage = try await Stage { viewport, context, _ in
                context.selectionMode = [.vertex]
                let area = AreaSelectionController(context: context)
                area.tool = tool
                controller = area
                return AnyView(viewport.attachAreaSelection(area))
            }
            return (stage, try #require(controller))
        }

        @Test("A rectangle drag selects what selectRectangle does, and the camera stays")
        func rectangleDrag() async throws {
            let (stage, area) = try await areaStage(tool: .rectangle)
            defer { stage.close() }
            let corner = try stage.topCorner()
            let projected = try stage.corners()
            let whole = projected.dropFirst().reduce(CGRect(origin: projected[0], size: .zero)) {
                $0.union(CGRect(origin: $1, size: .zero))
            }.insetBy(dx: -4, dy: -4)
            let camera = stage.viewport.cameraState

            // Round one corner, which a flipped Y would miss, and round the whole box, which a
            // camera turned by the same drag would move out of the rectangle.
            for rect in [CGRect(x: corner.x - 8, y: corner.y - 8, width: 16, height: 16), whole] {
                let start = rect.origin
                let end = CGPoint(x: rect.maxX, y: rect.maxY)
                stage.context.selectRectangle(from: start, to: end, viewportSize: Stage.size)
                let expected = stage.context.selection.subshapes
                try #require(!expected.isEmpty)
                stage.context.clearSelection()

                try stage.press(start)
                try stage.move(from: start, through: [end])
                #expect(area.dragPoints == [start, end])
                try stage.release(end)

                #expect(stage.context.selection.subshapes == expected)
                #expect(stage.viewport.cameraState.rotation == camera.rotation)
                #expect(stage.viewport.cameraState.pivot == camera.pivot)
                #expect(area.dragPoints.isEmpty)
                stage.context.clearSelection()
            }
        }

        @Test("A lasso drag selects what it goes round, and the camera stays")
        func lassoDrag() async throws {
            let (stage, area) = try await areaStage(tool: .lasso)
            defer { stage.close() }
            let corner = try stage.topCorner()
            let loop = [(-10, -10), (10, -10), (10, 10), (-10, 10), (-10, -10)].map {
                CGPoint(x: corner.x + CGFloat($0.0), y: corner.y + CGFloat($0.1))
            }
            stage.context.selectPolygon(loop, viewportSize: Stage.size)
            let expected = stage.context.selection.subshapes
            try #require(!expected.isEmpty)
            stage.context.clearSelection()
            let camera = stage.viewport.cameraState

            try stage.press(loop[0])
            try stage.move(from: loop[0], through: Array(loop.dropFirst()))
            try stage.release(loop[0])

            #expect(stage.context.selection.subshapes == expected)
            #expect(stage.viewport.cameraState.rotation == camera.rotation)
            #expect(area.dragPoints.isEmpty)
        }

        @Test("The viewport gets a click's release with a select tool, and nothing of a drag")
        func whatReachesTheWindow() async throws {
            let (stage, area) = try await areaStage(tool: .rectangle)
            defer { stage.close() }
            let point = CGPoint(x: 100, y: 100)

            try stage.press(point)
            // Short of the viewport's own click threshold.
            try stage.move(from: point, through: [CGPoint(x: 102, y: 100)])
            try stage.release(CGPoint(x: 102, y: 100))
            #expect(stage.window.received == [.leftMouseDown, .leftMouseUp])
            #expect(area.dragPoints.isEmpty)

            stage.window.received = []
            try stage.drag(from: point, to: CGPoint(x: 200, y: 160))
            #expect(stage.window.received == [.leftMouseDown])
        }

        @Test("With .navigate, a drag turns the camera as it does with no modifier")
        func navigateDrag() async throws {
            var rotations: [simd_quatf] = []
            var still = simd_quatf()
            for attached in [false, true] {
                let stage = try await Stage { viewport, context, _ in
                    let area = AreaSelectionController(context: context)
                    return attached ? AnyView(viewport.attachAreaSelection(area)) : viewport
                }
                defer { stage.close() }
                still = stage.viewport.cameraState.rotation
                let start = CGPoint(x: 100, y: 100)
                try stage.press(start)
                try stage.move(from: start, through: [CGPoint(x: 160, y: 140)])
                // Read before the release, so that no momentum or snap is in it.
                rotations.append(stage.viewport.cameraState.rotation)
                try stage.release(CGPoint(x: 160, y: 140))
                #expect(stage.window.received.filter { $0 == .leftMouseDragged }.count == 4)
                #expect(stage.context.selection.subshapes.isEmpty)
            }
            #expect(simd_length(rotations[0].vector - still.vector) > 0.01, "it turned")
            #expect(simd_length(rotations[0].vector - rotations[1].vector) < 1e-5)
        }

        @Test("A drag from the navigation cube, or a control laid over the viewport, is left to it")
        func overlaidControl() async throws {
            let control = DragCounter()
            let stage = try await Stage { viewport, context, _ in
                context.selectionMode = [.vertex]
                let area = AreaSelectionController(context: context)
                area.tool = .rectangle
                return AnyView(
                    viewport
                        .overlay(alignment: .topLeading) {
                            OverlaidControl(view: control).frame(width: 60, height: 60)
                        }
                        .attachAreaSelection(area))
            }
            defer { stage.close() }

            try stage.drag(from: CGPoint(x: 30, y: 30), to: CGPoint(x: 390, y: 290))

            #expect(control.drags == 4)
            #expect(stage.context.selection.subshapes.isEmpty)

            // The navigation cube, bottom trailing.
            stage.window.received = []
            try stage.drag(from: CGPoint(x: 340, y: 240), to: CGPoint(x: 20, y: 20))
            #expect(stage.window.received.filter { $0 == .leftMouseDragged }.count == 4)
            #expect(stage.window.received.last == .leftMouseUp)
            #expect(stage.context.selection.subshapes.isEmpty)
        }

        @Test(
            "SwiftUI gestures over the viewport still work after a claimed drag",
            .enabled(if: swiftUIGesturesRespond, "constructed events drive no SwiftUI gesture here")
        )
        func gesturesAfterAClaimedDrag() async throws {
            var changes = 0
            let stage = try await Stage { viewport, context, _ in
                context.selectionMode = [.vertex]
                let area = AreaSelectionController(context: context)
                area.tool = .rectangle
                return AnyView(
                    viewport
                        .overlay(alignment: .topLeading) {
                            Color.blue.frame(width: 60, height: 60)
                                .gesture(DragGesture().onChanged { _ in changes += 1 })
                        }
                        .attachAreaSelection(area))
            }
            defer { stage.close() }
            // Its release is kept from the window, and must leave no gesture stuck.
            try stage.drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 200))
            try #require(!stage.context.selection.subshapes.isEmpty)
            #expect(changes == 0)
            stage.context.clearSelection()

            try stage.drag(from: CGPoint(x: 30, y: 30), to: CGPoint(x: 390, y: 290))
            #expect(changes > 0)
            #expect(stage.context.selection.subshapes.isEmpty)

            let camera = stage.viewport.cameraState
            try stage.drag(from: CGPoint(x: 340, y: 240), to: CGPoint(x: 20, y: 20))
            #expect(stage.viewport.cameraState.rotation != camera.rotation)
            #expect(stage.context.selection.subshapes.isEmpty)
        }

        /// A second context showing the same box from the same camera.
        private func secondContext() throws -> InteractiveContext {
            let context = InteractiveContext(viewport: ViewportController(configuration: .cad))
            context.display(try #require(Shape.box(width: 2, height: 2, depth: 2)))
            context.selectionMode = [.vertex]
            return context
        }

        private func viewport(of context: InteractiveContext) -> MetalViewportView {
            MetalViewportView(
                controller: context.viewport,
                bodies: Binding(get: { context.bodies }, set: { context.bodies = $0 }))
        }

        @Test("A second viewport inset over the modified one keeps its own drags")
        func insetViewport() async throws {
            let other = try secondContext()
            let inset = viewport(of: other).frame(width: 120, height: 90)
            let stage = try await Stage { viewport, context, _ in
                context.selectionMode = [.vertex]
                let area = AreaSelectionController(context: context)
                area.tool = .rectangle
                // The inset is part of the modified view, so only the router can tell them apart.
                return AnyView(
                    viewport
                        .overlay(alignment: .topLeading) { inset }
                        .attachAreaSelection(area))
            }
            defer { stage.close() }
            let camera = stage.viewport.cameraState
            let insetCamera = other.viewport.cameraState

            try stage.drag(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 110, y: 80))

            #expect(other.viewport.cameraState.rotation != insetCamera.rotation)
            #expect(stage.viewport.cameraState.rotation == camera.rotation)
            #expect(stage.context.selection.subshapes.isEmpty)
            #expect(other.selection.subshapes.isEmpty)

            // Off the inset the rectangle has the drag.
            try stage.drag(from: CGPoint(x: 130, y: 2), to: CGPoint(x: 398, y: 298))
            #expect(!stage.context.selection.subshapes.isEmpty)
        }

        @Test("Of two modified viewports, one on the other, the upper one selects")
        func stackedViewports() async throws {
            for stageOnTop in [true, false] {
                let other = try secondContext()
                let otherView = viewport(of: other)
                let stage = try await Stage { viewport, context, _ in
                    context.selectionMode = [.vertex]
                    let area = AreaSelectionController(context: context)
                    area.tool = .rectangle
                    let otherArea = AreaSelectionController(context: other)
                    otherArea.tool = .rectangle
                    let mine = viewport.attachAreaSelection(area)
                    let theirs = otherView.attachAreaSelection(otherArea)
                    return stageOnTop
                        ? AnyView(
                            ZStack {
                                theirs
                                mine
                            })
                        : AnyView(
                            ZStack {
                                mine
                                theirs
                            })
                }
                defer { stage.close() }

                try stage.drag(from: CGPoint(x: 2, y: 2), to: CGPoint(x: 398, y: 298))

                let (upper, lower) =
                    stageOnTop ? (stage.context, other) : (other, stage.context)
                #expect(!upper.selection.subshapes.isEmpty)
                #expect(lower.selection.subshapes.isEmpty)
            }
        }

        @Test("Another window's modal session starts no drag; the window's own does")
        func modalSession() async throws {
            let router = ViewportDragRouter.shared
            let real = router.modalWindow
            defer { router.modalWindow = real }
            for ownSession in [false, true] {
                let (stage, _) = try await areaStage(tool: .rectangle)
                defer { stage.close() }
                let other = NSWindow()
                other.isReleasedWhenClosed = false
                let modal = ownSession ? stage.window : other
                router.modalWindow = { modal }

                try stage.drag(from: CGPoint(x: 2, y: 2), to: CGPoint(x: 398, y: 298))

                #expect(stage.context.selection.subshapes.isEmpty != ownSession)
            }
        }

        @Test("A Metal view that is not a viewport neither takes a drag nor hides the viewport")
        func otherMetalViews() async throws {
            let stage = try await Stage { viewport, context, _ in
                context.selectionMode = [.vertex]
                let area = AreaSelectionController(context: context)
                area.tool = .rectangle
                return AnyView(
                    viewport
                        // Between the capture view and the viewport in subview order.
                        .background(BareMetalView())
                        .overlay(alignment: .topLeading) {
                            BareMetalView().frame(width: 60, height: 60)
                        }
                        .attachAreaSelection(area))
            }
            defer { stage.close() }

            try stage.drag(from: CGPoint(x: 30, y: 30), to: CGPoint(x: 390, y: 290))
            #expect(stage.context.selection.subshapes.isEmpty)

            try stage.drag(from: CGPoint(x: 2, y: 70), to: CGPoint(x: 398, y: 298))
            #expect(!stage.context.selection.subshapes.isEmpty)
        }

        @Test("With a select tool, a drag selects whatever modifier keys are held")
        func modifierKeys() async throws {
            let (stage, _) = try await areaStage(tool: .rectangle)
            defer { stage.close() }
            let camera = stage.viewport.cameraState
            for modifiers: NSEvent.ModifierFlags in [.shift, .option, .command, .control] {
                stage.modifiers = modifiers

                try stage.drag(from: CGPoint(x: 2, y: 2), to: CGPoint(x: 398, y: 298))

                #expect(!stage.context.selection.subshapes.isEmpty)
                #expect(stage.viewport.cameraState.rotation == camera.rotation)
                stage.context.clearSelection()
            }
        }

        @Test("No drag starts under a sheet, or with the click that activates a window")
        func pressesAppKitHoldsBack() async throws {
            for underSheet in [true, false] {
                let (stage, area) = try await areaStage(tool: .rectangle)
                defer { stage.close() }
                if underSheet {
                    let sheet = NSWindow()
                    sheet.isReleasedWhenClosed = false
                    stage.window.attached = sheet
                } else {
                    stage.window.keyable = true
                    try #require(!stage.window.isKeyWindow)
                }

                try stage.press(CGPoint(x: 2, y: 2))
                try stage.move(from: CGPoint(x: 2, y: 2), through: [CGPoint(x: 398, y: 298)])
                #expect(area.dragPoints.isEmpty)
                try stage.release(CGPoint(x: 398, y: 298))

                #expect(stage.context.selection.subshapes.isEmpty)
            }
        }

        @Test("A disabled viewport starts no drag, however it is disabled")
        func disabledViewport() async throws {
            for disabledOutside in [true, false] {
                var controller: AreaSelectionController?
                let stage = try await Stage(takesPresses: false) { viewport, context, _ in
                    context.selectionMode = [.vertex]
                    let area = AreaSelectionController(context: context)
                    area.tool = .rectangle
                    controller = area
                    return disabledOutside
                        ? AnyView(viewport.attachAreaSelection(area).disabled(true))
                        : AnyView(viewport.disabled(true).attachAreaSelection(area))
                }
                defer { stage.close() }

                try stage.press(CGPoint(x: 2, y: 2))
                try stage.move(from: CGPoint(x: 2, y: 2), through: [CGPoint(x: 398, y: 298)])
                #expect(try #require(controller).dragPoints.isEmpty)
                try stage.release(CGPoint(x: 398, y: 298))

                #expect(stage.context.selection.subshapes.isEmpty)
            }
        }

        @Test("A handle drag moves the widget as far as the pointer, and the camera stays")
        func handleDrag() async throws {
            var installed: ManipulatorWidget?
            let stage = try await Stage { viewport, context, object in
                let widget = ManipulatorWidget(target: object)
                widget.size = 3
                widget.install(in: context)
                installed = widget
                return AnyView(viewport.attachManipulator(widget))
            }
            defer { stage.close() }
            let widget = try #require(installed)
            var commits = 0
            widget.onCommit = { _ in commits += 1 }
            let camera = stage.viewport.cameraState
            let start = try stage.screen(SIMD3(2, 0, 0))
            let end = try stage.screen(SIMD3(3, 0, 0))

            try stage.press(start)
            #expect(widget.activeAxis == .x, "the handle is taken at the press")
            try stage.move(from: start, through: [end])
            try stage.release(end)

            #expect(abs(widget.transform.columns.3.x - 1) < 0.01)
            #expect(stage.viewport.cameraState.rotation == camera.rotation)
            #expect(commits == 1)
            #expect(!widget.isDragging)
            #expect(stage.window.received == [.leftMouseDown])
        }

        @Test("A drag off the handles orbits, and leaves the widget")
        func offHandleDrag() async throws {
            var installed: ManipulatorWidget?
            let stage = try await Stage { viewport, context, object in
                let widget = ManipulatorWidget(target: object)
                widget.size = 3
                widget.install(in: context)
                installed = widget
                return AnyView(viewport.attachManipulator(widget))
            }
            defer { stage.close() }
            let widget = try #require(installed)
            let camera = stage.viewport.cameraState

            try stage.drag(from: CGPoint(x: 20, y: 20), to: CGPoint(x: 80, y: 60))

            #expect(stage.viewport.cameraState.rotation != camera.rotation)
            #expect(widget.transform == matrix_identity_float4x4)
            #expect(stage.window.received.filter { $0 == .leftMouseDragged }.count == 4)
        }

        @Test("With both modifiers, a handle wins over the rectangle")
        func bothModifiers() async throws {
            for areaOutermost in [true, false] {
                var installed: ManipulatorWidget?
                let stage = try await Stage { viewport, context, object in
                    context.selectionMode = [.vertex]
                    let area = AreaSelectionController(context: context)
                    area.tool = .rectangle
                    let widget = ManipulatorWidget(target: object)
                    widget.size = 3
                    widget.install(in: context)
                    installed = widget
                    return areaOutermost
                        ? AnyView(viewport.attachManipulator(widget).attachAreaSelection(area))
                        : AnyView(viewport.attachAreaSelection(area).attachManipulator(widget))
                }
                defer { stage.close() }
                let widget = try #require(installed)

                try stage.drag(
                    from: try stage.screen(SIMD3(2, 0, 0)), to: try stage.screen(SIMD3(3, 0, 0)))
                #expect(abs(widget.transform.columns.3.x - 1) < 0.01)
                #expect(stage.context.selection.subshapes.isEmpty)

                // Off the handles the rectangle has the drag.
                let camera = stage.viewport.cameraState
                try stage.drag(from: CGPoint(x: 2, y: 2), to: CGPoint(x: 398, y: 298))
                #expect(!stage.context.selection.subshapes.isEmpty)
                #expect(stage.viewport.cameraState.rotation == camera.rotation)
            }
        }

        @Test("A claimed drag stops a coasting camera")
        func coastingCamera() async throws {
            let stage = try await Stage(inertia: true) { viewport, context, _ in
                let area = AreaSelectionController(context: context)
                area.tool = .rectangle
                return AnyView(viewport.attachAreaSelection(area))
            }
            defer { stage.close() }
            let still = stage.viewport.cameraState.rotation
            stage.viewport.cameraController.setAngularVelocity(SIMD2(20, 0))
            for _ in 0..<100 where stage.viewport.cameraState.rotation == still {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(stage.viewport.cameraState.rotation != still, "it is coasting")

            try stage.press(CGPoint(x: 100, y: 100))
            try stage.move(from: CGPoint(x: 100, y: 100), through: [CGPoint(x: 200, y: 160)])
            let atDrag = stage.viewport.cameraState.rotation
            try await Task.sleep(for: .milliseconds(100))
            try stage.release(CGPoint(x: 200, y: 160))

            #expect(stage.viewport.cameraState.rotation == atDrag)
        }

        @Test("A press whose release never arrives is ended by the next one")
        func lostRelease() async throws {
            var installed: ManipulatorWidget?
            let stage = try await Stage { viewport, context, object in
                let widget = ManipulatorWidget(target: object)
                widget.size = 3
                widget.install(in: context)
                installed = widget
                return AnyView(viewport.attachManipulator(widget))
            }
            defer { stage.close() }
            let widget = try #require(installed)
            var commits = 0
            widget.onCommit = { _ in commits += 1 }

            try stage.press(try stage.screen(SIMD3(2, 0, 0)))
            try #require(widget.isDragging)
            try stage.press(CGPoint(x: 20, y: 20))

            #expect(commits == 1)
            #expect(!widget.isDragging)
            try stage.release(CGPoint(x: 20, y: 20))
            #expect(commits == 1)
        }
    }
#endif
