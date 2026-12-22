# Migrating from OCCTSwiftTools, OCCTSwiftAIS and OCCTSwiftCADKit

This package replaces three repositories. Moving to it is a manifest change, and for code that uses
the API the merged package changed after the last pre-merge releases (2.0.0 removed deprecated
`OCCTSwiftCADKit` API, for one), a source change too. See
[Source changes since the old packages](#source-changes-since-the-old-packages).

## Your `import` lines do not change

The module names are deliberately unchanged. `import OCCTSwiftTools`, `import OCCTSwiftAIS` and
`import OCCTSwiftCADKit` all still work, because each is still its own SwiftPM target. Only the
package that vends them moved. There is one exception from 3.0.0, below.

## Moving to 3.0.0: name the moved selection types in `OCCTSwiftTools`

`InteractiveObject`, `SubShapeRef` and `SubShape` moved from `OCCTSwiftAIS` down to
`OCCTSwiftTools` in [#2](https://github.com/SecondMouseAU/OCCTSwiftInteraction/issues/2).
`OCCTSwiftAIS` kept typealiases for them through 2.x, deprecated in 2.0.0, and 3.0.0 removes them
([#61](https://github.com/SecondMouseAU/OCCTSwiftInteraction/issues/61)). A file that spells one of
the three names while importing only `OCCTSwiftAIS` stops compiling, with `cannot find type
'SubShape' in scope` where the name is a type, or `cannot find 'SubShapeRef' in scope` where it is
called as an initialiser. The fix is one line:

```swift
import OCCTSwiftAIS
import OCCTSwiftTools   // InteractiveObject, SubShapeRef, SubShape
```

Nothing else changes, because each alias denoted the identical type. If the target does not
already list the `OCCTSwiftTools` product among its dependencies, add it there too. A file that
only handles these values through `OCCTSwiftAIS` API without spelling a name (`ais.display(_:)`,
`ais.selection`, `.face(object, ref: ref)`) needs no change. 2.x already flagged every affected
line with a deprecation warning.

## What to change

Replace up to three dependency entries with one:

```swift
// before
occtDep("OCCTSwiftTools", from: "1.6.4"),
occtDep("OCCTSwiftAIS",   from: "1.3.2"),
occtDep("OCCTSwiftCADKit", from: "1.1.2"),

// after
occtDep("OCCTSwiftInteraction", from: "3.2.2"),
```

Then update the `package:` label on each product you use. The product names are unchanged; only the
package they come from moved:

```swift
// before
.product(name: "OCCTSwiftTools", package: "OCCTSwiftTools"),
.product(name: "OCCTSwiftAIS",   package: "OCCTSwiftAIS"),

// after
.product(name: "OCCTSwiftTools", package: "OCCTSwiftInteraction"),
.product(name: "OCCTSwiftAIS",   package: "OCCTSwiftInteraction"),
```

The shared `occtDep` helper now resolves every package from its published URL, never from a
`../<name>` sibling checkout (ecosystem#51), so a local checkout at `../OCCTSwiftInteraction` is
not picked up.

## Source changes since the old packages

The old version lines ended at `OCCTSwiftTools` 1.6.4, `OCCTSwiftAIS` 1.3.2 and `OCCTSwiftCADKit`
1.1.2. Moving from those to 3.2.2 crosses these changes, each recorded in its target's changelog:

- **`OCCTSwiftCADKit`: deprecated API removed in 2.0.0.** `loadedShape`, `selected`,
  `selectedFace`, `selectionSummary`, the `SelectionSummary` type name (now
  `SelectionMeasurements`), the single-shape loaders `loadShape(_:id:)`,
  `loadFile(from:progress:)` and `loadFromData(_:filename:progress:)`, and the `CADViewportView`
  initialisers taking `selected:` or `selectedFace:`. The 2.0.0 "Removed" table in the
  [CADKit changelog](CHANGELOG-OCCTSwiftCADKit.md) names each replacement. The `id`-taking loaders
  that replace the single-shape ones do not auto-focus, so call `focus(on:)`.
- **`OCCTSwiftCADKit`: one shared selection**
  ([#3](https://github.com/SecondMouseAU/OCCTSwiftInteraction/issues/3)). `selection` is ordered
  by (body id, kind, ordinal) rather than by pick order, `selectionModes` is the interactive
  context's own mode set (initialised to `[.face]`), and assigning it clears the selection. The
  same changelog's "What breaks" list under 2.0.0 has the rest.
- **`OCCTSwiftTools`: `FaceIdentityTable.shapes` and `EdgeIdentityTable.shapes` are `[Shape?]`**
  ([#9](https://github.com/SecondMouseAU/OCCTSwiftInteraction/issues/9)), so reading an element
  needs unwrapping. See 2.0.0-rc1 in the [Tools changelog](CHANGELOG-OCCTSwiftTools.md).
- **Platforms are iOS and macOS only** (2.0.0-rc1). A consumer that also declares visionOS is told
  so at resolution time; before, the build failed at link time.
- **3.0.0 requires OCCTSwift 4**, and `CADLoadResult.dimensions`, `.geomTolerances` and `.datums`
  take its `Document.Dimension`, `Document.GeomTolerance` and `Document.Datum` types
  ([OCCTSwift#996](https://github.com/SecondMouseAU/OCCTSwift/issues/996)).
- **`OCCTSwiftAIS`: the `InteractiveObject`, `SubShapeRef` and `SubShape` aliases are removed**
  (3.0.0). See [Moving to 3.0.0](#moving-to-300-name-the-moved-selection-types-in-occtswifttools).
- **`OCCTSwiftCADKit`: `Axis` is renamed `ComparisonAxis`** (3.0.0,
  [#60](https://github.com/SecondMouseAU/OCCTSwiftInteraction/issues/60)).
- **`OCCTSwiftCADKit`: `SelectionChangeSource` has a new case, `bodyRecut(bodyID:)`** (3.0.0,
  [#77](https://github.com/SecondMouseAU/OCCTSwiftInteraction/issues/77)), so a `switch` over it
  with no `default` needs the case.

## You still only compile what you name

Depending on this package does not pull SwiftUI into a headless build. SwiftPM compiles only the
targets reachable from the products you actually name, so a CLI or server taking
`.product(name: "OCCTSwiftTools", package: "OCCTSwiftInteraction")` builds the `OCCTSwiftTools`
target alone. That target imports no UI framework at all, the same as before the merge.

This is the property that made the merge safe, and it is worth not breaking: if you add a UI
dependency to the `OCCTSwiftTools` target, every headless consumer pays for it.

## Versioning

The merged package released `0.1.0` and `0.2.0`, then started its stable line at `2.0.0` rather
than `1.0.0`, above the `v1.x` versions the old repositories had already used
([#13](https://github.com/SecondMouseAU/OCCTSwiftInteraction/issues/13)). The three old version
lines (`OCCTSwiftTools` 1.6.4, `OCCTSwiftAIS` 1.3.2, `OCCTSwiftCADKit` 1.1.2) do not continue here;
continuing any one of them would have silently absorbed the other two histories under the wrong
line.

The old repositories are not deleted (OCCTSwiftCADKit is archived; OCCTSwiftTools and OCCTSwiftAIS
are not). Their tags remain resolvable, so an unmigrated consumer keeps building until it chooses
to move.

## Who needs to do this, and in what order

**These are not independent manifest edits.** SwiftPM enforces target-name uniqueness across the entire transitive package graph, before pruning by which products a consumer uses, so a graph containing both this package and any package still pinning the old `OCCTSwiftTools` / `OCCTSwiftAIS` / `OCCTSwiftCADKit` fails outright:

```
error: multiple packages ('occtswiftais', 'occtswiftinteraction') declare targets with a
conflicting name: 'OCCTSwiftAIS'; target names need to be unique across the package graph
```

**It is a build-graph error, not a resolution error**, which matters for how you check it. Measured on OCCTParts with Scripts pinned to 1.6.2:

```
swift package resolve  ->  SUCCEEDS, pulls OCCTSwiftTools 1.6.4 and OCCTSwiftAIS 1.3.2
swift build            ->  error: multiple packages declare targets with a
                           conflicting name: 'OCCTSwiftTools'
```

Version solving is perfectly happy; the uniqueness check runs when the build graph is assembled. So **a green `swift package resolve` proves nothing about this conflict**, and any verification that stops at resolve is a false pass. Build, and build the test targets too.

It fires even when the consumer never reaches the offending target. **A repo can migrate only once every package in its transitive graph has.**

| Wave | Repo | Uses | Behind |
|---|---|---|---|
| 1 | **OCCTSwiftScripts** | Tools, AIS | nothing. **This is the gate**, four consumers sit behind it |
| 1 | **OCCTSwiftUX** | Tools, AIS | nothing. OCCTStudio sits behind it |
| 1 | PadCAM | Tools, AIS, CADKit | nothing |
| 1 | Unfolder | CADKit | nothing |
| 2 | OCCTMCP | Tools, AIS | OCCTSwiftScripts |
| 2 | OCCTParts | Tools | OCCTSwiftScripts |
| 2 | a private repository | Tools | OCCTSwiftScripts |
| 3 | OCCTStudio | Tools, AIS | OCCTSwiftUX |

`OCCTSwiftPartsAgent` does **not** pin the old packages directly. It reaches them only through `gsdali/OCCTSwiftScripts` at `0.8.1`, a pre-org URL, so it is the stale-pin problem rather than this migration. `Unfolder` is in the same family and still pins pre-org URLs for its other dependencies; it needs modernising alongside rather than as part of this.

**Partial migration is not a safe intermediate state** for anything depending on a repo that has not yet moved. Plan for the whole set, not one repo at a time.
