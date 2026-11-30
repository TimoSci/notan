import CoreGraphics
import XCTest
@testable import NotanCore

final class CurveConverterTests: XCTestCase {
    /// 48×48 in two tiles, black on the left and white on the right of a straight cut
    /// down the middle.
    func halves() -> NotanCore.Picture {
        var mesh = TileMesh(width: 48, height: 48, color: .black)
        let made = mesh.cut(
            0, from: CutEnd(edge: 0, t: 0.5), to: CutEnd(edge: 2, t: 0.5), stage: 1, shareCorners: true)
        // The first piece runs from the top of the cut round the right-hand side.
        mesh.setColor(made.first, .white)
        mesh.setColor(made.second, .black)
        return tilePicture(mesh, background: .grey)
    }

    /// Black left of a line that bulges 6 px to the right half-way down, white right of it.
    let bulge = makeTarget(width: 48, height: 48) { x, y in
        x < 24 + 6 * sin(Float.pi * y / 48) ? .black : .white
    }
    /// Black left of x = 29, white right of it.
    let shifted = makeTarget(width: 48, height: 48) { x, _ in x < 29 ? .black : .white }

    func convert(
        _ picture: NotanCore.Picture, to target: TargetImage, _ mode: ConvertMode,
        resistance: Float = 0, steps: Int = 120
    ) -> [Level] {
        CurveConverter(
            target: target, picture: picture,
            settings: ConvertSettings(mode: mode, resistance: resistance, steps: steps)
        ).run(progress: { _ in }, isCancelled: { false })
    }

    /// The point half-way along the curved edge of `tile` that starts at corner `index`.
    func middle(of tile: Tile, edge index: Int) -> SIMD2<Float> {
        let a = tile.corners[index]
        let b = tile.corners[(index + 1) % tile.corners.count]
        let handles = tile.handles!
        return (a + handles[index * 2] * 3 + handles[index * 2 + 1] * 3 + b) / 8
    }

    /// The edges of a tile that are not on the picture's border, as (corner index, from, to).
    func innerEdges(_ tile: Tile, width: Float, height: Float) -> [(Int, SIMD2<Float>, SIMD2<Float>)] {
        tile.corners.indices.compactMap { index in
            let a = tile.corners[index]
            let b = tile.corners[(index + 1) % tile.corners.count]
            let onBorder =
                (a.x == 0 && b.x == 0) || (a.x == width && b.x == width) || (a.y == 0 && b.y == 0)
                || (a.y == height && b.y == height)
            return onBorder ? nil : (index, a, b)
        }
    }

    // MARK: The mesh

    func testACornerOnANeighboursEdgeBecomesItsCornerToo() {
        // Cut without sharing corners: the ends of the later cuts lie on the first cut,
        // part-way along the edge of the tile on its other side.
        let tiles = fourTileMesh().tiles()
        let mesh = CurvedMesh(tiles: tiles, width: 64, height: 48)
        XCTAssertEqual(mesh.pieces.count, 4)
        XCTAssertGreaterThan(
            mesh.pieces.map(\.sides.count).reduce(0, +), tiles.map(\.corners.count).reduce(0, +))
        // Every edge inside the picture now lies between exactly two tiles, and bends.
        var uses = [Int](repeating: 0, count: mesh.edges.count)
        for piece in mesh.pieces { for side in piece.sides { uses[side.edge] += 1 } }
        for edge in mesh.edges.indices { XCTAssertEqual(uses[edge], mesh.bends[edge] ? 2 : 1) }
        // The first cut is in three parts now, between the ends of the other two.
        XCTAssertEqual(mesh.bends.filter { $0 }.count, 5)
        // And the tiles still cover the picture.
        let area = mesh.tiles(curved: false).map { polygonArea($0.corners) }.reduce(0, +)
        XCTAssertEqual(area, 64 * 48, accuracy: 0.01)
    }

    func testCornersAreFreeOnlyAsFarAsTheBorderAllows() {
        let mesh = CurvedMesh(tiles: halves().tiles, width: 48, height: 48)
        for (point, freedom) in zip(mesh.points, mesh.freedom) {
            let corner = (point.x == 0 || point.x == 48) && (point.y == 0 || point.y == 48)
            XCTAssertEqual(freedom, corner ? .fixed : .alongX)
        }
    }

    func testAnUnconvertedMeshGivesBackStraightTiles() {
        let tiles = halves().tiles
        let mesh = CurvedMesh(tiles: tiles, width: 48, height: 48)
        XCTAssertEqual(mesh.tiles(curved: false).map(\.corners), tiles.map(\.corners))
        // As curves with nothing bent, the tiles are the same shapes and cost the same.
        var curved = halves()
        curved.tiles = mesh.tiles()
        XCTAssertEqual(curved.estimatedBytes, halves().estimatedBytes)
        for (tile, original) in zip(curved.tiles, tiles) {
            XCTAssertEqual(polygonArea(tile.flattened()), polygonArea(original.corners), accuracy: 0.01)
        }
    }

    // MARK: Converting

    func testEdgesBendToFollowThePhotoWhileCornersStay() {
        let picture = halves()
        let levels = convert(picture, to: bulge, .edges)
        XCTAssertEqual(levels.count, 2)
        XCTAssertEqual(levels[0].picture.tiles.map(\.corners), picture.tiles.map(\.corners))
        XCTAssertNil(levels[0].picture.tiles[0].handles)
        let curved = levels[1].picture.tiles
        XCTAssertEqual(curved.map(\.corners), picture.tiles.map(\.corners))
        XCTAssertLessThan(levels[1].mse, levels[0].mse * 0.3)
        for tile in curved {
            let inner = innerEdges(tile, width: 48, height: 48)
            XCTAssertEqual(inner.count, 1)
            XCTAssertEqual(middle(of: tile, edge: inner[0].0).x, 30, accuracy: 1.5)
        }
        XCTAssertGreaterThan(levels[1].picture.estimatedBytes, levels[0].picture.estimatedBytes)
    }

    func testNeighboursShareOneCurve() {
        let curved = convert(halves(), to: bulge, .edges).last!.picture.tiles
        let first = innerEdges(curved[0], width: 48, height: 48)[0]
        let second = innerEdges(curved[1], width: 48, height: 48)[0]
        XCTAssertEqual(first.1, second.2)
        XCTAssertEqual(first.2, second.1)
        XCTAssertEqual(curved[0].handles![first.0 * 2], curved[1].handles![second.0 * 2 + 1])
        XCTAssertEqual(curved[0].handles![first.0 * 2 + 1], curved[1].handles![second.0 * 2])
        // So between them the two tiles still cover the picture exactly.
        let area = curved.map { polygonArea($0.flattened(samplesPerEdge: 32)) }.reduce(0, +)
        XCTAssertEqual(area, 48 * 48, accuracy: 0.05)
    }

    func testBorderEdgesStayStraight() {
        for mode in ConvertMode.allCases {
            let curved = convert(halves(), to: bulge, mode).last!.picture.tiles
            for tile in curved {
                XCTAssertEqual(tile.bentHandles.count, 2, "\(mode)")
                for point in tile.flattened() {
                    XCTAssertTrue((0...48).contains(point.x) && (0...48).contains(point.y), "\(mode)")
                }
            }
        }
    }

    func testCornersMoveOnlyWhenAskedTo() {
        let fixed = convert(halves(), to: shifted, .edges).last!
        XCTAssertEqual(fixed.picture.tiles.map(\.corners), halves().tiles.map(\.corners))

        let moved = convert(halves(), to: shifted, .corners).last!
        XCTAssertLessThan(moved.mse, fixed.mse)
        for tile in moved.picture.tiles {
            XCTAssertEqual(tile.corners.count, 4)
            for corner in tile.corners {
                // The picture's own corners stay; the cut's ends slide along the border.
                XCTAssertTrue(corner.y == 0 || corner.y == 48)
                if corner.x != 0 && corner.x != 48 { XCTAssertEqual(corner.x, 29, accuracy: 1) }
            }
        }
    }

    func testResistanceHoldsEdgesBack() {
        func reach(_ resistance: Float) -> Float {
            let tile = convert(halves(), to: bulge, .edges, resistance: resistance).last!.picture.tiles[0]
            return abs(middle(of: tile, edge: innerEdges(tile, width: 48, height: 48)[0].0).x - 24)
        }
        let free = reach(0)
        let held = reach(0.8)
        let rigid = reach(1)
        XCTAssertGreaterThan(free, 4.5)
        XCTAssertGreaterThan(free, held + 0.5)
        XCTAssertGreaterThan(held, rigid)
        XCTAssertLessThan(rigid, 1)
        XCTAssertEqual(ConvertSettings.resistanceWeight(0), 0)
        XCTAssertEqual(ConvertSettings.resistanceWeight(1), 1000, accuracy: 0.1)
        XCTAssertEqual(ConvertSettings.resistanceWeight(0.2), 0.1, accuracy: 0.001)
    }

    func testConversionNeverMakesThePictureWorse() {
        // A tiling that already fits: nothing to gain, and nothing is lost.
        let exact = makeTarget(width: 48, height: 48) { x, _ in x < 24 ? .black : .white }
        let levels = convert(halves(), to: exact, .corners, steps: 30)
        XCTAssertLessThanOrEqual(levels[1].mse, levels[0].mse)
        // And one with tiles of many shapes on a photo with nothing in it to follow.
        let noise = makeTarget(width: 64, height: 48) { x, y in
            let n = Int(x) * 73 + Int(y) * 151
            return RGB(r: Float(n % 17) / 16, g: Float(n * 7 % 13) / 12, b: Float(n * 3 % 11) / 10)
        }
        let rough = convert(tilePicture(fourTileMesh(color: .grey)), to: noise, .corners, steps: 30)
        XCTAssertLessThanOrEqual(rough[1].mse, rough[0].mse)
        for tile in rough[1].picture.tiles {
            let polygon = tile.flattened()
            XCTAssertTrue(isSimplePolygon(polygon))
            XCTAssertGreaterThan(polygonArea(polygon), 1)
        }
    }

    func testFlatTilesTakeTheMeanColourInsideTheirNewOutline() {
        var picture = halves()
        picture.tiles[0].color = .grey
        picture.tiles[1].color = .grey
        let exact = makeTarget(width: 48, height: 48) { x, _ in x < 24 ? .black : .white }
        let tiles = convert(picture, to: exact, .edges, resistance: 1, steps: 10).last!.picture.tiles
        XCTAssertEqual(tiles[0].color.r, 1, accuracy: 0.1)
        XCTAssertEqual(tiles[1].color.r, 0, accuracy: 0.1)
    }

    func testCancellingKeepsTheTilingAlone() {
        var steps = 0
        let levels = CurveConverter(
            target: bulge, picture: halves(), settings: ConvertSettings(steps: 100)
        ).run(progress: { _ in steps += 1 }, isCancelled: { steps > 2 })
        XCTAssertEqual(levels.count, 1)
        XCTAssertNil(levels[0].picture.tiles[0].handles)
    }

    func testProgressCountsSteps() {
        var reports: [FitProgress] = []
        _ = CurveConverter(target: bulge, picture: halves(), settings: ConvertSettings(steps: 30))
            .run(progress: { reports.append($0) }, isCancelled: { false })
        XCTAssertEqual(reports.map(\.step), [0, 10, 20, 30])
        XCTAssertEqual(reports.map { $0.finishedLevel != nil }, [true, false, false, true])
        XCTAssertTrue(reports.allSatisfy { $0.stepCount == 30 })
    }

    // MARK: Curved tiles as a picture

    func testCurvedTilesAreDrawnHitAndExportedAsCurves() throws {
        let picture = convert(halves(), to: bulge, .edges).last!.picture
        // Half-way down, the black tile now reaches past the old cut.
        XCTAssertEqual(picture.hitTest(SIMD2(27, 24)), .tile(picture.tiles[1].path))
        XCTAssertEqual(picture.hitTest(SIMD2(34, 24)), .tile(picture.tiles[0].path))
        let image = try XCTUnwrap(makeCGImage(picture, pixelSize: CGSize(width: 48, height: 48)))
        let rgb = rgbPixels(of: image, width: 48, height: 48)
        XCTAssertLessThan(rgb[(24 * 48 + 27) * 3], 0.2)
        XCTAssertGreaterThan(rgb[(24 * 48 + 34) * 3], 0.8)
        let text = svg(picture, outputSize: CGSize(width: 480, height: 480))
        XCTAssertEqual(text.components(separatedBy: "<path d=\"M").count - 1, 2)
        XCTAssertEqual(text.components(separatedBy: "C").count - 1, 8)
        XCTAssertFalse(text.contains("<polygon"))
    }
}
