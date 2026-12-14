# CADViewportService, API reference

`OCCTSwiftCADKit` provides a shared SwiftUI Metal CAD viewport: import STEP/STL/BREP
geometry, render it, route face/edge/vertex-picking results, single or multi-select,
back to your app, and paint scalar fields (deviation heatmaps and similar) over a body.
The public surface is `CADViewportService` (the controller/state owner), `CADViewportView`
(the SwiftUI view), the `PickedEntity`/`PickedFaceInfo`/`PickedEdgeInfo`/`PickedVertexInfo`/
`SelectionMeasurements`/`ScalarField`/`ColorMap`/`ScalarFieldLegend`/`LegendStop`/`FaceBounds`
result types, `SubShapeAddress`, and `CADViewportError`.

```swift
import OCCTSwiftCADKit
```

Platforms: iOS 18+ / macOS 15+ (Metal feature requirements from `OCCTSwiftViewport`).

---

## `CADViewportService`

```swift
@MainActor
@Observable
public final class CADViewportService
```

`@Observable` `@MainActor` service that owns the loaded B-Rep `Shape`, drives the Metal
viewport, and routes picking results back to the caller via `selection`. Caller-supplied
geometry (stock boxes, toolpaths, flat-pattern outlines, annotations) is staged through
the overlay API and composited with the model bodies and any selection highlights on
every viewport rebuild.

### Initializer

```swift
public init(configuration: _ViewportConfiguration = .init(
    rotationStyle: .turntable,
    displayMode: .shadedWithEdges,
    lightingConfiguration: .threePoint,
    showViewCube: true,
    showAxes: true,
    showGrid: true,
    pickingConfiguration: _PickingConfiguration(isEnabled: true)
))
```

Constructs the underlying `_ViewportController` and `InteractiveContext`. Pass a custom
`_ViewportConfiguration` (from `OCCTSwiftViewport`) to change rotation style, display
mode, lighting, overlays, or picking. The default configuration enables face picking.

```swift
// Default configuration (picking on, shaded-with-edges, turntable rotation):
let viewport = CADViewportService()

// Custom: wireframe, no grid, picking disabled.
let custom = CADViewportService(configuration: .init(
    rotationStyle: .turntable,
    displayMode: .wireframe,
    lightingConfiguration: .threePoint,
    showViewCube: true,
    showAxes: true,
    showGrid: false,
    pickingConfiguration: _PickingConfiguration(isEnabled: false)
))
```

### Properties

| Property | Type | Description |
| --- | --- | --- |
| `controller` | `_ViewportController` | Viewport controller, camera, display mode, picking config. Bind into `CADViewportView`. |
| `interactiveContext` | `InteractiveContext` | AIS interactive context backed by this viewport. Install `ManipulatorWidget`, dimensions, or extra `InteractiveObject`s here; appended bodies are composited with the CADKit-owned bodies. |
| `bodies` | `[_ViewportBody]` | All bodies currently displayed: model bodies + overlay layers + selection highlight + AIS-owned bodies. Read-only; mirrors `interactiveContext.bodies`. |
| `loadedShapes` | `[String: OCCTSwift.Shape]` | Multi-entity loads, keyed by entity id (see [Multi-body / assembly](#multi-body--assembly)). |
| `selection` | `[PickedEntity]` | Every currently selected face/edge/vertex, projected from `interactiveContext.selection`. Read-only; a plain click replaces it wholesale, and a multi-selection is built with `select(_:scheme:)` or `handlePick(_:scheme:)`. Ordered by (body id, kind, ordinal). |
| `selectionMeasurements` | `SelectionMeasurements?` | Aggregate measures over `selection`: count by kind, total area/length, combined bounds. `nil` when empty. |
| `selectionModes` | `Set<SelectionMode>` | Which sub-shape kinds picking resolves. The same state as `interactiveContext.selectionMode`, initialised to `[.face]`. |
| `shapeBounds` | `ShapeBounds?` | Axis-aligned bounds of the loaded entities, or `nil` (see the [void-bounds note](#void-bounding-boxes)). |
| `overlayIDs` | `[String]` | Sorted ids of overlay layers currently staged. |
| `visibility` | `[String: Bool]` | Per-entity visibility, keyed by entity id. A hidden entity keeps its selection, unhighlighted. |
| `scalarFieldLegend` | `ScalarFieldLegend?` | Legend for the most recently set scalar field (see [Scalar fields](#scalar-fields)). `nil` if none is set. |

### Multi-body / assembly

Several parts, or several of an assembly's occurrences, can display simultaneously as
distinct, addressable **entities**, rather than one replacing another. `loadedShapes`/`shape(id:)`/`visibility`/`removeAll()`/`entityID(forBodyID:)` all read
the one entity registry these calls write.

```swift
@discardableResult
public func load(_ shape: OCCTSwift.Shape, id: String, transform: [Double]? = nil) -> String

@discardableResult
public func loadFile(from url: URL, id: String, progress: ImportProgress? = nil) async throws -> String

@discardableResult
public func loadFromData(_ data: Data, filename: String, id: String, progress: ImportProgress? = nil) async throws -> String
```

- **`id`**, the entity id. Loading again under an id already in use replaces that
  entity. Required on every overload, so that several loads cannot silently share one id.
- **`transform`** (`load` only), places the shape before tessellating it. A rigid
  12-element affine matrix matching `OCCTSwift.Shape.transformed(matrix:)`'s layout:
  `[r00,r01,r02, r10,r11,r12, r20,r21,r22, tx,ty,tz]` (row-major 3x3 rotation, then
  translation). `nil` (default) leaves the shape as-is.
- **Returns:** `id`, echoed back.
- A file with several bodies (e.g. a multibody STEP/STL) registers as **one** entity
  whose underlying body ids are `"<id>-0"`, `"<id>-1"`, etc.
- Camera is **not** auto-focused call
  `focus(on:)` explicitly.

```swift
viewport.load(housingShape, id: "housing")
viewport.load(coverShape, id: "cover", transform: [
    1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 45,   // 45mm along Z
])
try await viewport.loadFile(from: partAURL, id: "partA")
```

```swift
public func remove(id: String)                                    // remove one entity
public func removeAll()                                           // remove every multi-entity load
public var loadedShapes: [String: OCCTSwift.Shape] { get }        // keyed by entity id
public func shape(id: String) -> OCCTSwift.Shape?
public func entityID(forBodyID bodyID: String) -> String?         // which entity owns a pick's bodyID
public var visibility: [String: Bool] { get set }                 // per-entity visibility
public func focus(on ids: [String])                               // frame the camera on a subset
```

`focus(on:)` no-ops when none of `ids` is loaded, and also when none of the loaded ones has a
bounding box (see [Void bounding boxes](#void-bounding-boxes)).

```swift
viewport.visibility = ["cover": false]
viewport.focus(on: ["housing"])
viewport.remove(id: "cover")

for hit in viewport.selection {
    if let entityID = viewport.entityID(forBodyID: hit.bodyID) {
        print("hit entity:", entityID)
    }
}
```

**Memory behavior:** each occurrence loaded via `load(_:id:transform:)` is tessellated
independently, v1 does not deduplicate geometry across repeated instances of the same
part (an assembly's shared-definition/occurrence model is not implemented). Measured on
this machine: 1245 occurrences of a plain 10×8×6mm box (a synthetic proxy, not the actual
reference corpus's own geometry) cost ~646 MB resident memory, ~0.52 MB/occurrence, real
parts will cost more per occurrence than this proxy. Sharing tessellated geometry across
occurrences of the same product would very likely reduce memory substantially for an
assembly with many repeated instances of a small number of unique products; worth a
follow-up if this becomes a real constraint.

### Overlay layers

Overlays are named layers of caller-managed geometry, composited with the model and
selection highlight on every viewport rebuild. Layers composite in ascending order of
their `id` (use `0_stock`, `1_toolpath` if z-order matters).

```swift
public func setOverlay(id: String, bodies: [_ViewportBody])  // add or replace a layer
public func clearOverlay(id: String)                          // remove one layer
public func clearAllOverlays()                                // remove every layer (model + selection untouched)
public var overlayIDs: [String] { get }                       // sorted layer ids
```

```swift
viewport.setOverlay(id: "0_stock", bodies: [stockBox])
viewport.setOverlay(id: "1_toolpath", bodies: rapidLines + cutLines)
viewport.clearOverlay(id: "1_toolpath")
print(viewport.overlayIDs) // ["0_stock"]
```

<!-- 3D render TODO: viewport with a model plus a stock-box overlay -->

### Selection

```swift
public func clearSelection()

public func select(_ entity: PickedEntity, scheme: SelectionScheme = .replace)
public func handlePick(_ result: _PickResult?, scheme: SelectionScheme)
public func pickedEntity(for result: _PickResult) -> PickedEntity?
```

`clearSelection()` empties `selection` and removes the highlight bodies. A plain click
replaces the selection, matching `OCCTSwiftAIS`'s own point-pick behavior, so `selection`
becomes `[thatOneEntity]` (see [Picks with a scheme](#picks-with-a-scheme) for a click that
adds or toggles). `selectionModes` (default `[.face]`) gates which kinds resolve; add
`.edge`/`.vertex` to opt into edge/vertex picking, or remove `.face` to disable face picking.

```swift
// React to picks (e.g. inside a SwiftUI view observing the @Observable service):
for entity in viewport.selection {
    switch entity {
    case .face(let face):
        print(face.description)            // e.g. "Horizontal face at Z=20.0, 50.0x30.0mm"
        print("face index:", face.faceIndex)
    case .edge(let edge):
        print(edge.description)            // e.g. "Line edge, 25.0mm"
    case .vertex(let vertex):
        print(vertex.description)          // e.g. "Vertex at (10.0, 5.0, 0.0)mm"
    }
}

// Opt into edge/vertex picking (default is face-only):
viewport.selectionModes = [.face, .edge, .vertex]

// Programmatically clear:
viewport.clearSelection()
```

Each highlight is visually distinguishable by kind: a translucent yellow triangle patch
aggregating every selected face's own triangles, a bright cyan polyline aggregating every
selected edge's segments, a bright magenta point sprite per selected vertex. A body whose
`ViewportBody` has no `edgeIndices`/`vertices` populated (not edge/vertex pickable) simply
never produces an edge/vertex pick on that body, face picking on the same body is
unaffected. Every highlight is copied from the body as drawn (a face's triangles, an edge's
segments, a vertex's point). No highlight is pickable, so a click on something selected picks the
sub-shape under it again. A highlight is rebuilt when the selection changes, whenever a
[comparison](#comparison) changes the bodies, and whenever a cap cuts a body again or is removed,
after the selection has been remapped onto the new body (see [Clipping](#clipping)). A highlight
lights nothing of a hidden body: an entity hidden through `visibility`, or a body a
[cap plane](#clipping) clips away entirely, keeps its selection but none of it is lit, and it is
lit again when the body is shown, including by an escalation preview naming it.

`selectionModes` **is** `interactiveContext.selectionMode`, not a copy of it: reading or
writing either reads or writes the other. It is initialised to `[.face]` at `init`,
overriding the interactive context's own `[.body]` default. Assigning a different set
clears the selection, which is the interactive context's documented behaviour for
`selectionMode` and now applies here too.

`SelectionMode.body` selects a `SubShape.body` in the interactive context, for objects
displayed there directly via `interactiveContext.display(_:style:)`. It still produces no
`PickedEntity`, because there is no whole-body case: read `interactiveContext.selection`
for those. This property is the sub-shape projection.

<!-- 3D render TODO: viewport with a picked face highlighted in yellow -->
<!-- 3D render TODO: viewport with a picked edge highlighted in cyan -->
<!-- 3D render TODO: viewport with a picked vertex highlighted in magenta -->

### Multi-selection

Build a selection spanning more than one entity with `select(_:scheme:)`:

```swift
public func select(_ entity: PickedEntity, scheme: SelectionScheme = .replace)
```

- **`scheme`**, `OCCTSwiftAIS.SelectionScheme` (`.replace`/`.add`/`.remove`/`.xor`), the
  same combination semantics `selectRectangle`/`selectPolygon` area selection uses on the
  AIS side. `.replace` (default) assigns `selection = [entity]`; `.add` appends if not
    already present; `.remove` drops it; `.xor` toggles it. Membership is `SubShapeRef`'s
  own `uid`-preferring rule, which `PickedEntity`'s `Equatable` mirrors, so the same
  durable face/edge/vertex is recognized as already-selected regardless of which ephemeral
  ordinal it was picked at this time.

`select(_:scheme:)` delegates to `interactiveContext.select(_:scheme:)`, which holds the
selection. A pick on a body the interactive context displays itself is left alone rather
than treated as an unresolved pick, so an AIS-displayed object can stay selected; a pick on
empty space still clears the whole shared selection.

```swift
viewport.select(faceA)                       // selection = [faceA]
viewport.select(faceB, scheme: .add)         // selection = [faceA, faceB]
viewport.select(faceA, scheme: .remove)      // selection = [faceB]
viewport.select(faceB, scheme: .xor)         // selection = []
```

The selection survives operations unrelated to it: `remove(id:)`/`removeAll()` drop only
the selection entries that referenced the removed entity's bodies, leaving the rest
selected: the selection reports what's gone by no longer containing it, rather than either
lingering on stale picks or being wiped wholesale for an unrelated change.

#### Several at once, and sub-shapes known by address

```swift
public func select(_ entities: [PickedEntity], scheme: SelectionScheme = .replace)

@discardableResult
public func select(_ addresses: [SubShapeAddress], scheme: SelectionScheme = .replace)
    -> [SubShapeAddress]

public func pickedEntities(at address: SubShapeAddress) -> [PickedEntity]

public func loadedIdentity(ofBody bodyID: String) -> ShapeIdentity?
```

For a host that knows what to select from its own model rather than from a pick
(OCCTSwiftInteraction#81), such as a drawing ledger selecting the faces a dimension was measured
on.

- **`select(_ entities:scheme:)`** applies `select(_:scheme:)`'s rules to a whole list as **one
  change**, through the interactive context's set overload: `selectionChanges` publishes once
  (`.programmatic`), the highlight is cut once, and the selection sidecar writes `selection.json`
  once. A run of single calls does each of those once per entity, and the sidecar writes every
  partial selection on the way.
- **`select(_ addresses:scheme:)`** selects the sub-shapes [`SubShapeAddress`](#subshapeaddress)
  values name, as one change, and returns the addresses that name nothing, in the order given.
  With two list forms, an untyped empty literal (`select([])`) is ambiguous: write
  `[PickedEntity]()`, or call `clearSelection()`.
- **`pickedEntities(at:)`** gives the entities an address names without selecting them, enriched
  exactly as a viewport pick of each (`description`, bounds, area, curve type, length, position).
  Use it for `setAgentAttention(_:label:)`, an `EscalationRequest`, or a description shown before
  selecting.
- **`loadedIdentity(ofBody:)`** is the body's `ShapeIdentity` as loaded: the shape, its graph (the
  one `load(_:id:graph:transform:)` was given, or the one the service minted), and the tables an
  address's ordinal indexes. `nil` for a body this service has not loaded.

**An address's ordinal is the body's as loaded, and a cap does not change it.** It indexes
`loadedIdentity(ofBody:)`'s tables, which number the sub-shapes of the shape the body was loaded
from (as placed, when it was loaded with a `transform`), as a host's own `ShapeIdentity(shape:)`
of that shape does. A cap-enabled clipping plane
recuts the body and renumbers it as drawn, but each entry point maps the address onto the body as
drawn when it is called, through the same split history the selection follows across a recut:

| The cap... | the address selects |
|---|---|
| is off, or leaves the sub-shape alone | the sub-shape |
| divides it | each piece the cap keeps |
| removes it | nothing: the address is returned |

So a host can store addresses, or a `loadedIdentity(ofBody:)` read, across any number of
recuts. What it cannot do is mix the two numberings: while a cap is active, `selection`'s
`faceIndex`/`edgeIndex`/`vertexIndex`, its uids and `selection.json`'s `index` name the cut body,
and are not addresses. (Once a cap has cut the body, `selection`'s uids are those of a graph the
service minted for the body as drawn, even after the cap is removed, so they do not resolve in
`loadedIdentity(ofBody:)`'s graph.) The cap face, and an edge or vertex the cut made, have no address, since
the body as loaded has no such sub-shape. The tables of the body as drawn stay internal: every
recut renumbers them, and nothing a host is given indexes them except a pick.

**Invalid input is skipped, not fatal.** An address on a body this service has not loaded, with
an ordinal outside the body's table (negative included), or naming a sub-shape a cap removed or
one with nothing to describe a pick by (a face with no bounding box), selects nothing and comes back
from `select(_ addresses:scheme:)`; the rest are applied. The scheme applies to what was found:

- An entry listed twice counts once, so `.xor` toggles it once.
- `.replace` with nothing found clears the selection.
- Any other scheme with nothing found changes nothing, publishes nothing and writes nothing.

A hollow clipping plane removes nothing from the body, so a sub-shape behind one still selects, as
does one on a hidden body, whose highlight lights nothing. Like `select(_:scheme:)`, neither list
form is gated by `selectionModes`. A face selected by address has no `scalarValue` under a
`.perTriangle` field, as for area selection, since there is no picked triangle to sample.

```swift
// The faces a ledger row names, by the ordinals the host found in the loaded tables:
if let faces = viewport.loadedIdentity(ofBody: "part")?.faces.shapes {
    let ordinals = faces.indices.filter { faces[$0].map(matchesFingerprint) == true }
    let missing = viewport.select(
        ordinals.map { SubShapeAddress(bodyID: "part", kind: .face, ordinal: $0) },
        scheme: .replace)
    // `missing` lists any a cap has removed.
}

// A list of entities, as one change (restoring a stored selection, say):
viewport.select(storedEntities, scheme: .replace)
```

```swift
public var selectionMeasurements: SelectionMeasurements? { get }
```

Aggregate measures over the current selection, see
[`SelectionMeasurements`](#selectionmeasurements). `nil` when `selection` is empty. Named
`selectionSummary` (returning a `SelectionSummary`) until OCCTSwiftInteraction#3; both old
spellings were removed in 2.0.0. It was renamed because `OCCTSwiftUXKit` has an unrelated public
`SelectionSummary` of its own.

```swift
if let summary = viewport.selectionMeasurements {
    print(summary.faceCount, summary.edgeCount, summary.vertexCount)
    print(summary.totalArea, summary.totalLength)
    print(summary.bounds)
}
```

### Picks with a scheme

`handlePick(_:scheme:)` takes a pick as the viewport delivers it and applies it as
`select(_:scheme:)` would, published with the source `.viewportPick`. A plain click is
`.replace`. A pick that names nothing (empty space, a kind `selectionModes` leaves out,
geometry a clip plane has cut) clears the selection with `.replace` and leaves it alone with
the other three, so one miss does not undo a set the person is building. A body the
interactive context displays itself picks through that context, which always replaces.

A pick result carries no modifier keys, so a host that wants a modifier click to add or
toggle reads them when the button goes down and takes over `controller.onPick`:

```swift
// macOS: note the key at the click, since it may be up by the time the pick arrives.
var toggles = false
let earlier = viewport.controller.onInputEvent
viewport.controller.onInputEvent = { event in
    earlier?(event)
    if case .tap = event { toggles = NSEvent.modifierFlags.contains(.command) }
}
// Weak: the service holds the controller, which holds this closure.
viewport.controller.onPick = { [weak viewport] result in
    Task { @MainActor in viewport?.handlePick(result, scheme: toggles ? .xor : .replace) }
}
```

On macOS, when a pick arrives depends on the OCCTSwiftViewport release the host resolves. Up to
1.3.8 it arrives as the button goes down, before a click can be told from a drag, so a drag that
moves the camera also picks where it starts: from empty space it clears the set, and from a face
it replaces the set with that face. The change for OCCTSwiftViewport#313, not in a release yet,
publishes a click's pick at the release and none for a drag. The sample above works with both.

On 1.3.8 and earlier, a host whose person builds a set and then turns the model can hold a pick
until the button is released, and drop it if the pointer has moved. Such a hold must apply at once
a pick that arrives with the button already up (`NSEvent.pressedMouseButtons`): under the newer
timing a local monitor for the mouse-up has already run when the pick arrives.

`pickedEntity(for:)` returns the entity a pick names and selects nothing, for a host that
chooses among several candidates first, such as the results of a region pick. It is `nil`
where the pick names none.

### The click that activates a window

```swift
public func noteMouseDown(windowWasActive: Bool)
```

On macOS the click that brings a window forward also reaches the viewport as an ordinary pick,
and over empty space it would clear the selection. `noteMouseDown(windowWasActive:)` records
whether the window was key when the button went down, and the empty pick of a click on a window
that was not is ignored. `CADViewportView` calls it. A host that embeds the Metal view by hand
calls it for every primary mouse-down on the viewport, from a local event monitor for
`.leftMouseDown`, where `window.isKeyWindow` still gives the answer from before the click.

The press is remembered while the button is held and for half a second after it comes up, so it
does not matter whether the pick arrives at the press or at the release
([Picks with a scheme](#picks-with-a-scheme)), or how long the button is held. The service watches
for the release itself, and takes a menu starting to track as one, since a context menu takes the
mouse-up. So call it at the press: a call made after the button is up waits for the next release.
The next mouse-down replaces a press that no pick answered, such as one that dragged.

### Scalar fields

```swift
public func setScalarField(_ field: ScalarField?, forBody id: String)
public func scalarField(forBody id: String) -> ScalarField?
public var scalarFieldLegend: ScalarFieldLegend? { get }
```

`setScalarField` paints (or, with `nil`, clears) a scalar value per face or per triangle
over a loaded body, deviation, curvature, wall thickness, confidence: anything indexed by
face ordinal or triangle.

**Current cost:** this rebuilds the whole body (a fresh `generation`), not just its GPU
`TriangleStyle` buffer. `OCCTSwiftViewport`'s own `ViewportBody.triangleStyles` is
documented to support a cheap in-place mutation instead (`generation` unchanged, only the
style buffer re-uploads), but that was empirically confirmed to silently not update an
already-rendered body against `OCCTSwiftViewport`'s currently-pinned floor: its renderer
only rebuilds a body's GPU buffers when `generation` changes, and an in-place
`triangleStyles` mutation never changes it. This is a workaround for what looks like an
upstream caching bug, tracked as a known limitation, `setScalarField`'s own signature
won't need to change if/when it's fixed upstream.

```swift
let field = ScalarField(
    domain: .perFace,
    values: perFaceDeviationMM,           // [Double], indexed like PickedFaceInfo.faceIndex
    range: -2.0...2.0,                    // nil auto-ranges to values' own min/max
    colorMap: .diverging(center: 0),
    label: "deviation",
    unit: "mm"
)
viewport.setScalarField(field, forBody: "candidate")
viewport.scalarField(forBody: "candidate")   // ScalarField?, round-trips what was set
viewport.setScalarField(nil, forBody: "candidate")   // clears it
```

`scalarFieldLegend` reports the most recently set (still-active) field's label, unit,
range, and evenly-spaced color stops, read it to render a color bar with real tick
labels; an unlabelled heatmap is decorative. Removing/replacing a body clears its field; if
that body was the one the legend was tracking, it falls back to another still-active field
on a different body if one exists, and only goes `nil` once no body has an active field at
all.

```swift
if let legend = viewport.scalarFieldLegend {
    print(legend.label, legend.unit ?? "", legend.range)
    for stop in legend.stops { print(stop.value, stop.color) }
}
```

A face pick reports its scalar value directly (`PickedFaceInfo.scalarValue: Double?`),
see [`PickedFaceInfo`](#pickedfaceinfo). `nil` when no field is set on that body.

See [`ScalarField`](#scalarfield) / [`ColorMap`](#colormap) / [`ScalarFieldLegend`](#scalarfieldlegend)
for the full type definitions.

### Comparison

```swift
public private(set) var comparison: ComparisonView?
public func setComparison(_ comparison: ComparisonView?)
```

Displays two already-loaded entities against each other, typically a source mesh
(`referenceID`) and a reconstructed solid (`candidateID`), for reconstruction review.
Settable and clearable repeatedly (including switching to a different mode, or a different
`position`/`referenceOpacity` for the same mode) without reloading either entity: each call
first undoes whatever the previous comparison did before applying the new one.

```swift
viewport.load(sourceMesh, id: "reference")
viewport.load(reconstructedSolid, id: "candidate")

viewport.setComparison(ComparisonView(referenceID: "reference", candidateID: "candidate", mode: .overlay(referenceOpacity: 0.3)))
viewport.setComparison(ComparisonView(referenceID: "reference", candidateID: "candidate", mode: .wipe(axis: .x, position: 0)))
viewport.setComparison(nil)   // restores both entities' plain display
```

- **`.overlay(referenceOpacity:)`** ghosts the reference by lowering its bodies' alpha
  (clamped to `0...1`). An in-place mutation of `_ViewportBody.color`: safe, since the
  renderer reads `color` fresh into its per-frame uniforms rather than caching it behind
  `generation` the way `triangleStyles` is (see the [scalar fields](#scalar-fields)
  section above for that distinction).
- **`.deviation`** is a marker only, CADKit doesn't compute the reference-to-candidate
  distance itself. Call `setScalarField(_:forBody:)` on the candidate with the
  precomputed values first; this mode just records that deviation display is active, so
  clearing it (`setComparison(nil)`, or switching to a different mode) also clears the
  scalar field on each of the candidate's bodies. A candidate loaded with `loadFile(from:id:)`
  has bodies named `<id>-0`, `<id>-1` and so on, so set its field on those body ids.
- **`.sideBySide`** offsets the candidate's bodies along X so it sits beside the reference
  rather than overlapping it, via `_ViewportBody.transform` (also read live per frame, so
  no re-tessellation). Since there's only ever one camera/viewport, "linked cameras" is
  automatic. A face, edge or vertex selected on the candidate is highlighted on the candidate,
  offset with it, and goes back with it when the comparison ends.
- **`.wipe(axis:position:)`** spatially splits the two at a plane perpendicular to `axis`
  at world coordinate `position`: the reference is visible where its geometry's
  coordinate along `axis` is less than `position`, the candidate where it's greater or
  equal. Implemented by filtering each body's own triangles (not
  `ViewportController.clipPlanes`, which clips the whole scene uniformly and can't show
  the two sides differently), see `CLAUDE.md`'s "Things to be careful about" for why, and
  what a wiped body loses (wireframe edges, vertex-picking) as a result. A face pick on a
  wiped body names the face under the cursor, and its `scalarValue` is the value painted on
  the picked triangle. A selected face's highlight lights only the triangles the wipe leaves
  drawn, whether the face was selected before the wipe or during it, and follows the wipe as it
  moves, switches mode or is cleared. A wiped body draws no edges or vertex points, so an edge or
  vertex selected on it, before the wipe or during it, is not lit while the wipe lasts and is lit
  again when it ends.

`comparison` reports the currently active `ComparisonView`, or `nil`. Removing (or
reloading, which removes then re-adds) either the reference or candidate entity clears the
comparison rather than leaving it referencing stale geometry.

A visibility you set while a comparison is active sticks. `visibility[id] = false` (and `= true`)
on the reference or the candidate survives clearing the comparison, switching its mode, and any
clipping-plane change made in the meantime, for `.overlay`/`.sideBySide`/`.wipe`: the clear restores
the reference's opacity, the candidate's offset and the wiped triangles, but not the visibility the
entity had when the comparison began. The same holds for an escalation preview body that is a
model body, and for an entity that is also capped.

So does a scalar field. `setScalarField(_:forBody:)` on the reference or the candidate during an
`.overlay`, `.sideBySide` or `.wipe` comparison (setting a field or clearing one) survives clearing
the comparison, switching its mode, and any clipping-plane change made in the meantime. Under
`.wipe`, a `.perTriangle` field is indexed by the body's own triangles, as loaded, not by position
in the subset the wipe keeps, so each kept triangle shows its own value. Setting a field during a
`.wipe` re-filters both entities' bodies, the same cost as moving the wipe. A genuine cap cut still
clears the field, as it does outside a comparison.

See [`ComparisonView`](#comparisonview) / [`ComparisonMode`](#comparisonmode) /
[`ComparisonAxis`](#comparisonaxis) for the full type definitions.

### Clipping

```swift
public var clippingPlanes: [ClippingPlane] { get set }
public func addClippingPlane(origin: SIMD3<Double>, normal: SIMD3<Double>, showCapSurface: Bool = true) -> String
public func removeClippingPlane(id: String)
public func sectionSweep(axis: SIMD3<Double>, position: Double)
```

Clipping/section planes, hides geometry on one side, interactively, and (with
`showCapSurface: true`, the default) shows the cut as solid material rather than hollow.

```swift
let planeID = viewport.addClippingPlane(origin: .zero, normal: SIMD3(0, 0, 1))
viewport.sectionSweep(axis: SIMD3(0, 0, 1), position: sliderValue)   // steps ONE dedicated plane
viewport.removeClippingPlane(id: planeID)
```

- **Clipping itself** pushes every plane in `clippingPlanes` to `OCCTSwiftViewport`'s
  `ViewportController.clipPlanes`: a global, GPU-only mechanism (up to 4 *enabled* planes,
  applied uniformly to the whole scene every frame). This part is instant/interactive
  regardless of geometry complexity, and is what makes `sectionSweep` safe to call on every
  frame of a scrub when `showCapSurface: false`.
- **Capping** (`showCapSurface: true`) is NOT a shader trick, `OCCTSwiftViewport` has no
  shader-level capping, so it's a genuine B-Rep split (the OCCT calls
  `OCCTSwift.Shape.split(atPlane:normal:)` makes, run so as to keep the splitter's history) and
  retessellation, sequentially against every cap-enabled plane, for each body a cap-enabled
  plane actually intersects (bodies nowhere near any plane are left completely untouched,
  no retessellation, no durable-identity churn). This is real geometry work, not a cheap GPU
  operation for the bodies it does touch: expect a per-body cost proportional to the shape's
  complexity on every `clippingPlanes` mutation. A caller doing a live, capped `sectionSweep`
  scrub on complex geometry that plane actually cuts through should expect this cost, or
  switch to `showCapSurface: false` while dragging and enable capping only once the drag
  settles. A body with an active `ScalarField` (`setScalarField(_:forBody:)`) loses it the
  moment that body is genuinely cut, the field's ordinals don't correspond to the new
  tessellation, so it's cleared rather than silently mispainted; re-`setScalarField` after.
- **A cut and the restore mesh a body as its load did** (OCCTSwiftInteraction#82): at the
  `meshDeflection` it was loaded at, not the current one, for a shape loaded with
  `load(_:id:...)`, and with the loader's own settings for a file load. A coarse preview stays
  coarse through a cap and its removal.
- **A re-mesh that fails puts the uncut body back whole** (OCCTSwiftInteraction#86). If meshing a
  new cut, or the restore after the cap goes, fails, the body is shown uncut (hollow where the
  plane clips it) with its own mesh, metadata, identity tables and graph together, so picks and the
  selection name what is drawn, and the selection is remapped onto it as when the cap is removed.
  The next recompute tries the cut again. A body a plane had hidden entirely is only shown again.
- **The selection follows a cut** (OCCTSwiftInteraction#77). Cutting a body again, or
  restoring it when the cap goes, renumbers its faces, edges and vertices and mints its durable
  uids afresh, so the selection on it is remapped onto the new body: a selected sub-shape the
  cut leaves alone stays selected, one it divides becomes its pieces, a piece becomes the whole
  sub-shape again when the cap is removed, and the cap face, or an edge or vertex where the plane
  crossed the body, becomes what the plane makes from the same sub-shape when it moves. Each
  entry then carries the new ordinal and the new graph's uid, in `selection`, in
  `selection.json` and in the highlight. **A selected sub-shape the cap removes entirely leaves
  the selection**, as does the cap face (or a section edge or vertex) once the cap is removed,
  and it does not come back when the cap moves away again: the selection only names what the
  body has. A body a plane hides entirely is not recut, so its selection is untouched. Each
  remapped body publishes one `SelectionChange` with source `.bodyRecut(bodyID:)`, carrying
  entities re-enriched from the new body even where they compare equal to the old ones (on a body
  whose graph failed to build, refs compare by ordinal, OCCTSwiftInteraction#85). The agent's
  attention marker and a pending escalation follow the cut the same way (#85): `agentAttention`
  moves to its image, keeping its label, or to the piece with the lowest ordinal when the cut
  divided its sub-shape, and **is cleared, label and all, when it has no image**;
  `pendingEscalation` keeps its id, question, candidates and context, its `entities` become their
  images, one with no image leaves them, and **it stays pending even with none left**. The mapping
  is OCCT's own split history, not a geometric match, so it is exact; the one gap is the
  `fuseAll` that joins several kept pieces when a plane leaves more than one, which has no
  history and rebuilds what it merges where two kept pieces touch, so a sub-shape it rebuilt
  leaves the selection.
- **Multiple planes compose**, both for hollow clipping (native to
  `controller.clipPlanes`) and for capping (`clippingPlanes` filtered to `showCapSurface ==
  true` are applied as a sequential chain of splits, so the visible remainder is their
  intersection).
- **Picking respects clipping**, even though `OCCTSwiftViewport`'s own GPU pick pass doesn't:
  a face/edge/vertex pick's own world-space position is tested against every enabled plane
  (up to the first 4, matching the renderer's own limit) before it resolves, so clipped-away
  geometry can't be picked and the surfaces a clip reveals pick normally.
- **Reloading picks up an already-active cap immediately**, every loader (`load`/
  `load`/`loadFile`/`loadFromData`, including reloading under an id already in use)
  ends by syncing clipping state, so newly-loaded (or freshly-reloaded) geometry never
  displays uncut or hollow-without-a-cap until some unrelated later clipping-plane call
  happens to trigger the sync.
- **A visibility you set on a capped entity sticks.** `visibility[id] = false` (and `= true`) on
  an entity a cap plane has cut survives every later cap recompute (a plane moved, added or
  removed, an unrelated entity loaded), and removing the plane returns the entity to the
  visibility you last set, not the one it had when it was first capped. The same holds for an
  escalation preview body that is a model body. A body hidden only because a plane clipped it
  away entirely is still shown again when the plane stops doing that.
- An independently active `setComparison(_:)` comparison on the same entity survives a
  clipping-plane change (and vice versa) for `.overlay`/`.sideBySide`/`.wipe`: each properly
  undoes and reapplies around the other's recompute, rather than one silently discarding the
  other's mutation, and a visibility you set meanwhile is kept by both. `.deviation` doesn't
  need this treatment at all: it has no body for clipping to preserve, and is left untouched
  by any clipping-plane change (a genuine re-cut of the candidate's own body still correctly
  clears its scalar field, independently).

See [`ClippingPlane`](#clippingplane) for the full type definition, and `CLAUDE.md`'s
"Things to be careful about" for the bounds-based heuristics `cappedShape` uses.

### Escalation

```swift
public private(set) var pendingEscalation: EscalationRequest?
public func present(_ request: EscalationRequest) async -> EscalationResponse
public func respond(_ response: EscalationResponse)
public func respondWithCurrentSelection()
```

The runtime half of a human-in-the-loop model: ask a bounded question grounded in specific
geometry, and await an answer, by candidate choice, by picking geometry instead, by
deferring, or by rejecting.

```swift
let request = EscalationRequest(
    id: "hole-42",
    entities: [pickedFace],           // highlighted automatically when presented
    question: "Through-hole or blind pocket?",
    candidates: [
        EscalationCandidate(id: "through", label: "Through-hole"),
        EscalationCandidate(id: "blind", label: "Blind pocket"),
    ],
    context: ["depth": "12.4mm", "diameter": "6.0mm"]
)

let response = await viewport.present(request)
```

`present(_:)`:
- Highlights `request.entities` via the same mechanism a real pick uses
  (`select(_:scheme:)`: `.replace` then `.add` for each), replacing the current `selection`.
- Shows any supplied `EscalationCandidate.previewBodyID` (searched across `modelBodies` and
  every overlay layer), but doesn't hide it again itself once the escalation resolves;
  that's the caller's responsibility, same as it owns staging the preview body in the first
  place.
- Sets `pendingEscalation`, then suspends until answered.
- If a PREVIOUS escalation is still pending, resolves it `.deferred` first, so calling
  `present(_:)` again is always safe, no leaked continuation, no silently-abandoned prior
  question.
- If the awaiting `Task` is cancelled (a SwiftUI `.task` whose view disappeared, an agent
  racing this against its own timeout), resolves `.deferred` on its own too, rather than
  leaving `pendingEscalation` stuck with nothing left to resolve it.

The answer arrives however the caller's UI wires it up, typically a button in
[`EscalationCardView`](#escalationcardview) calling `respond(_:)` with the appropriate case,
or `respondWithCurrentSelection()` for "the human picked something instead of choosing a
candidate":

```swift
viewport.respond(.chose(candidateID: "through"))
viewport.respond(.deferred)
viewport.respond(.rejected(reason: "not enough context"))
viewport.respondWithCurrentSelection()   // wraps viewport.selection in .picked(...)
```

Removing (or reloading) an entity any of the pending escalation's `entities` belongs to,
or a full `removeAll()`: auto-resolves it `.rejected("referenced geometry was removed")`
rather than leaving `present(_:)` suspended over geometry that no longer exists.

A cap that cuts, moves off or stops cutting a body the escalation names does not resolve it.
`pendingEscalation` becomes the same request (same id, so `present(_:)` still returns its
answer) with each entity on that body replaced by its images on the recut body, as the selection
is, and an entity with no image dropped. It stays pending even when no entity is left: the cap
changes what is drawn, not the model (OCCTSwiftInteraction#85). Removing a body it was presented
about still rejects it, even once it names nothing on that body.

See [`EscalationRequest`](#escalationrequest) / [`EscalationCandidate`](#escalationcandidate) /
[`EscalationResponse`](#escalationresponse) for the full type definitions, and
[`EscalationCardView`](#escalationcardview) for the SwiftUI presentation.

### Agent selection sidecar

```swift
public func startSelectionSidecar(
    directory: URL,
    hostName: String = "OCCTSwiftInteraction",
    hostVersion: String = "0.0.0"
) throws
public func stopSelectionSidecar()
```

The agent-viewport selection bridge (OCCTSwiftInteraction#16): writes this service's live
selection out to `<directory>/selection.json` on every change, watches
`<directory>/highlight_requests/` (via `OCCTSwiftIO.DirectoryWatcher`) for a request an
MCP-side agent dropped, and applies each well-formed one via `select(_:scheme:)` or
`present(_:)`. macOS-only (`DirectoryWatcher` is Darwin-only; absent on iOS). Full wire
format: `okf/decisions/agent-viewport-selection-bridge.md`.

```swift
try viewport.startSelectionSidecar(directory: sceneDirectory, hostName: "ACADStudio", hostVersion: "1.4.2")
// ... an MCP-side agent drops highlight_requests/<id>.json, this service applies it,
// writes the outcome to highlight_requests/handled/<id>.json, then deletes the request ...
viewport.stopSelectionSidecar()
```

- **`directory`**: the shared scene directory (the same one `manifest.json` lives in).
  Created if absent, along with `highlight_requests/` and `highlight_requests/handled/`.
- **`hostName`/`hostVersion`**: written into `host.json`, identifying this host application
  to a reader. This package has no name of its own to default to sensibly; a host embedding
  `CADViewportService` should pass its own.
- Idempotent against a previous call: `startSelectionSidecar` stops whatever the sidecar was
  doing first, so calling it again (a new scene directory) never leaks the old watcher or
  `host.lock`.
- Takes an exclusive, advisory `host.lock` in `directory` for as long as the sidecar runs,
  per the ADR's single-host-per-directory liveness contract. Throws
  `CADViewportError.sidecarHostAlreadyRunning` if another process already holds it. A start that
  throws partway stops the sidecar again, so nothing is left held.
- Each request gets one `handled/<id>.json` outcome, and the request file is deleted once that
  outcome is written, never before (#63), so a client reads the outcome back, not the request. A
  request file that does not decode, or whose `id` is not its filename stem, gets no outcome and is
  left in place.
- A highlight request naming a `bodyId` that isn't loaded, or a `kind`/`index` that doesn't
  resolve, is answered in `handled/` with `outcome: "rejected"` and a reason, never silently
  dropped. A request carrying a `question` is presented via `present(_:)` instead of a plain
  `select(_:scheme:)`, mapping onto a single-entity `EscalationRequest`, with the question shown
  exactly as sent.
- A `question` that is absent, empty, or draws nothing (`AgentAttentionLabel.isBlank(_:)`, the rule
  a label is judged by below) is no question (#62). Its request opens no escalation and lands
  exactly where a request without a question would, `label` and `target` included, so a blank
  question can no longer open a card with nothing to read. A dropped non-empty question puts
  `question dropped: it has no visible character` in the handled file's `reason` on `applied`,
  joined with `; ` ahead of any label reason; an empty one is dropped silently, as an empty label
  is. `HighlightRequestPayload.escalationQuestion` is the one place the rule lives.
- An entity highlighted this way (not via a real pick or a caller's own
  `select(_:scheme:)`) renders with `PresentationStyle.agentHighlight`'s distinct hollow
  treatment instead of the ordinary yellow/cyan/magenta selection color, so a viewer can
  tell "the agent is pointing at this" from "I selected this" at a glance.
- A request lands in `agentAttention` by default (`target` absent or `"attention"`), not in
  `selection`: one entity at a time, human selection untouched, rendering left to the host.
  `target: "selection"` is the explicit opt-in to the behaviour described above, and a request with
  a `question` (one with a visible character, as above) always selects.
  `setAgentAttention(_:label:)` sets or clears the marker directly.
  An optional `label` on the request lands in `agentAttentionLabel`, which is nil whenever
  `agentAttention` is nil and is replaced or cleared with it (#35).
  See the ADR and OCCTSwiftInteraction#29. The marker names the body as it is drawn now: a cap
  recut carries it to its image (the lowest ordinal, where the cut divided its sub-shape) and
  clears it when it has none, so a later `remove` or `xor` resolves against the same tables as
  the marker (#85).
- `setAgentAttention(_:label:)` is the one place a label is bounded, so a host calling it
  directly and a request file get the same answer (#54). The rule:
  - **Blank is no label.** A label whose every Unicode scalar is whitespace (`White_Space`), a
    control character (general category Cc), a `Default_Ignorable_Code_Point`, or one of seven
    named characters draws nothing, and is held as nil. That catches what OCCTMCP's
    `.whitespacesAndNewlines` trim lets through: a zero-width joiner or non-joiner, a word joiner,
    a byte order mark, a bidi override, a variation selector, the Hangul fillers (U+115F, U+1160,
    U+3164, U+FFA0), a control such as BEL. (Apple's Foundation does trim U+200B ZERO WIDTH SPACE,
    a legacy inclusion, so OCCTMCP already refuses a label of only that.) The named seven exist to
    draw nothing but are in none of those classes: U+2800 BRAILLE PATTERN BLANK, the interlinear
    annotation controls U+FFF9 to U+FFFB, U+FFFC OBJECT REPLACEMENT CHARACTER, U+16FE4 KHITAN
    SMALL SCRIPT FILLER and U+1D159 MUSICAL SYMBOL NULL NOTEHEAD. Format characters (general
    category Cf) are not blank as a class. The common invisible ones are default-ignorable
    already. Of the 32 that are not, 13 are the `Prepended_Concatenation_Mark` characters (U+0600
    ARABIC NUMBER SIGN, U+06DD ARABIC END OF AYAH and their kin), signs written over the text
    after them; 3 are the named U+FFF9 to U+FFFB; and 16 are the Egyptian hieroglyph format
    controls U+13430 to U+1343F. The first and last groups are left as visible: whether one draws
    on its own depends on the font. U+1680 OGHAM SPACE MARK is `White_Space`, so it counts as blank although some
    fonts draw a stroke for it, the same answer OCCTMCP's trim gives. Only the whole label is
    judged: an invisible character between visible ones is kept, and leading or trailing
    whitespace around a visible label is kept, as OCCTMCP writes it.
  - **At most 80 characters, counted as OCCTMCP counts them.** `String.count`, extended grapheme
    clusters, matching `SelectionBridgeTools.maxLabelLength`, so a label within OCCTMCP's bound is
    never cut. A longer one keeps its first 79 characters, less any blank ones at the end, plus
    `…`, so the reader can see it was cut. A grapheme cluster (a ZWJ emoji, a skin-tone modifier,
    a flag) is kept whole or dropped whole, and a Prepend character left last (U+0600 before a
    tab, say) is dropped too, since the `…` would join it. The ellipsis marks that the label was
    over the bound, not that visible text was lost: a visible label padded past 80 with spaces
    comes back as the label plus `…`. A cut that leaves nothing visible in front of the `…` (the
    first 79 characters all blank, say) drops the label instead, as a blank one is dropped, so a
    host falls back to its own caption rather than showing an ellipsis alone.
  - **At most 4096 UTF-8 bytes, `…` included.** The character bound alone does not bound a
    label's size: one character can carry any number of combining marks, and OCCTMCP's
    `String.count` takes it as one. The host therefore also keeps only the whole characters that
    fit in 4096 bytes with the `…` after them. No label of ordinary characters within 80 comes
    near it (80 of the longest emoji ZWJ sequences are about 2,800 bytes), so a label OCCTMCP
    accepts is cut by bytes only when it was built to be large. A character too large to fit is
    dropped whole, never split between its scalars, and one too large to fit at the start of the
    label leaves nothing visible, so the label is dropped. OCCTMCP has no byte bound; this one is
    the host's, set where the state is held.
  - **Cut, not refused.** The label is a caption on the marker, not the request's substance:
    refusing the request would throw away a marker that resolved, over its caption. A blank label
    is dropped rather than refused for the same reason, and `setAgentAttention` has no error to
    return. The sidecar says what it did in the handled file's `reason` on `applied`, so a client
    learns what happened to its label. It is one of:
    - `label cut from N to M characters`, for a label over 80 characters (M being the length
      held, `…` included);
    - `label cut from N to M bytes`, for a label within 80 characters cut by the byte bound;
    - `label dropped: it has no visible character`, for a blank label;
    - `label dropped: no visible character fits within 80 characters and 4096 bytes`, for a
      label with visible text only after the cut. A client writing requests itself hears about an over-long label as it would from
    OCCTMCP's own check; a dropped blank one it hears about only from the host, since OCCTMCP's
    `.whitespacesAndNewlines` trim lets one through. An absent or empty label carries no reason,
    as before.

#### Drawing-entity picks

```swift
public struct DrawingEntityPick: Sendable, Hashable {
    public var drawing: String
    public var entity: String
    public var entityType: String?
    public init(drawing: String, entity: String, entityType: String? = nil)
}

public internal(set) var drawingSelection: [DrawingEntityPick]
public func setDrawingSelection(_ picks: [DrawingEntityPick])
```

How a host publishes a pick on a 2D drawing entity through the same `selection.json`
(OCCTSwiftInteraction#45). macOS-only, like the sidecar. The entry is
`{ "bodyId": <drawing>, "kind": "drawing-entity", "index": 0, "entity": <entity>, "entityType": <entityType> }`
with no `uid`; see the ADR's "The `drawing-entity` kind".

```swift
viewport.setDrawingSelection([
    DrawingEntityPick(drawing: "6575N383", entity: "2C1", entityType: "DIMENSION")
])
viewport.setDrawingSelection([])  // clear it
```

- **`drawing`** names the drawing case (the folder the host holds the drawing in), not a scene body.
  **`entity`** is SwiftDXF's `Identity.id` as one string (the handle, else section and position, as
  OCCTSwiftIO#57 ships it) and is treated as opaque. **`entityType`** is the DXF record type, advisory.
- `setDrawingSelection` takes the whole current drawing set and replaces the held one (an empty
  array clears it, and adding a pick means passing the current picks too), unlike the model
  selection's `select(_:scheme:)`, which combines. The drawing set and the model set are
  independent: a change to either rewrites
  `selection.json` with both, so a model pick does not drop a drawing pick and a drawing pick does
  not drop a model pick. Clearing one kind is the host's decision: clear it from
  `selectionChanges`, where a write already carries the new model selection, not from a raw
  `interactiveContext.$selection` subscriber, whose write can carry the previous model selection
  for one revision before the change's own write corrects it. `selectionChanges` does not emit for
  a whole-body change, so a host that selects whole bodies clears the drawing pick from its own
  action there.
- Each write bumps `revision` by exactly 1, so an `ifRevision` composed before a drawing pick is
  `superseded` after it. A set equal to the one held (every field equal, in any order) is not
  written at all, so a pane that re-asserts its picks does not churn the revision. A change to
  `entityType` alone is a change: the file carries it.
- A pick with an empty `drawing` or `entity` is dropped, and a repeated (`drawing`, `entity`) pair is
  kept once, the first. The set is held and observable (`drawingSelection`) whether or not the
  sidecar is running, and a held set is included in the startup write of `startSelectionSidecar`.
  If the write fails (an unwritable directory) the held set stays as it was, so `drawingSelection`
  still matches the file and the same call can be retried.
- A drawing pick is a host-side fact: an agent cannot highlight one. A `highlight_requests` payload
  with `kind: "drawing-entity"` is answered in `handled/<id>.json` as `rejected`, with a reason.
- `schemaVersion` stays `1`. A reader that does not know the kind skips the entry and keeps the
  rest (the ADR's additive-change rule).

### Loading with a host graph, and selection change sources

```swift
@discardableResult
public func load(_ shape: Shape, id: String, graph: BRepGraph?, transform: [Double]? = nil) -> String

public var selectionChanges: AnyPublisher<SelectionChange, Never> { get }
```

`load(_:id:graph:transform:)` mints pick uids from `graph`, so they resolve in a host's own graph
(OCCTSwiftInteraction#27). `graph` is ignored when `transform` is non-nil, and `nil` mints one.

`meshDeflection: Double?` (default `nil`) sets the linear deflection `load(_:id:...)` meshes with (file loads are unaffected); larger is
coarser and faster, and it applies to shapes loaded after it is set (OCCTSwiftInteraction#42). A
body keeps the deflection it was loaded at when a cap cuts it or is removed
(OCCTSwiftInteraction#82).

`selectionChanges` emits a `SelectionChange` (`previous`, `current`, `source`) on every change to
`selection`: `source` is `.viewportPick`, `.emptySpaceClick`, `.programmatic`,
`.agentHighlight(requestID:)`, `.bodyRemoved(bodyID:)` or `.bodyRecut(bodyID:)` (a cap recut
remapped the selection on that body onto its new topology, so a pick stored from before names
nothing on it, OCCTSwiftInteraction#77; it is published for every recut body with a selected
face, edge or vertex, even when `previous` and `current` compare equal, #85). Unattributable
changes (area selection, a pick on an AIS-displayed body) report `.programmatic`; a whole-body
change does not emit (OCCTSwiftInteraction#31).

### `CADViewportService.ShapeBounds`

```swift
public struct ShapeBounds: Sendable, Equatable {
    public let minX, minY, minZ: Double
    public let maxX, maxY, maxZ: Double
    public var sizeX: Double { maxX - minX }
    public var sizeY: Double { maxY - minY }
    public var sizeZ: Double { maxZ - minZ }
}
```

Axis-aligned bounds of the loaded shape, returned by the `shapeBounds` property.

```swift
if let b = viewport.shapeBounds {
    print("size:", b.sizeX, b.sizeY, b.sizeZ)
}
```

#### Void bounding boxes

From OCCTSwift 3.0.0 a shape can report *no* bounding box at all (`Shape.bounds` and friends
return `nil` when OCCT's own `Bnd_Box::IsVoid()` says so, instead of the fabricated
`(0,0,0)-(0,0,0)` earlier versions returned, which was indistinguishable from a genuine
zero-size shape at the world origin). Every place this service reads bounds now declines
rather than substituting a default:

| Reader | Behaviour when a shape has no bounding box |
|---|---|
| `focus(on:)` | Skips that entity. No-ops entirely if no listed entity has bounds, leaving the camera where it is. |
| `shapeBounds` | `nil`. |
| `selectionMeasurements` | That face contributes no bounds (it still counts toward `faceCount`/`totalArea`); `bounds` is `nil` if nothing contributed any. |
| Face picking | Resolves to `nil`: a face with no bounding box cannot have produced the rendered triangle that was picked. |
| Capping (`clippingPlanes` with `showCapSurface`) | A split piece with no bounding box is treated as clipped away, not kept. |

Aiming the camera at the world origin for a shape that has no extent is worse than not
reframing at all, which is why none of these fall back to a zero bounds.

---

## `CADViewportView`

```swift
public struct CADViewportView: View
```

SwiftUI wrapper around the Metal viewport, with a selection-info banner (top) and
display-mode + standard-view controls (bottom-trailing, above the view cube when the cube shares
that corner). Bind it to a `CADViewportService`.

### Initializer

```swift
public init(
    bodies: [_ViewportBody],
    controller: _ViewportController,
    selection: [PickedEntity] = [],
    onClearSelection: (() -> Void)? = nil
)
```

- **`bodies`**, the bodies to render; pass `service.bodies`.
- **`controller`**, the viewport controller; pass `service.controller`.
- **`selection`**, the selected entities to show in the banner; pass `service.selection`.
- **`onClearSelection`**, invoked by the banner's close button; wire to `service.clearSelection()`.

The built-in controls set `controller.displayMode` (`.shaded`, `.shadedWithEdges`,
`.wireframe`) and call `controller.goToStandardView(.isometricFrontRight)`.

The controls sit in the bottom-trailing corner, 8 pt from the edges. The viewport's view cube
defaults to that corner as well (`controller.configuration.viewCubePosition == .bottomTrailing`),
so while the cube is shown there the controls are lifted 108 pt, onto its top edge, rather than
drawn over it. With the cube in any other corner, or hidden through
`controller.showViewCube = false`, they stay at the 8 pt position, as they do in a viewport under
about 150 pt tall, which has no room to lift them. The rule reads
`controller.configuration.viewCubePosition` and `controller.showViewCube`, so a host that moves
the cube needs no other change.

```swift
CADViewportView(
    bodies: viewport.bodies,
    controller: viewport.controller,
    selection: viewport.selection,
    onClearSelection: { viewport.clearSelection() }
)
```

The banner shows the single entity's description when `selection.count == 1`, or "N
selected" for a larger selection, for a richer multi-selection summary, build your own
UI from `service.selectionMeasurements` alongside `CADViewportView`.

<!-- 3D render TODO: CADViewportView with selection banner and display-mode controls -->

---

## `EscalationCardView`

```swift
public struct EscalationCardView: View
```

Presents an `EscalationRequest`'s question, candidates, and context, and reports how it was
answered via closures, same explicit-values-plus-callbacks style as `CADViewportView` (no
direct binding to `CADViewportService`), so the caller stays in control of how it's
presented (a sheet, a sidebar inspector, a bottom card). Capped to a comfortable phone-width
column (`maxWidth: 360`) rather than separate macOS/iOS view types, usable as a floating
panel on a larger surface too.

### Initializer

```swift
public init(
    request: EscalationRequest,
    selection: [PickedEntity] = [],
    onChoose: ((String) -> Void)? = nil,
    onUseSelection: (() -> Void)? = nil,
    onDefer: (() -> Void)? = nil,
    onReject: ((String?) -> Void)? = nil
)
```

- **`request`**, the escalation to present; pass `service.pendingEscalation` once non-`nil`.
- **`selection`**, pass `service.selection`; the "Use selection" button is disabled when empty.
- **`onChoose`**, invoked with a candidate's `id` when tapped.
- **`onUseSelection`**, invoked when the human answers by picking instead of choosing.
- **`onDefer`** / **`onReject`**, invoked by their respective buttons (`onReject` always
  passes `nil`: pass a specific reason yourself if your UI collects one).

```swift
if let request = viewport.pendingEscalation {
    EscalationCardView(
        request: request,
        selection: viewport.selection,
        onChoose: { viewport.respond(.chose(candidateID: $0)) },
        onUseSelection: { viewport.respondWithCurrentSelection() },
        onDefer: { viewport.respond(.deferred) },
        onReject: { viewport.respond(.rejected(reason: $0)) }
    )
}
```

---

## `PickedEntity`

```swift
public enum PickedEntity: Sendable, Equatable {
    case face(PickedFaceInfo)
    case edge(PickedEdgeInfo)
    case vertex(PickedVertexInfo)

    public var bodyID: String { get }
}
```

A pick result generalised over which kind of sub-shape was hit. `CADViewportService.selection`
is `[PickedEntity]`. Every case's payload shares the same durable-identity shape (`shape`/`uid`,
plus an ephemeral render-path ordinal). `bodyID` reads whichever case's `bodyID` field,
regardless of kind, pass it to `entityID(forBodyID:)` to find which multi-entity load (if
any) owns the picked body.

## `SubShapeAddress`

```swift
public struct SubShapeAddress: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable, CaseIterable { case face, edge, vertex }

    public var bodyID: String
    public var kind: Kind
    public var ordinal: Int

    public init(bodyID: String, kind: Kind, ordinal: Int)
}
```

A face, edge or vertex of a loaded body, named by the body's id (as `PickedEntity.bodyID` reports
it), its kind, and its ordinal in the body's table **as loaded**: `loadedIdentity(ofBody:)`'s
tables, which a cap does not renumber. Taken by `select(_ addresses:scheme:)` and
`pickedEntities(at:)`, which map it onto the body as drawn when they are called; see
[Several at once, and sub-shapes known by address](#several-at-once-and-sub-shapes-known-by-address).
`Kind`'s raw values are the `kind` strings `selection.json` uses. OCCTSwiftInteraction#81.

## `PickedFaceInfo`

```swift
public struct PickedFaceInfo: Sendable, Equatable {
    public let shape: OCCTSwift.Shape        // durable: the picked face's own Shape
    public let uid: BRepGraph.GraphUID?      // durable: minted from the body's BRepGraph, when available
    public let faceIndex: Int                // ephemeral: render-path ordinal, this body's tessellation only
    public let bodyID: String
    public let isHorizontal: Bool
    public let isVertical: Bool
    public let bounds: FaceBounds
    public let zLevel: Float?
    public let area: Double
    public let description: String  // e.g. "Horizontal face at Z=20.0, 50.0x30.0mm"
    public let scalarValue: Double? // this face's value from the body's ScalarField, if any
}
```

Metadata about a face picked in the viewport. `shape` and `uid` are the durable identity
of the pick, captured once at pick time from the picked body's `FaceIdentityTable`.
`faceIndex` is the ephemeral render-path ordinal the pick came from, valid only against
that body's own tessellation. Don't subscript `shape(id:)?.faces()[faceIndex]` to
re-derive the face: once a face is shared between two shells, that non-deduplicating
traversal counts the shared face once per shell, so the same ordinal can silently name a
different face than the one actually picked. Construct a `Face` from `shape` instead.
`scalarValue` is resolved from `setScalarField(_:forBody:)`'s field at pick time, `nil`
unless a field is set on this body. No CAM- or unfold-specific dependencies.

```swift
if case .face(let face)? = viewport.selection.first, viewport.selection.count == 1, let occtFace = Face(face.shape) {
    print("area:", face.area, "horizontal:", face.isHorizontal)
    print("durable handle available:", face.uid != nil)
}
```

## `PickedEdgeInfo`

```swift
public struct PickedEdgeInfo: Sendable, Equatable {
    public let shape: OCCTSwift.Shape
    public let uid: BRepGraph.GraphUID?
    public let edgeIndex: Int                 // ephemeral: render-path ordinal into edgeIndices
    public let bodyID: String
    public let curveType: OCCTSwift.Edge.CurveType
    public let length: Double
    public let startPoint: SIMD3<Double>
    public let endPoint: SIMD3<Double>
    public let description: String  // e.g. "Line edge, 25.0mm"
}
```

Metadata about an edge picked in the viewport. Only produced when `selectionModes`
contains `.edge`, and only for bodies with `edgeIndices` populated. `shape`/`uid` are the
durable identity, captured from the picked body's `EdgeIdentityTable`; construct an
`Edge` from `shape` (`Edge(shape)`) for edge-specific queries beyond `curveType`/
`length`/`startPoint`/`endPoint`.

```swift
if case .edge(let edge)? = viewport.selection.first, viewport.selection.count == 1 {
    print(edge.curveType, edge.length, edge.startPoint, edge.endPoint)
}
```

## `PickedVertexInfo`

```swift
public struct PickedVertexInfo: Sendable, Equatable {
    public let shape: OCCTSwift.Shape
    public let uid: BRepGraph.GraphUID?
    public let vertexIndex: Int               // ephemeral: render-path ordinal into vertexIndices
    public let bodyID: String
    public let position: SIMD3<Double>
    public let description: String  // e.g. "Vertex at (10.0, 5.0, 0.0)mm"
}
```

Metadata about a vertex picked in the viewport. Only produced when `selectionModes`
contains `.vertex`, and only for bodies with `vertices` populated. `shape`/`uid` are the
durable identity, captured from the picked body's `VertexIdentityTable`; `position` is
the world-space location (also available as `shape.vertices().first`, since OCCTSwift
exposes vertices positionally rather than as their own class).

```swift
if case .vertex(let vertex)? = viewport.selection.first, viewport.selection.count == 1 {
    print(vertex.position)
}
```

## `SelectionMeasurements`

```swift
public struct SelectionMeasurements: Sendable, Equatable {
    public let faceCount: Int
    public let edgeCount: Int
    public let vertexCount: Int
    public let totalArea: Double                       // sum of PickedFaceInfo.area
    public let totalLength: Double                     // sum of PickedEdgeInfo.length
    public let bounds: CADViewportService.ShapeBounds?  // combined 3D bounds
}
```

Aggregate measures over `CADViewportService.selection`, returned by
`selectionMeasurements`. `bounds` combines every selected entity's own bounds (a face/edge's
geometric bounds, or a vertex's position as a zero-size bounds). It is `nil` when the
selection is empty, in which case `selectionMeasurements` itself is `nil` too, and also when
no selected entity contributed a bounding box (see
[Void bounding boxes](#void-bounding-boxes)).

Named `SelectionSummary` until OCCTSwiftInteraction#3, when it was renamed to stop colliding
with the unrelated public `OCCTSwiftUXKit.SelectionSummary` (the selection pill's caption and
SF Symbol, which shares no field, no input and no consumer with this). The deprecated
`SelectionSummary` typealias was removed in 2.0.0.

```swift
if let summary = viewport.selectionMeasurements {
    print("\(summary.faceCount) faces, \(summary.edgeCount) edges, \(summary.vertexCount) vertices")
    print("total area:", summary.totalArea, "total length:", summary.totalLength)
    if let b = summary.bounds { print("size:", b.sizeX, b.sizeY, b.sizeZ) }
}
```

## `ScalarField`

```swift
public struct ScalarField: Sendable {
    public enum Domain: Sendable, Equatable { case perFace, perTriangle }
    public let domain: Domain
    public let values: [Double]              // indexed by face ordinal (.perFace) or triangle (.perTriangle)
    public let range: ClosedRange<Double>?   // nil auto-ranges to values' own min/max
    public let colorMap: ColorMap
    public let label: String
    public let unit: String?

    public var effectiveRange: ClosedRange<Double>? { get }  // range, or the auto-ranged min/max
}
```

A scalar value per face or per triangle, set via `CADViewportService.setScalarField(_:forBody:)`.
`.perFace` indexes `values` the same way `PickedFaceInfo.faceIndex` does; `.perTriangle`
indexes directly by triangle, for a value that varies within a face. A `.nan` entry (or a
missing index) leaves that triangle unpainted rather than a wrong color.

```swift
let field = ScalarField(
    domain: .perFace,
    values: perFaceDeviationMM,
    range: -2.0...2.0,
    colorMap: .diverging(center: 0),
    label: "deviation",
    unit: "mm"
)
```

## `ColorMap`

```swift
public enum ColorMap: Sendable, Equatable {
    case viridis, magma, turbo
    case diverging(center: Double)
    case threshold(levels: [Double])
    case custom([(Double, SIMD4<Float>)])

    public func color(for value: Double, in range: ClosedRange<Double>) -> SIMD4<Float>
}
```

- **`.viridis`/`.magma`/`.turbo`**, sequential ramps (dark→light), for an unsigned
  magnitude (curvature, thickness, confidence). Approximate reproductions of the published
  matplotlib/Google colormaps of the same name (anchor-color interpolation for
  viridis/magma; Google's published polynomial fit for turbo), close enough for review
  purposes, not colorimetrically exact.
- **`.diverging(center:)`**, a two-sided blue→white→red ramp about `center`, scaled by the
  larger of `range`'s distance to `center` on either side. Use for signed deviation:
  material outside the source and material missing from it are different failures, and a
  one-ended ramp hides which is which.
- **`.threshold(levels:)`**, discrete bands: `levels` are the ascending boundaries between
  them (e.g. `[0.5, 1.0]` → 3 bands). Colors cycle through a small built-in
  pass(green)/warn(yellow)/caution(orange)/fail(red)/purple palette, repeating if there are
  more bands than colors.
- **`.custom(stops:)`**, explicit `(value, color)` stops (raw values, not normalized 0–1),
  linearly interpolated between the two bracketing stops; clamped to the nearest stop's
  color outside their span.

`color(for:in:)` is what `setScalarField`/`scalarFieldLegend` call internally, call it
yourself to preview a color map without setting a field.

## `ScalarFieldLegend`

```swift
public struct ScalarFieldLegend: Sendable, Equatable {
    public let label: String
    public let unit: String?
    public let range: ClosedRange<Double>
    public let stops: [LegendStop]  // 9 evenly-spaced (value, color) samples across range
}
```

Everything a UI needs to render a scalar field's legend, a color bar with real tick
labels, not a decorative gradient. Returned by `CADViewportService.scalarFieldLegend`.

```swift
if let legend = viewport.scalarFieldLegend {
    Text("\(legend.label)\(legend.unit.map { " (\($0))" } ?? "")")
    ForEach(legend.stops, id: \.value) { stop in
        // render a swatch for stop.color, labeled stop.value
    }
}
```

## `LegendStop`

```swift
public struct LegendStop: Sendable, Equatable {
    public let value: Double
    public let color: SIMD4<Float>
}
```

One labeled point on a `ScalarFieldLegend`.

## `ComparisonView`

```swift
public struct ComparisonView: Sendable, Equatable {
    public let referenceID: String        // typically the source mesh
    public let candidateID: String        // typically the reconstructed solid
    public let mode: ComparisonMode
}
```

A comparison between two already-loaded entities, set via `CADViewportService.setComparison(_:)`.

## `ComparisonMode`

```swift
public enum ComparisonMode: Sendable, Equatable {
    case overlay(referenceOpacity: Double)
    case deviation
    case sideBySide
    case wipe(axis: ComparisonAxis, position: Double)
}
```

See the [Comparison](#comparison) section above for what each case does.

## `ComparisonAxis`

```swift
public enum ComparisonAxis: Sendable, Equatable, CaseIterable {
    case x, y, z
}
```

Axis a `.wipe` comparison splits along. Called `Axis` until
[#60](https://github.com/SecondMouseAU/OCCTSwiftInteraction/issues/60): `OCCTSwiftAIS` also
declares a top-level `Axis` (its scene-object class), so a file importing both modules could not
write a bare `Axis`. A call site written `.wipe(axis: .x, position: 0)` is unaffected; only code
that names the type changes. It is separate from `OCCTSwiftAIS.ManipulatorWidget.Axis`, a widget
type for an unrelated concept.

## `ClippingPlane`

```swift
public struct ClippingPlane: Sendable, Identifiable, Equatable {
    public let id: String
    public var origin: SIMD3<Double>
    public var normal: SIMD3<Double>
    public var isEnabled: Bool
    public var showCapSurface: Bool
}
```

A clipping/section plane, set via `CADViewportService.clippingPlanes`/
`addClippingPlane(origin:normal:showCapSurface:)`. Geometry on the side the normal points
away from is hidden. See the [Clipping](#clipping) section above for what
`showCapSurface` does and its cost.

## `EscalationRequest`

```swift
public struct EscalationRequest: Sendable, Identifiable, Equatable {
    public let id: String
    public let entities: [PickedEntity]
    public let question: String
    public let candidates: [EscalationCandidate]
    public let context: [String: String]?
}
```

A bounded question about specific geometry, presented via
`CADViewportService.present(_:)`. `entities` is what the question is about, highlighted
when presented. `candidates` may be empty when the only sensible answer is "pick the right
geometry yourself." `context` is free-form supporting data (measurements, gate output) for
display alongside the question.

## `EscalationCandidate`

```swift
public struct EscalationCandidate: Sendable, Identifiable, Equatable {
    public let id: String
    public let label: String
    public let detail: String?
    public let previewBodyID: String?
}
```

One candidate answer. `previewBodyID` is the id of an already-loaded/staged `_ViewportBody`
(a model body, or one staged via `setOverlay(id:bodies:)`) to show while this candidate is
being considered, `nil` if this candidate has no preview geometry of its own.

## `EscalationResponse`

```swift
public enum EscalationResponse: Sendable, Equatable {
    case chose(candidateID: String)
    case picked([PickedEntity])
    case deferred
    case rejected(reason: String?)
}
```

How an `EscalationRequest` was answered. `.chose` names one of the request's `candidates`
by id; `.picked` is the human answering by selecting geometry instead; `.deferred` and
`.rejected` are distinguishable non-answers, deferring means "ask me again later,"
rejecting means "the question itself doesn't apply."

## `FaceBounds`

```swift
public struct FaceBounds: Sendable, Equatable, Codable {
    public let minX, maxX, minY, maxY: Float
    public var width: Float  { maxX - minX }
    public var height: Float { maxY - minY }
}
```

XY bounds of a picked face in world coordinates (millimetres).

```swift
if case .face(let face)? = viewport.selection.first, viewport.selection.count == 1 {
    print(face.bounds.width, face.bounds.height)
}
```

---

## `CADViewportError`

```swift
public enum CADViewportError: Error, LocalizedError {
    case unsupportedFormat(String)       // "Unsupported file format: .<ext>"
    case emptyFile                       // "File contains no geometry"
    case loadFailed(String)              // "Load failed: <msg>"
    case sidecarHostAlreadyRunning       // startSelectionSidecar: another process holds host.lock
}
```

Thrown by the import methods. Conforms to `LocalizedError`, so `errorDescription`
yields a user-facing message.

```swift
do {
    try await viewport.loadFile(from: url, id: "model")
} catch let error as CADViewportError {
    print(error.errorDescription ?? "load failed")
}
```
