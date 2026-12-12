import Combine
import Foundation
import OCCTSwift
import OCCTSwiftAIS
import OCCTSwiftViewport
import Testing
import simd

@testable import OCCTSwiftCADKit

/// A viewport pick that adds to or toggles the selection, and one resolved without selecting
/// (OCCTSwiftInteraction#91).
@Suite("A viewport pick with a scheme")
@MainActor
struct PickSchemeTests {

    private struct Fixture {
        let service: CADViewportService
        /// Picks on two different faces of the box.
        let first: PickResult
        let second: PickResult
    }

    /// Mirrors the renderer's bit-packing: `objectIndex | (primitiveID << 16) | (kind << 30)`.
    private func pick(_ primitive: Int, _ kind: PrimitiveKind, on bodyID: String = "box") throws
        -> PickResult
    {
        let raw = (UInt32(primitive & 0x3FFF) << 16) | (UInt32(kind.rawValue) << 30)
        return try #require(PickResult(rawValue: raw, indexMap: [0: bodyID]))
    }

    private func fixture() throws -> Fixture {
        let box = try #require(Shape.box(width: 10, height: 8, depth: 6))
        let service = CADViewportService()
        service.selectionModes = [.face, .edge, .vertex]
        service.load(box, id: "box")
        let first = try pick(0, .face)
        let firstFace = try #require(service.pickedEntity(for: first))
        var second: PickResult?
        for triangle in 1..<12 where second == nil {
            let candidate = try pick(triangle, .face)
            if service.pickedEntity(for: candidate) != firstFace { second = candidate }
        }
        return Fixture(service: service, first: first, second: try #require(second))
    }

    private func entity(_ result: PickResult, in fixture: Fixture) throws -> PickedEntity {
        try #require(fixture.service.pickedEntity(for: result))
    }

    @Test("pickedEntity names what was picked, of each kind, and selects nothing")
    func pickedEntitySelectsNothing() throws {
        let f = try fixture()
        var changes = 0
        let watch = f.service.selectionChanges.sink { _ in changes += 1 }
        defer { watch.cancel() }

        if case .face = try entity(f.first, in: f) {} else { Issue.record("not a face") }
        if case .edge = try entity(try pick(0, .edge), in: f) {
        } else {
            Issue.record("not an edge")
        }
        if case .vertex = try entity(try pick(0, .vertex), in: f) {
        } else {
            Issue.record("not a vertex")
        }
        #expect(f.service.selection.isEmpty)
        #expect(changes == 0)
    }

    @Test("pickedEntity is nil for a pick that names nothing")
    func pickedEntityIsNil() throws {
        let f = try fixture()
        #expect(f.service.pickedEntity(for: try pick(0, .face, on: "nowhere")) == nil)

        // A body the interactive context displays itself belongs to that context.
        let stock = try #require(Shape.box(width: 20, height: 20, depth: 20))
        f.service.interactiveContext.display(stock)
        let stockID = try #require(
            f.service.interactiveContext.bodies.map(\.id).first {
                f.service.interactiveContext.displaysBody(withID: $0)
            })
        #expect(f.service.pickedEntity(for: try pick(0, .face, on: stockID)) == nil)

        // A plane far above, facing up, hides the whole box.
        let plane = f.service.addClippingPlane(
            origin: SIMD3(0, 0, 100), normal: SIMD3(0, 0, 1), showCapSurface: false)
        #expect(f.service.pickedEntity(for: f.first) == nil)
        f.service.removeClippingPlane(id: plane)
        #expect(f.service.pickedEntity(for: f.first) != nil)

        f.service.selectionModes = [.face]
        #expect(f.service.pickedEntity(for: try pick(0, .edge)) == nil)
    }

    @Test("xor puts a second face in the selection and takes it out again")
    func xorToggles() throws {
        let f = try fixture()
        let a = try entity(f.first, in: f)
        let b = try entity(f.second, in: f)

        f.service.handlePick(f.first, scheme: .xor)
        f.service.handlePick(f.second, scheme: .xor)
        #expect(f.service.selection.count == 2)
        #expect(f.service.selection.contains(a))
        #expect(f.service.selection.contains(b))

        f.service.handlePick(f.first, scheme: .xor)
        #expect(f.service.selection == [b])
        f.service.handlePick(f.second, scheme: .xor)
        #expect(f.service.selection.isEmpty)
    }

    @Test("add keeps what is selected, and remove takes one out")
    func addAndRemove() throws {
        let f = try fixture()
        let b = try entity(f.second, in: f)

        f.service.handlePick(f.first, scheme: .add)
        f.service.handlePick(f.second, scheme: .add)
        f.service.handlePick(f.second, scheme: .add)
        #expect(f.service.selection.count == 2)

        f.service.handlePick(f.first, scheme: .remove)
        #expect(f.service.selection == [b])
    }

    @Test(
        "A pick that names nothing leaves the selection unless it was to replace it",
        arguments: [SelectionScheme.add, .remove, .xor])
    func missLeavesTheSelection(scheme: SelectionScheme) throws {
        let f = try fixture()
        f.service.handlePick(f.first, scheme: .replace)
        let held = f.service.selection

        f.service.handlePick(nil, scheme: scheme)
        #expect(f.service.selection == held)
        f.service.handlePick(try pick(0, .face, on: "nowhere"), scheme: scheme)
        #expect(f.service.selection == held)

        f.service.handlePick(nil, scheme: .replace)
        #expect(f.service.selection.isEmpty)
        f.service.handlePick(f.first, scheme: .replace)
        f.service.handlePick(try pick(0, .face, on: "nowhere"), scheme: .replace)
        #expect(f.service.selection.isEmpty)
    }

    @Test("A pick with a scheme is published as the person's pick")
    func publishedAsAViewportPick() throws {
        let f = try fixture()
        var sources: [SelectionChangeSource] = []
        let watch = f.service.selectionChanges.sink { sources.append($0.source) }
        defer { watch.cancel() }

        f.service.handlePick(f.first, scheme: .add)
        f.service.handlePick(f.second, scheme: .xor)
        f.service.handlePick(f.second, scheme: .remove)
        #expect(sources == [.viewportPick, .viewportPick, .viewportPick])
    }

    @Test("A plain click still replaces the selection")
    func plainClickReplaces() throws {
        let f = try fixture()
        f.service.handlePick(f.first)
        f.service.handlePick(f.second)
        #expect(f.service.selection == [try entity(f.second, in: f)])
    }

    @Test("A highlight takes no pick, so what is selected can be picked again and taken off")
    func highlightsTakeNoPick() throws {
        let f = try fixture()
        let renderer = try #require(OffscreenRenderer())
        let options = OffscreenRenderOptions(
            width: 256, height: 256,
            cameraState: CameraState(
                rotation: simd_quatf(angle: 0, axis: SIMD3(0, 0, 1)), distance: 30, pivot: .zero),
            displayMode: .shadedWithEdges, showGrid: false, showAxes: false)
        let frame = CGRect(x: 0, y: 0, width: 256, height: 256)
        func picks() throws -> [PickResult] {
            let bodies = f.service.interactiveContext.bodies
            return try #require(renderer.renderPickMap(bodies: bodies, options: options))
                .pickRegion(frame)
        }

        let before = try picks()
        let chosen = try [PrimitiveKind.face, .edge, .vertex].map { kind in
            try #require(before.first { $0.kind == kind })
        }
        for result in chosen { f.service.handlePick(result, scheme: .add) }
        try #require(f.service.selection.count == 3)

        let after = try picks()
        #expect(Set(after.map(\.bodyID)) == ["box"])
        for result in chosen {
            #expect(
                after.contains {
                    $0.kind == result.kind && $0.triangleIndex == result.triangleIndex
                })
        }
        for result in chosen { f.service.handlePick(result, scheme: .xor) }
        #expect(f.service.selection.isEmpty)
    }
}
