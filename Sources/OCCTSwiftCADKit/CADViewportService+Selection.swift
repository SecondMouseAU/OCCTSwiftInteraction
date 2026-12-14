// CADViewportService+Selection.swift
// OCCTSwiftCADKit
//
// Split out of CADViewportService.swift for OCCTSwiftInteraction#13 (code-structure policy).
// The service's stored state stays in the core file; this is the selection surface of the same
// type. The split itself was a move, not a rewrite; what changed since is in the history.

import Combine
import Foundation
import OCCTSwift
import OCCTSwiftAIS
import OCCTSwiftTools
import OCCTSwiftViewport
import SwiftUI
import simd

@MainActor
extension CADViewportService {

    // MARK: - Selection

    /// Runs `body` with `source` declared as the cause of any selection change it makes.
    ///
    /// The change is published synchronously inside the call, so a plain save/restore is enough.
    func withSelectionSource<T>(_ source: SelectionChangeSource, _ body: () -> T) -> T {
        let outer = pendingSelectionSource
        pendingSelectionSource = source
        defer { pendingSelectionSource = outer }
        return body()
    }

    /// Runs `body`, then publishes the net selection change as one `SelectionChange`.
    ///
    /// For an operation that moves the selection in several steps but is one event to a consumer
    /// (removing a body with N selected sub-shapes). Emits nothing if the selection ended where it
    /// started.
    func batchingSelectionChange(source: SelectionChangeSource, _ body: () -> Void) {
        let previous = selection
        isBatchingSelectionChange = true
        withSelectionSource(source, body)
        isBatchingSelectionChange = false
        guard selection != previous else { return }
        selectionChangeSubject.send(
            SelectionChange(previous: previous, current: selection, source: source))
    }

    /// Clear the current selection (and any highlight bodies).
    ///
    /// Clears the interactive context's selection, which is the one selection there is, so
    /// this also drops any whole-body or AIS-side entries, not just this service's sub-shape
    /// projection.
    public func clearSelection() {
        interactiveContext.clearSelection()
        // Emptying `selection` itself is the `$selection` sink's job, and it has already run
        // (synchronously) if anything changed. What is left here is the part this method has
        // always done unconditionally, including when the selection was already empty: drop
        // the highlight bodies and rebuild the viewport.
        selectionBodies = []
        rebuildBodies()
    }

    /// Adds, removes, or replaces `entity` in the selection per `scheme`.
    ///
    /// Delegates to `interactiveContext.select(_:scheme:)`, which holds the selection.
    /// `SelectionScheme`'s semantics are the interactive context's own, the same ones
    /// `selectRectangle`/`selectPolygon` area selection uses: `.replace` assigns, `.add`
    /// inserts if absent, `.remove` drops it, `.xor` toggles it.
    ///
    /// Membership is `SubShapeRef`'s rule (the durable `uid` when both sides have one, else
    /// the render-path ordinal), which is what `PickedEntity`'s own `Equatable` has always
    /// mirrored, so the same durable face/edge/vertex is recognized as already-selected
    /// regardless of which ephemeral ordinal it was picked at.
    ///
    /// An entity naming a body this service has not loaded still selects: it gets its own
    /// `InteractiveObject` like any other body id, so a caller staging a pick by hand
    /// (an escalation request, a test) behaves the same as a real one.
    public func select(_ entity: PickedEntity, scheme: SelectionScheme = .replace) {
        let subShape = subShape(for: entity)
        // Before delegating, so the `$selection` sink finds the enrichment already cached and
        // does not have to rebuild it from the bare ref.
        selectionInfo[subShape] = entity
        interactiveContext.select(subShape, scheme: scheme)
    }

    /// The interactive context's name for `entity`: its `SubShapeRef` plus the
    /// `InteractiveObject` standing for the body it was picked on.
    ///
    /// Internal rather than private so `select(_:scheme:)`'s list overloads
    /// (`CADViewportService+SubShapeAddress.swift`) name an entity the same way.
    func subShape(for entity: PickedEntity) -> OCCTSwiftTools.SubShape {
        let object = object(forBody: entity.bodyID, fallbackShape: entity.ref.shape)
        switch entity {
        case .face(let info): return .face(object, ref: info.ref)
        case .edge(let info): return .edge(object, ref: info.ref)
        case .vertex(let info): return .vertex(object, ref: info.ref)
        }
    }

    /// The `InteractiveObject` standing for `bodyID`, minted on first use and stable
    /// thereafter.
    ///
    /// `fallbackShape` is only used for a body id this service has never loaded, where there
    /// is no body shape to point at. It never affects identity: `InteractiveObject` compares
    /// and hashes by `id` alone.
    ///
    /// Internal rather than private so `CADViewportService+AgentBridge.swift` can resolve a
    /// whole-body highlight request (`kind == "body"`) the same way this file names any other
    /// body id, rather than a second copy of this mapping.
    func object(forBody bodyID: String, fallbackShape: OCCTSwift.Shape)
        -> OCCTSwiftTools.InteractiveObject
    {
        let id: UUID
        if let existing = bodyObjectIDs[bodyID] {
            id = existing
        } else {
            id = UUID()
            bodyObjectIDs[bodyID] = id
            objectBodyIDs[id] = bodyID
        }
        return OCCTSwiftTools.InteractiveObject(id: id, shape: bodyShapes[bodyID] ?? fallbackShape)
    }

    /// Re-projects the interactive context's selection into `selection` and rebuilds the
    /// highlight bodies.
    ///
    /// Takes the new selection as an argument rather than reading `interactiveContext`,
    /// because the `$selection` sink that drives it fires during `willSet`, when the context
    /// still reports the previous value.
    func syncSelection(with newSelection: Selection) {
        #if os(macOS)
            // Before anything below can notify a subscriber: a host that reacts to the change by
            // publishing a drawing pick must find the new model selection already recorded.
            if sidecarDirectory != nil { sidecarModelSelection = newSelection }
        #endif
        let subShapes = newSelection.subshapes
        let projected =
            subShapes
            .compactMap { pickedEntity(for: $0) }
            .sorted(by: Self.selectionOrder)
        selectionInfo = selectionInfo.filter { subShapes.contains($0.key) }
        // Pruned the same way selectionInfo is, and for the same reason: an entity that has
        // left the selection (deselected, replaced, removed) should stop being tagged
        // agent-highlighted rather than linger as a stale tag on whatever unrelated entity a
        // future selection happens to reuse the same slot for.
        agentHighlightedEntities = agentHighlightedEntities.filter { projected.contains($0) }
        // A cap recut re-enriches every entity on the body from its new tables, and one can
        // compare equal to the entity it replaces while naming another shape with another area:
        // on a body without a graph, refs compare by ordinal (OCCTSwiftInteraction#85). So a
        // recut always takes the new entities, and publishes, even when they compare unchanged.
        let isRecut = if case .bodyRecut = pendingSelectionSource { true } else { false }
        guard projected != selection || isRecut else { return }
        let previous = selection
        selection = projected
        if !isBatchingSelectionChange {
            selectionChangeSubject.send(
                SelectionChange(
                    previous: previous, current: projected,
                    source: pendingSelectionSource ?? .programmatic))
        }
        rebuildSelectionHighlights()  // also calls rebuildBodies()
    }

    /// Deterministic ordering for `selection`: body id, then kind, then render-path ordinal.
    ///
    /// The underlying state is a `Set<SubShape>`, so there is no insertion order left to
    /// preserve; an unordered projection would make `selection` differ run to run.
    private static func selectionOrder(_ lhs: PickedEntity, _ rhs: PickedEntity) -> Bool {
        func rank(_ entity: PickedEntity) -> Int {
            switch entity {
            case .face: return 0
            case .edge: return 1
            case .vertex: return 2
            }
        }
        return (lhs.bodyID, rank(lhs), lhs.ref.ordinal)
            < (rhs.bodyID, rank(rhs), rhs.ref.ordinal)
    }

    /// The enrichment for one selected sub-shape: the value cached when this service resolved
    /// or was handed the pick, else built on demand.
    ///
    /// `nil` for a `.body` sub-shape (no whole-body `PickedEntity` case), for a body this
    /// service does not have geometry for, and for anything whose enrichment fails.
    ///
    /// Internal rather than private so the cap recut remap (`CADViewportService+CapRemap.swift`)
    /// can enrich the sub-shapes it remaps through the same path a selection change takes.
    func pickedEntity(for subShape: OCCTSwiftTools.SubShape) -> PickedEntity? {
        if let cached = selectionInfo[subShape] { return cached }
        guard let bodyID = objectBodyIDs[subShape.object.id] else { return nil }
        switch subShape {
        case .body:
            return nil
        case .face(_, let ref):
            return enrichFace(ref: ref, bodyID: bodyID, triangleIndex: nil).map(PickedEntity.face)
        case .edge(_, let ref):
            return enrichEdge(ref: ref, bodyID: bodyID).map(PickedEntity.edge)
        case .vertex(_, let ref):
            return enrichVertex(ref: ref, bodyID: bodyID, renderPosition: nil).map(
                PickedEntity.vertex)
        }
    }

    /// Aggregate measures over `selection`: count by kind, total face area, total edge
    /// length, and combined bounds.
    ///
    /// `nil` when nothing is selected. Whole-body selections do not contribute, for the same
    /// reason they do not appear in `selection`.
    public var selectionMeasurements: SelectionMeasurements? {
        guard !selection.isEmpty else { return nil }

        var faceCount = 0
        var edgeCount = 0
        var vertexCount = 0
        var totalArea = 0.0
        var totalLength = 0.0
        var minPt = SIMD3<Double>(repeating: .infinity)
        var maxPt = SIMD3<Double>(repeating: -.infinity)

        func absorb(_ bounds: (min: SIMD3<Double>, max: SIMD3<Double>)) {
            minPt = SIMD3(
                min(minPt.x, bounds.min.x), min(minPt.y, bounds.min.y), min(minPt.z, bounds.min.z))
            maxPt = SIMD3(
                max(maxPt.x, bounds.max.x), max(maxPt.y, bounds.max.y), max(maxPt.z, bounds.max.z))
        }

        for entity in selection {
            switch entity {
            case .face(let info):
                faceCount += 1
                totalArea += info.area
                // Re-derives the face's own 3D bounding box rather than reading `info.bounds`,
                // which is deliberate and not a missed reuse: `FaceBounds` is XY only and
                // `Float`, while this aggregate is 3D and `Double`. The edge and vertex
                // branches below read their cached values because those already are 3D.
                if let face = Face(info.shape), let faceBounds = face.bounds {
                    absorb(faceBounds)
                }
            case .edge(let info):
                edgeCount += 1
                totalLength += info.length
                // Uses the endpoints already captured on PickedEdgeInfo at pick time,
                // rather than re-deriving via Edge(info.shape): cheaper, and immune to
                // that conversion failing for a straight line (bounds is exact either way;
                // a curved edge's true bounds can bow slightly outside its endpoints, but
                // this is a selection-level aggregate, not a precision measurement).
                absorb(
                    (
                        min: SIMD3(
                            min(info.startPoint.x, info.endPoint.x),
                            min(info.startPoint.y, info.endPoint.y),
                            min(info.startPoint.z, info.endPoint.z)),
                        max: SIMD3(
                            max(info.startPoint.x, info.endPoint.x),
                            max(info.startPoint.y, info.endPoint.y),
                            max(info.startPoint.z, info.endPoint.z))
                    ))
            case .vertex(let info):
                vertexCount += 1
                absorb((min: info.position, max: info.position))
            }
        }

        let bounds: ShapeBounds? =
            minPt.x.isFinite
            ? ShapeBounds(
                minX: minPt.x, minY: minPt.y, minZ: minPt.z,
                maxX: maxPt.x, maxY: maxPt.y, maxZ: maxPt.z
            ) : nil

        return SelectionMeasurements(
            faceCount: faceCount,
            edgeCount: edgeCount,
            vertexCount: vertexCount,
            totalArea: totalArea,
            totalLength: totalLength,
            bounds: bounds
        )
    }

    /// Reports a primary mouse-down on the viewport, and whether its window was key when it
    /// landed. `CADViewportView` calls this; a host embedding the Metal view by hand should too.
    ///
    /// A click on a window that was not key is the click that activates it, and the viewport
    /// delivers it as an ordinary pick. When it hits nothing, `handlePick` would read that as
    /// "empty space deselects". Recording the inactive window here lets that one empty pick be
    /// ignored, however long the button is held. A click on an already-active window changes
    /// nothing. On macOS the service watches for the release itself, so there is nothing to
    /// report at mouse-up.
    public func noteMouseDown(windowWasActive: Bool) {
        #if canImport(AppKit)
            // No time limit while the button is held: the pick may not come until the release.
            activatingClickDeadline = windowWasActive ? nil : .distantFuture
            activatingClickRelease =
                windowWasActive ? nil : ReleaseWatch { [weak self] in self?.noteMouseUp() }
        #else
            // Nothing here can watch for the release, so the clock starts at the press.
            activatingClickDeadline =
                windowWasActive ? nil : Date().addingTimeInterval(Self.activatingClickWindow)
        #endif
    }

    /// Starts the clock on a held activating press.
    ///
    /// It must not clear the flag: the view's own `mouseUp`, which may be what delivers the
    /// pick, has not run yet.
    func noteMouseUp() {
        #if canImport(AppKit)
            activatingClickRelease = nil
        #endif
        guard activatingClickDeadline == .distantFuture else { return }
        activatingClickDeadline = Date().addingTimeInterval(Self.activatingClickWindow)
    }

    /// A plain click: `handlePick(_:scheme:)` with `.replace`.
    ///
    /// `controller.onPick` is the only production caller.
    func handlePick(_ result: _PickResult?) {
        handlePick(result, scheme: .replace)
    }

    /// The entity a viewport pick names, with nothing selected.
    ///
    /// - Returns: `nil` when the pick names none: a widget, a body the interactive context
    ///   displays itself, a kind `selectionModes` leaves out, or geometry a clip plane has cut.
    public func pickedEntity(for result: _PickResult) -> PickedEntity? {
        // The same test `handlePick` makes: the context resolves a pick on its own bodies.
        guard !interactiveContext.displaysBody(withID: result.bodyID) else { return nil }
        return resolveEntityPick(result)
    }

    /// Applies a viewport pick with `scheme`, as a click does with `.replace`.
    ///
    /// Only `.replace` clears the selection on a pick that names nothing. A body the interactive
    /// context displays picks through that context, which always replaces. A host that wants a
    /// modifier click to add or toggle takes over `controller.onPick` and calls this.
    public func handlePick(_ result: _PickResult?, scheme: SelectionScheme) {
        // Whatever this pick is, it answers the pending mouse-down, so the flag is spent.
        let activating = activatingClickDeadline.map { Date() < $0 } ?? false
        activatingClickDeadline = nil

        guard let result else {
            // The click that merely re-activated an unfocused window is delivered as an empty
            // pick; losing the selection to it is not what the user asked for.
            // OCCTSwiftInteraction#28.
            if activating { return }
            // Empty space deselects, which is this service's contract and now applies to the
            // whole shared selection, including anything held for an object displayed
            // directly into the interactive context. A click that was to add or toggle
            // something and hit nothing leaves it: one miss would otherwise undo the set the
            // person was building.
            guard scheme == .replace else { return }
            withSelectionSource(.emptySpaceClick) { clearSelection() }
            return
        }

        // A pick on a body the interactive context displays itself belongs to that context,
        // which resolves it through its own `handlePick` into the same selection this service
        // now reads. Returning here rather than falling through to `clearSelection()` is what
        // stops this service from wiping a selection it never owned; before
        // OCCTSwiftInteraction#3 the two selections were independent and the question could
        // not arise.
        guard !interactiveContext.displaysBody(withID: result.bodyID) else { return }

        guard let entity = resolveEntityPick(result) else {
            guard scheme == .replace else { return }
            withSelectionSource(.emptySpaceClick) { clearSelection() }
            return
        }

        // The scheme is the caller's: a GPU pick result carries no modifier-key state to
        // infer one from, and the keys may be up by the time it arrives.
        withSelectionSource(.viewportPick) { select(entity, scheme: scheme) }
    }

    /// Dispatches a GPU pick to the resolver for its kind, gated by `selectionModes`.
    private func resolveEntityPick(_ result: _PickResult) -> PickedEntity? {
        switch result.kind {
        case .face:
            return resolveFacePick(bodyID: result.bodyID, triangleIndex: result.triangleIndex).map(
                PickedEntity.face)
        case .edge:
            return resolveEdgePick(bodyID: result.bodyID, segmentIndex: result.triangleIndex).map(
                PickedEntity.edge)
        case .vertex:
            return resolveVertexPick(bodyID: result.bodyID, pointIndex: result.triangleIndex).map(
                PickedEntity.vertex)
        }
    }

    /// Resolves a triangle-level GPU pick to durable face identity via the picked body's
    /// `FaceIdentityTable`. `internal` rather than `private` so it can be exercised
    /// directly in tests without round-tripping through the viewport's async pick
    /// callback; `handlePick` is the only production caller.
    ///
    /// Identity resolution itself is `OCCTSwiftTools.SubShapePickResolver`'s, shared with
    /// `OCCTSwiftAIS` since OCCTSwiftInteraction#2. What stays here is what the resolver
    /// deliberately does not own: the mode gate, the clip-plane pre-filter (clip planes are this
    /// service's state, not the bridge layer's), and the geometry enrichment below, which is
    /// presentation.
    ///
    /// `triangleIndex` is the triangle as drawn. The clip test reads it off the live body, which
    /// is what is drawn; the face table and a scalar field are indexed by the unwiped body, so
    /// those reads go through `unwipedTriangle(ofBody:)`.
    func resolveFacePick(bodyID: String, triangleIndex: Int) -> PickedFaceInfo? {
        guard selectionModes.contains(.face) else { return nil }
        if let centroid = triangleWorldCentroid(bodyID: bodyID, triangleIndex: triangleIndex),
            isPointClipped(centroid)
        {
            return nil
        }
        guard let triangle = unwipedTriangle(ofBody: bodyID)(triangleIndex),
            let meta = metadata[bodyID],
            let ref = SubShapePickResolver.resolveFace(
                triangleIndex: triangle,
                faceIndices: meta.faceIndices,
                identity: faceIdentity[bodyID],
                shape: bodyShapes[bodyID])
        else {
            return nil
        }
        return enrichFace(ref: ref, bodyID: bodyID, triangleIndex: triangle)
    }

    /// The presentation half of a face pick: everything `PickedFaceInfo` carries beyond the
    /// identity in `ref`.
    ///
    /// Split out of `resolveFacePick` so a sub-shape that reached the selection some other way
    /// (through `interactiveContext` directly, or by area selection) is enriched by the same
    /// code rather than a second copy of it. `triangleIndex` is `nil` for those, which only
    /// affects a `.perTriangle` scalar field: there is no triangle to sample. Otherwise it is the
    /// picked triangle's index in the unwiped body, the order the field is indexed by.
    ///
    /// Internal rather than private so `CADViewportService+AgentBridge.swift` can build a
    /// `PickedEntity` from a highlight request's already-resolved `SubShapeRef` (an ordinal
    /// looked up directly against the identity table, not a render-path pick), through the
    /// same enrichment a real pick gets, rather than a second copy of it. The cap recut remap
    /// (`CADViewportService+CapRemap.swift`) enriches the attention marker's and an escalation's
    /// images through it for the same reason.
    func enrichFace(ref: OCCTSwiftTools.SubShapeRef, bodyID: String, triangleIndex: Int?)
        -> PickedFaceInfo?
    {
        guard let face = Face(ref.shape) else { return nil }

        let isHoriz = face.isHorizontal()
        let isVert = face.isVertical()
        // A face with no bounding box cannot have produced the rendered triangle this pick
        // came from, so the resolution went wrong somewhere: report no pick rather than
        // mint a `PickedFaceInfo` whose `bounds` and `description` are invented.
        guard let faceBounds = face.bounds else { return nil }
        let faceArea = face.area()
        let zLevel = face.zLevel.map { Float($0) }

        let bounds = FaceBounds(
            minX: Float(faceBounds.min.x),
            maxX: Float(faceBounds.max.x),
            minY: Float(faceBounds.min.y),
            maxY: Float(faceBounds.max.y)
        )

        let typeStr = isHoriz ? "Horizontal" : (isVert ? "Vertical" : "Angled")
        let sizeStr = String(format: "%.1fx%.1f", bounds.width, bounds.height)
        let zStr = zLevel.map { String(format: " at Z=%.1f", $0) } ?? ""
        let desc = "\(typeStr) face\(zStr), \(sizeStr)mm"

        return PickedFaceInfo(
            ref: ref,
            bodyID: bodyID,
            isHorizontal: isHoriz,
            isVertical: isVert,
            bounds: bounds,
            zLevel: zLevel,
            area: faceArea,
            description: desc,
            scalarValue: scalarValue(
                forBody: bodyID, faceIndex: ref.ordinal, triangleIndex: triangleIndex)
        )
    }

    /// Resolves a line-segment-level GPU pick to durable edge identity via the picked
    /// body's `EdgeIdentityTable`.
    ///
    /// Reads `edgeIndices` off the `_ViewportBody` itself (unlike faces, `CADBodyMetadata`
    /// carries edge data as per-polyline groups, not a flat per-segment array); a body with
    /// no `edgeIndices` populated (not edge-pickable, per the documentation on
    /// `ViewportBody` itself) degrades to `nil` here rather than mis-picking. `internal` for
    /// the same testability reason as `resolveFacePick`, and split the same way against
    /// `SubShapePickResolver`.
    func resolveEdgePick(bodyID: String, segmentIndex: Int) -> PickedEdgeInfo? {
        guard selectionModes.contains(.edge) else { return nil }
        if let midpoint = edgeSegmentWorldMidpoint(bodyID: bodyID, segmentIndex: segmentIndex),
            isPointClipped(midpoint)
        {
            return nil
        }
        guard let body = modelBodies.first(where: { $0.id == bodyID }),
            let ref = SubShapePickResolver.resolveEdge(
                segmentIndex: segmentIndex,
                edgeIndices: body.edgeIndices,
                identity: edgeIdentity[bodyID],
                shape: bodyShapes[bodyID])
        else {
            return nil
        }
        return enrichEdge(ref: ref, bodyID: bodyID)
    }

    /// The presentation half of an edge pick.
    ///
    /// See `enrichFace(ref:bodyID:triangleIndex:)`, including why this is internal rather than
    /// private.
    func enrichEdge(ref: OCCTSwiftTools.SubShapeRef, bodyID: String) -> PickedEdgeInfo? {
        guard let edge = Edge(ref.shape) else { return nil }

        let endpoints = edge.endpoints
        let typeStr: String
        switch edge.curveType {
        case .line: typeStr = "Line"
        case .circle: typeStr = "Circle"
        case .ellipse: typeStr = "Ellipse"
        case .hyperbola: typeStr = "Hyperbola"
        case .parabola: typeStr = "Parabola"
        case .bezierCurve: typeStr = "Bezier"
        case .bsplineCurve: typeStr = "B-spline"
        case .offsetCurve: typeStr = "Offset curve"
        case .other: typeStr = "Curve"
        }
        let desc = "\(typeStr) edge, \(String(format: "%.1f", edge.length))mm"

        return PickedEdgeInfo(
            ref: ref,
            bodyID: bodyID,
            curveType: edge.curveType,
            length: edge.length,
            startPoint: endpoints.start,
            endPoint: endpoints.end,
            description: desc
        )
    }

    /// Resolves a point-sprite-level GPU pick to durable vertex identity via the picked
    /// body's `VertexIdentityTable`.
    ///
    /// A body with no `vertices` populated (not vertex-pickable) degrades to `nil` here
    /// rather than mis-picking. `internal` for the same testability reason as
    /// `resolveFacePick`.
    ///
    /// The empty-`vertexIndices` identity mapping this copy used to implement alone is now
    /// `SubShapePickResolver.resolveVertex`'s, so `OCCTSwiftAIS` gets it too: that divergence
    /// (documented here as "deliberately more complete than OCCTSwiftAIS's own") is what
    /// OCCTSwiftInteraction#2 consolidated.
    func resolveVertexPick(bodyID: String, pointIndex: Int) -> PickedVertexInfo? {
        guard selectionModes.contains(.vertex) else { return nil }
        if let position = vertexWorldPosition(bodyID: bodyID, pointIndex: pointIndex),
            isPointClipped(position)
        {
            return nil
        }
        guard let body = modelBodies.first(where: { $0.id == bodyID }),
            let ref = SubShapePickResolver.resolveVertex(
                pointIndex: pointIndex,
                pointCount: body.vertices.count,
                vertexIndices: body.vertexIndices,
                identity: vertexIdentity[bodyID],
                shape: bodyShapes[bodyID])
        else {
            return nil
        }
        // In range whenever the resolver returned a ref: it bounds `pointIndex` by the
        // `pointCount` passed above, which is this array's own count.
        return enrichVertex(ref: ref, bodyID: bodyID, renderPosition: body.vertices[pointIndex])
    }

    /// The presentation half of a vertex pick.
    ///
    /// See `enrichFace(ref:bodyID:triangleIndex:)`.
    ///
    /// `renderPosition` is the rendered point the pick landed on, used only when the resolved
    /// `Shape` yields no vertex of its own; `nil` for a vertex that did not come from a pick,
    /// which then simply has no fallback. Internal rather than private for the same reason as
    /// `enrichFace(ref:bodyID:triangleIndex:)`.
    func enrichVertex(
        ref: OCCTSwiftTools.SubShapeRef, bodyID: String, renderPosition: SIMD3<Float>?
    )
        -> PickedVertexInfo?
    {
        let fallback = renderPosition.map {
            SIMD3<Double>(Double($0.x), Double($0.y), Double($0.z))
        }
        guard let position = ref.shape.vertices().first ?? fallback else { return nil }
        let desc = String(
            format: "Vertex at (%.1f, %.1f, %.1f)mm", position.x, position.y, position.z)

        return PickedVertexInfo(
            ref: ref,
            bodyID: bodyID,
            position: position,
            description: desc
        )
    }

    /// Rebuilds the highlight bodies from the whole `selection` (not just the latest pick) and
    /// publishes them.
    private func rebuildSelectionHighlights() {
        refreshSelectionBodies()
        rebuildBodies()
    }

    /// Cuts `selectionBodies` from the model bodies as they are drawn now, without publishing
    /// them.
    ///
    /// `rebuildSelectionHighlights()` runs this when the selection changes, and
    /// `rebuildBodies()` when `selectionBodiesAreStale` says the bodies changed under an
    /// unchanged selection.
    ///
    /// Split into two groups so an agent's highlight reads distinctly from a human's ordinary
    /// selection (OCCTSwiftInteraction#16): the ordinary group (everything in `selection` not
    /// tagged in `agentHighlightedEntities`) renders with the long-standing yellow/cyan/magenta
    /// treatment, via `highlightBodies(for:idPrefix:faceColor:edgeColor:vertexColor:
    /// vertexPointRadius:)`; the agent group (the tagged subset) renders through the same
    /// helper with `PresentationStyle.agentHighlight`'s color and a larger vertex point
    /// radius. With no agent-highlighted entities (the sidecar not running, the common case)
    /// the agent group is always empty, so this produces exactly the bodies it always has.
    func refreshSelectionBodies() {
        selectionBodiesAreStale = false
        // `selection` and `agentHighlightedEntities` are both small (a handful of picks at
        // once, in practice), so an O(n) `contains` per entity via `PickedEntity`'s existing
        // `Equatable` (which is `isSamePick`, the one identity rule this codebase already has
        // for a picked entity) is preferable to introducing a second, Hashable-shaped copy of
        // that same rule just to back a `Set`.
        let ordinary = selection.filter { !agentHighlightedEntities.contains($0) }
        let agent = selection.filter { agentHighlightedEntities.contains($0) }

        var bodies = highlightBodies(
            for: ordinary,
            idPrefix: "selection_highlight",
            faceColor: SIMD4<Float>(1.0, 0.9, 0.0, 0.5),
            edgeColor: SIMD4<Float>(0.1, 0.9, 1.0, 1.0),
            vertexColor: SIMD4<Float>(1.0, 0.15, 0.9, 1.0),
            vertexPointRadius: 6
        )
        bodies.append(
            contentsOf: highlightBodies(
                for: agent,
                idPrefix: "agent_highlight",
                faceColor: SIMD4<Float>(
                    PresentationStyle.agentHighlight.color, 0.35),
                edgeColor: SIMD4<Float>(PresentationStyle.agentHighlight.color, 1.0),
                vertexColor: SIMD4<Float>(PresentationStyle.agentHighlight.color, 1.0),
                vertexPointRadius: 9
            ))

        selectionBodies = bodies
    }

    /// The geometry-gathering half of `refreshSelectionBodies`, extracted so the ordinary
    /// and agent-highlighted groups share one implementation instead of two near-identical
    /// copies: up to three bodies (`<idPrefix>_face`/`_edge`/_vertex`), a translucent triangle
    /// patch aggregating every selected face's own triangles, a polyline aggregating every
    /// selected edge's own segments, and a point sprite body for every selected vertex's own
    /// point, one omitted for a kind with nothing drawn to light.
    ///
    /// Each piece is copied in world space, placed by the `transform` of the body it came from
    /// (`HighlightPlacement`), so one aggregate body can hold pieces of bodies placed
    /// differently, such as a `.sideBySide` candidate and its reference, and carries no
    /// `transform` of its own.
    private func highlightBodies(
        for entities: [PickedEntity],
        idPrefix: String,
        faceColor: SIMD4<Float>,
        edgeColor: SIMD4<Float>,
        vertexColor: SIMD4<Float>,
        vertexPointRadius: Float
    ) -> [_ViewportBody] {
        let stride = 6  // interleaved [px,py,pz,nx,ny,nz]
        var faceVerts: [Float] = []
        var faceIndices: [UInt32] = []
        var faceVertCount: UInt32 = 0
        var edgeSegments: [[SIMD3<Float>]] = []
        var vertexPoints: [SIMD3<Float>] = []

        for entity in entities {
            // A highlight lights only what is drawn, so nothing of a hidden body.
            guard let body = modelBodies.first(where: { $0.id == entity.bodyID }), body.isVisible
            else { continue }
            let placement = HighlightPlacement(body.transform)
            switch entity {
            case .face(let info):
                guard let meta = metadata[info.bodyID] else { continue }
                let faceIndex = Int32(info.faceIndex)
                let triCount = body.indices.count / 3
                // `tri` walks the live body as drawn; the face table is the unwiped body's.
                let unwiped = unwipedTriangle(ofBody: info.bodyID)
                for tri in 0..<triCount {
                    guard let source = unwiped(tri), source < meta.faceIndices.count,
                        meta.faceIndices[source] == faceIndex
                    else { continue }
                    let i0 = Int(body.indices[tri * 3])
                    let i1 = Int(body.indices[tri * 3 + 1])
                    let i2 = Int(body.indices[tri * 3 + 2])
                    for idx in [i0, i1, i2] {
                        let base = idx * stride
                        guard base + stride <= body.vertexData.count else { continue }
                        placement.append(
                            vertex: body.vertexData[base..<(base + stride)], to: &faceVerts)
                        faceIndices.append(faceVertCount)
                        faceVertCount += 1
                    }
                }

            case .edge(let info):
                let edgeIndex = Int32(info.edgeIndex)
                var segmentCursor = 0
                for polyline in body.edges {
                    let segmentCount = max(polyline.count - 1, 0)
                    guard segmentCount > 0 else { continue }
                    for s in 0..<segmentCount {
                        defer { segmentCursor += 1 }
                        guard segmentCursor < body.edgeIndices.count,
                            body.edgeIndices[segmentCursor] == edgeIndex
                        else { continue }
                        edgeSegments.append(
                            [placement.point(polyline[s]), placement.point(polyline[s + 1])])
                    }
                }

            case .vertex(let info):
                // Cut from the points the body draws, as an edge is from its segments, so a body
                // that draws none (a wiped one) lights none. A point's ordinal is the one
                // `SubShapePickResolver.resolveVertex` reads: identity past `vertexIndices`.
                for (point, drawn) in body.vertices.enumerated() {
                    let ordinal =
                        point < body.vertexIndices.count ? Int(body.vertexIndices[point]) : point
                    guard ordinal == info.vertexIndex else { continue }
                    vertexPoints.append(placement.point(drawn))
                }
            }
        }

        var bodies: [_ViewportBody] = []
        if !faceIndices.isEmpty {
            bodies.append(
                _ViewportBody(
                    id: "\(idPrefix)_face",
                    vertexData: faceVerts,
                    indices: faceIndices,
                    edges: [],
                    color: faceColor,
                    // The highlight duplicates the selected face's own triangles, so at the
                    // default `.geometry` layer it ties the real surface's depth and loses the
                    // strict `.less` test (#22). `.overlay` draws it after the geometry pass.
                    // Not pickable: an overlay body would otherwise win every pick over the
                    // model it sits on.
                    isPickable: false,
                    renderLayer: .overlay
                ))
        }
        // Edge and vertex highlights stay on `.geometry` on purpose: they are lines and points,
        // not coincident-depth copies of a surface, so they already win the depth test (#22).
        // Moving them to `.overlay` would only make them show through occluding geometry.
        // Neither is pickable, for the face patch's reason: a highlight names no sub-shape, so
        // a pick it won would read as a click on nothing. A point highlight did win its pick.
        if !edgeSegments.isEmpty {
            bodies.append(
                _ViewportBody(
                    id: "\(idPrefix)_edge",
                    vertexData: [],
                    indices: [],
                    edges: edgeSegments,
                    color: edgeColor,
                    isPickable: false
                ))
        }
        if !vertexPoints.isEmpty {
            bodies.append(
                _ViewportBody(
                    id: "\(idPrefix)_vertex",
                    vertexData: [],
                    indices: [],
                    edges: [],
                    vertices: vertexPoints,
                    vertexIndices: (0..<vertexPoints.count).map(Int32.init),
                    color: vertexColor,
                    pointRadius: vertexPointRadius,
                    primitiveKind: .point,
                    isPickable: false
                ))
        }
        return bodies
    }
}

/// A body's `transform`, applied to geometry copied out of the body into a highlight.
private struct HighlightPlacement {
    private let transform: simd_float4x4
    /// The inverse transpose of the transform's linear part, which keeps a normal perpendicular
    /// to its surface under a scale or shear as well as a rotation.
    private let normalMatrix: simd_float3x3
    private let isIdentity: Bool

    init(_ transform: simd_float4x4) {
        self.transform = transform
        isIdentity = transform == matrix_identity_float4x4
        let linear = simd_float3x3(
            SIMD3(transform.columns.0.x, transform.columns.0.y, transform.columns.0.z),
            SIMD3(transform.columns.1.x, transform.columns.1.y, transform.columns.1.z),
            SIMD3(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z))
        normalMatrix = linear.determinant == 0 ? linear : linear.inverse.transpose
    }

    /// `point` in world space.
    func point(_ point: SIMD3<Float>) -> SIMD3<Float> {
        guard !isIdentity else { return point }
        let placed = transform * SIMD4<Float>(point, 1)
        return SIMD3(placed.x, placed.y, placed.z)
    }

    /// Appends an interleaved `[px, py, pz, nx, ny, nz]` vertex to `buffer`, in world space.
    func append(vertex: ArraySlice<Float>, to buffer: inout [Float]) {
        guard !isIdentity else {
            buffer.append(contentsOf: vertex)
            return
        }
        let base = vertex.startIndex
        let position = point(SIMD3(vertex[base], vertex[base + 1], vertex[base + 2]))
        var normal = normalMatrix * SIMD3(vertex[base + 3], vertex[base + 4], vertex[base + 5])
        let length = simd_length(normal)
        if length > 0 { normal /= length }
        buffer.append(contentsOf: [position.x, position.y, position.z])
        buffer.append(contentsOf: [normal.x, normal.y, normal.z])
    }
}
