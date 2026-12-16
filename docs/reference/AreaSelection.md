---
title: Area Selection
parent: API Reference
---

# Area Selection

Rectangle and lasso (freeform polygon) area selection, plus the SwiftUI drag-gesture integration.

## Topics

- [AreaSelectionMode](#areaselectionmode) · [SelectionScheme](#selectionscheme) · [InteractiveContext.selectRectangle(from:to:mode:scheme:viewportSize:)](#interactivecontextselectrectanglefromtomodeschemeviewportsize) · [InteractiveContext.selectPolygon(_:mode:scheme:viewportSize:)](#interactivecontextselectpolygon_modeschemeviewportsize) · [AreaSelectionTool](#areaselectiontool) · [AreaSelectionController](#areaselectioncontroller) · [attachAreaSelection(_:)](#attachareaselection_) · [The drag on macOS](#the-drag-on-macos)

---

## AreaSelectionMode

How a rectangle/lasso selection decides whether a candidate sub-shape counts as "inside" the region.

```swift
public enum AreaSelectionMode: Sendable {
    case enclosed
    case intersecting
}
```

- **`.enclosed`:** every one of the candidate's representative screen-space points must fall inside
  the region.
- **`.intersecting`:** at least one does.

Both are tested against each candidate's own **vertices**, projected to screen space via
`ProjectionUtility.worldToScreen(point:vpMatrix:viewportSize:)` — not a GPU pixel scan (OCCTSwiftViewport
has no batch/region pick API; see [OCCTSwiftViewport#90](https://github.com/SecondMouseAU/OCCTSwiftViewport/issues/90)).
This means: no occlusion handling (a hidden sub-shape can still match), and a region entirely inside a
large face's interior — touching none of its vertices — won't register as `.intersecting`.

---

## SelectionScheme

How the matched set combines with the existing `Selection`. Mirrors OCCT's `AIS_SelectionScheme`.

```swift
public enum SelectionScheme: Sendable {
    case replace
    case add
    case remove
    case xor
}
```

- **`.replace`:** the matched set becomes the new selection.
- **`.add`:** union with the current selection.
- **`.remove`:** subtract the matched set from the current selection.
- **`.xor`:** toggle — matched sub-shapes already selected are deselected, and vice versa.

---

## InteractiveContext.selectRectangle(from:to:mode:scheme:viewportSize:)

```swift
public func selectRectangle(
    from: CGPoint,
    to: CGPoint,
    mode: AreaSelectionMode = .enclosed,
    scheme: SelectionScheme = .replace,
    viewportSize: CGSize
)
```

- **Parameters:** `from`/`to` — the two opposite corners of the rectangle, in the gesture-receiving
  view's local coordinates (top-left origin, Y-down — the same convention a SwiftUI `DragGesture`'s
  `location` uses); `viewportSize` — that view's current size, for NDC → screen conversion.
- Honours `selectionMode` (only kinds present there are enumerated as candidates) and every installed
  `filters` entry (a candidate a filter rejects doesn't match), exactly like a point pick.
- Skips objects whose `PresentationStyle.visible` is `false`.
- A `.body` candidate is tested against its bounding-box corners, so an object whose `Shape.bounds`
  is nil (no bounding box) is not a body candidate at all, the same way a sub-shape kind with no
  identity table is skipped. It is never treated as a zero-size box at the world origin, which would
  otherwise match any region drawn over the origin.
- **Example:**

```swift
ais.selectRectangle(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300),
                    mode: .enclosed, viewportSize: CGSize(width: 800, height: 600))
```

---

## InteractiveContext.selectPolygon(_:mode:scheme:viewportSize:)

```swift
public func selectPolygon(
    _ points: [CGPoint],
    mode: AreaSelectionMode = .enclosed,
    scheme: SelectionScheme = .replace,
    viewportSize: CGSize
)
```

- **Parameters:** `points` — the lasso path, implicitly closed (fewer than 3 points is a no-op).
  Same coordinate convention and gating as `selectRectangle`.
- **Example:**

```swift
ais.selectPolygon(dragPoints, mode: .intersecting, viewportSize: viewportSize)
```

---

## AreaSelectionTool

Which interaction a drag gesture performs once `.attachAreaSelection(_:)` is installed.

```swift
public enum AreaSelectionTool: Sendable, Equatable {
    case navigate
    case rectangle
    case lasso
}
```

- **`.navigate`** (the default): the drag passes straight through to camera orbit — attaching the
  modifier changes nothing until the app explicitly switches tools. There's no hit-test to arbitrate a
  drag's intent the way `ManipulatorWidget` does for gizmo handles, so tool selection is an explicit,
  app-driven toggle (a "select tool" button), not a modifier key.
- **`.rectangle`** / **`.lasso`**: the drag draws a rubber-band/lasso overlay and, on release, calls
  `selectRectangle`/`selectPolygon`.

---

## AreaSelectionController

Drag-gesture state for area selection. Bind one to a viewport view via `.attachAreaSelection(_:)`.

```swift
@MainActor
public final class AreaSelectionController: ObservableObject {
    public let context: InteractiveContext
    public var tool: AreaSelectionTool      // default .navigate
    public var mode: AreaSelectionMode      // default .enclosed
    public var scheme: SelectionScheme      // default .replace

    public init(context: InteractiveContext)
}
```

- **Example:**

```swift
let controller = AreaSelectionController(context: ais)
controller.tool = .rectangle
```

---

## attachAreaSelection(_:)

```swift
public extension View {
    func attachAreaSelection(_ controller: AreaSelectionController) -> some View
}
```

Wraps a viewport view with drag handling for the current tool, plus a live rubber-band (rectangle)
or lasso outline drawn as a plain SwiftUI overlay (OCCTSwiftViewport's `MetalViewportView` has no
content-injection point of its own, so the overlay is composited from outside it). On iOS the drag is
a `.highPriorityGesture(DragGesture)`; on macOS it is taken from AppKit's mouse events, as
[below](#the-drag-on-macos).

- **Example:**

```swift
MetalViewportView(controller: ais.viewport, bodies: $ais.bodies)
    .attachAreaSelection(controller)
```

---

## The drag on macOS

`MetalViewportView` orbits from AppKit's mouse events
([OCCTSwiftViewport#127](https://github.com/SecondMouseAU/OCCTSwiftViewport/issues/127)), which the
priority of a SwiftUI gesture does not reach: under a `.highPriorityGesture(DragGesture)` the camera
still orbited, and a rectangle was applied to a view that had turned beneath it
([OCCTSwiftInteraction#102](https://github.com/SecondMouseAU/OCCTSwiftInteraction/issues/102)). So on
macOS `.attachAreaSelection(_:)` and
[`.attachManipulator(_:)`](Manipulators.md#attachmanipulator_-swiftui) take their drag from those
mouse events, through one local event monitor, and keep it from the window:

- A press is claimed only if AppKit hands it to a viewport's Metal view, so the navigation cube, and
  a control laid over the viewport, keep their own drags. Nothing is claimed on a disabled viewport,
  under a sheet or another window's modal session, or with a click that only makes its window key.
- Apply the modifier to the viewport itself. It claims drags on that viewport only, not on another
  one inset or stacked over it.
- Area selection claims a press whenever the tool is not `.navigate`; a manipulator claims one on a
  handle. With both on one view, a handle wins.
- The viewport still gets the press, and the release of one that travelled under 3 points, so a
  click picks as it does without the modifier. It gets nothing else of a claimed drag.
- While a select tool is on, every left drag on the viewport selects, whatever modifier keys are
  held. Scroll, pinch and rotate still reach the viewport.

With OCCTSwiftViewport 1.3.8 and earlier the viewport picks as the button goes down
([OCCTSwiftViewport#313](https://github.com/SecondMouseAU/OCCTSwiftViewport/issues/313)), so a drag
that starts on something selectable first replaces the selection with it, and `.add`, `.remove` and
`.xor` then work on that one pick. `.replace`, the default, is unaffected.
