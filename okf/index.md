---
type: repo
title: OCCTSwiftInteraction
resource: https://github.com/SecondMouseAU/OCCTSwiftInteraction
tags: [cad, occt, bridge, viewport, selection, picking, identity, swift, kernel]
description: Identity, selection and the assembled CAD viewport service. One package vending three targets (OCCTSwiftTools, OCCTSwiftAIS, OCCTSwiftCADKit), merged from three repositories so the layers version and release together.
timestamp: 2026-11-25
---

# OCCTSwiftInteraction

> Everything between raw geometry and a user pointing at it. Turns OCCTSwift geometry into
> renderable `ViewportBody` instances with GPU pick metadata, gives a picked ordinal a durable
> topological identity, holds the selection state built on top of that, and assembles the whole
> thing into a SwiftUI CAD viewport service.

## Role in the ecosystem

- **Cluster:** kernel
- **Depends on:**
  [OCCTSwift](https://github.com/SecondMouseAU/OCCTSwift) (B-Rep kernel),
  [OCCTSwiftViewport](https://github.com/SecondMouseAU/OCCTSwiftViewport) (Metal renderer and
  `ViewportBody`, >= v1.2.0), and
  [OCCTSwiftIO](https://github.com/SecondMouseAU/OCCTSwiftIO) (headless file I/O). Stable 3.0.0
  declares OCCTSwift >= v4.0.0 and `main` >= v4.0.1 (the kernel downloads of earlier releases were
  deleted, SecondMouseAU/OCCTSwift#3577), both with OCCTSwiftIO >= v2.0.0; the 2.0.0 line takes OCCTSwift
  >= v3.0.0 and OCCTSwiftIO >= v1.8.0. `Package.swift` has the requirements.
- **Feeds:** OCCTSwiftUX, OCCTMCP, OCCTSwiftScripts, OCCTParts, PadCAM, OCCTDesignLoop, OCCTStudio.
- The two kernels below stay decoupled because the bridge lives here: OCCTSwiftViewport carries no
  OCCT dependency at all.

## Three targets, one package

This repository is the merge of three former ones (ecosystem#42). The module boundaries survive as
SwiftPM targets, so the layering is still compiler-enforced; what went away is three version lines
that only ever moved together, three release cuts in strict order, and three CI setups.

| Target | Owns | UI framework |
|---|---|---|
| [OCCTSwiftTools](components/OCCTSwiftTools.md) | Shape to ViewportBody conversion, CAD file loading, and the `Face`/`Edge`/`VertexIdentityTable`s that mint durable topological identity | **none, and must stay that way** |
| [OCCTSwiftAIS](components/OCCTSwiftAIS.md) | Selection state, modes, schemes, filters, area selection, manipulator widgets, dimension annotations. Modeled on OCCT's own `AIS_*` | SwiftUI |
| [OCCTSwiftCADKit](components/OCCTSwiftCADKit.md) | The assembled CAD viewport service: import, picking, clipping, camera framing | SwiftUI |

`OCCTSwiftTools` having no UI import is load-bearing rather than incidental. Headless consumers take
that product alone, and SwiftPM compiles only the targets reachable from the products a consumer
names, so a UI import there would cost every headless build.

## Components

See [`components/`](components/index.md) for the three per-target bundles.

## References

See [`references/`](references/index.md).

## Notes

- Per-target specs: [OCCTSwiftTools](../docs/spec/OCCTSwiftTools.md),
  [OCCTSwiftAIS](../docs/spec/OCCTSwiftAIS.md). OCCTSwiftCADKit has no spec.
- Migration from the three old packages: [docs/MIGRATION.md](../docs/MIGRATION.md).
- Platforms are **macOS 15+ and iOS 18+, and only those two**: the floor is the higher of
  OCCTSwift's and OCCTSwiftViewport's, and the set is what the kernel actually ships.
  `OCCT.xcframework` carries exactly three slices (`ios-arm64`, `ios-arm64-simulator`,
  `macos-arm64`), so nothing links on visionOS or tvOS. The manifest inherited a `visionOS`/`tvOS`
  claim from the pre-merge Tools and AIS manifests, where it was never true either; dropped in
  2.0.0-rc1, root cause filed as
  [OCCTSwift#978](https://github.com/SecondMouseAU/OCCTSwift/issues/978).
- Versions: `0.1.0` and `0.2.0`, then a stable line starting at `2.0.0` rather than `1.0.0`
  ([#13](https://github.com/SecondMouseAU/OCCTSwiftInteraction/issues/13)), because the pre-merge
  repositories had already used the `v1.x` numbers. The repo's `CLAUDE.md` has the rules for those
  inherited version numbers and tags. `2.0.0` is the current stable release; `3.0.0` is in beta, a
  major because OCCTSwift 4.0.0 changed the GD&T types `CADLoadResult` exposes (OCCTSwift#996).
  The picking consolidation (ecosystem#43) that once gated `1.0.0` is complete. The three old
  version lines do not continue here.
- LGPL-2.1, matching OCCT.

## Settled, so do not re-decide it

The picking consolidation (ecosystem#43) is **complete across all six phases**, and every collision
it enumerated has been resolved. Each of these is an answer someone worked for, not a default:

- **Pick resolution has exactly one implementation**
  ([#2](https://github.com/SecondMouseAU/OCCTSwiftInteraction/issues/2), phase 2).
  `OCCTSwiftTools.SubShapePickResolver` is the only place a render-path ordinal becomes a
  `SubShapeRef`. `OCCTSwiftAIS.InteractiveContext.resolve*SubShape` are thin wrappers over it that
  add selection-mode gating and the whole-body fallback, and nothing else. That fallback stays in
  AIS deliberately: "the pick names the object rather than one of its faces" is a selection
  decision, not an identity one, and OCCT draws the same line at
  `SelectMgr_EntityOwner::ComesFromDecomposition()`. Read ecosystem#43 before writing anything that
  maps a `PickResult` to topology.
- **Selection state lives in `OCCTSwiftAIS`, and `OCCTSwiftCADKit` is a façade over it**
  ([#3](https://github.com/SecondMouseAU/OCCTSwiftInteraction/issues/3), phase 3). CADKit's
  `select`/`clearSelection` delegate to `interactiveContext` and add only viewport-side concerns:
  the enrichment cache, highlight bodies and the rebuild. `remove`/`removeAll` share the verb but
  act on CADKit's own entity and body model, which AIS has no equivalent of. There is no longer a
  second selection system.
- **Face identity is OCCT's `IsSame` semantics**, so `faces()` (deduplicated) is the enumeration
  behind `FaceIdentityTable`, and a face shared between two shells is one identity
  ([#1](https://github.com/SecondMouseAU/OCCTSwiftInteraction/issues/1), phase 0). Encode it.
- **The rest of the fleet is consolidated too**: `OCCTSwiftUX.ShapeEnricher` is an adapter over the
  Tools resolver (OCCTSwiftUX#29, phase 4), `OCCTMCP.SelectionRegistry` is re-keyed on `GraphUID`
  (OCCTMCP#182, phase 5), and `OCCTSwiftViewport.PickResultFilter` is renamed away from the
  `SelectionFilter` collision (OCCTSwiftViewport#111, phase 1). Four implementations became one.
- **A bare `Axis` means `OCCTSwiftAIS.Axis`**
  ([#60](https://github.com/SecondMouseAU/OCCTSwiftInteraction/issues/60)). AIS's top-level `Axis`
  is the scene object after OCCT's `AIS_Axis`. CADKit's `.wipe` axis was also a top-level `Axis`,
  which made a bare `Axis` ambiguous in any file importing both modules, so it was renamed
  `ComparisonAxis` in the 3.0.0 betas, with no same-named alias (a deprecated top-level alias
  brings the ambiguity back). `ManipulatorWidget.Axis` is nested and never collided. `AxisNameCollisionTests`
  fails to compile if CADKit gains a top-level `Axis` again.

## Known open work

Tracked as [issues](https://github.com/SecondMouseAU/OCCTSwiftInteraction/issues), not here.

## Policies

- [Query `context` first for OCCT / OCCTSwift docs](policies/context-first.md)
- [Documentation updates are mandatory](policies/docs-current.md)
- [No em-dashes, banned words in prose](policies/writing-style.md)
- [Search before building](policies/search-before-building.md)
- [Code structure](policies/code-structure.md)
- [Issue labels and project-board tracking](policies/issue-tracking.md)
- [Code style](policies/code-style.md)
