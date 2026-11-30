import Foundation
import MLX

/// How a tiling is converted to curved tiles.
public struct ConvertSettings: Sendable {
    public var mode = ConvertMode.edges
    /// How strongly edges and corners are held where the tiling had them, from 0, not at
    /// all, to 1, where they barely move. See `resistanceWeight`.
    public var resistance: Float = 0.2
    public var steps = 150
    /// As `FitSettings.minWidth`: no tile may become thinner than this.
    public var minWidth: Float = 0

    public init(
        mode: ConvertMode = .edges, resistance: Float = 0.2, steps: Int = 150, minWidth: Float = 0
    ) {
        self.mode = mode
        self.resistance = resistance
        self.steps = steps
        self.minWidth = minWidth
    }

    /// The weight of the penalty on movement for a resistance: nothing at 0, then from
    /// 0.01 up to 1000, each tenth of the slider about three times the one before.
    ///
    /// The penalty is the squared distance, in pixels, of every control point and corner
    /// from where it started, summed and divided by the picture's area. How far an edge
    /// gets against it depends on how much the photo has to offer there: on the test
    /// pictures, with edges of ordinary contrast, weight 0.1 costs between a sixth and
    /// two thirds of what bending gains and weight 10 nearly all of it, while an edge
    /// between black and white still moves several pixels at 10 and takes 1000 to hold. At 0.01 the
    /// penalty only stops edges drifting where the photo has nothing to say.
    public static func resistanceWeight(_ resistance: Float) -> Float {
        let r = min(max(resistance, 0), 1)
        return r <= 0 ? 0 : 0.01 * pow(100_000, r)
    }
}

/// A tiling with the edges between neighbours made explicit: each is stored once, for the
/// two tiles it lies between, and may bend. An edge is a cubic Bézier curve whose two
/// control points lie a third and two thirds of the way along the straight line between
/// its ends, each moved by an offset. With both offsets zero the edge is straight.
struct CurvedMesh {
    struct Side {
        var edge: Int
        /// Whether the tile runs along the edge from its second end to its first.
        var reversed: Bool
    }

    struct Piece {
        var sides: [Side]
        var color: RGB
        var gradient: Gradient?
        var path: [Int]
    }

    let width: Int
    let height: Int
    var points: [SIMD2<Float>]
    /// Where a corner may go if corners move at all: not at all for the picture's own,
    /// along the border for one on it, anywhere for the rest.
    private(set) var freedom: [Freedom]
    private(set) var edges: [(a: Int, b: Int)]
    /// Whether an edge may bend: one that lies between two tiles. An edge on the border
    /// of the picture stays straight.
    private(set) var bends: [Bool]
    /// Two per edge: of the control point nearer its first end, then of the other.
    var offsets: [SIMD2<Float>]
    var pieces: [Piece]

    /// Corners nearer than this to each other are one corner, and a corner nearer than
    /// this to another tile's edge lies on it. In pixels.
    static let weld: Float = 0.05

    /// Tiles give their corners as positions. Here corners at the same place become one,
    /// and where a corner of one tile lies part-way along an edge of another (as the end
    /// of a cut does when the outlines of earlier tiles are frozen), it becomes a corner
    /// of that tile too. After that every edge inside the picture is shared, end to end,
    /// by exactly two tiles.
    init(tiles: [Tile], width: Int, height: Int) {
        self.width = width
        self.height = height
        let w = Float(width)
        let h = Float(height)
        let weld = CurvedMesh.weld
        var points: [SIMD2<Float>] = []
        func index(of corner: SIMD2<Float>) -> Int {
            var p = corner
            if abs(p.x) < weld { p.x = 0 }
            if abs(p.x - w) < weld { p.x = w }
            if abs(p.y) < weld { p.y = 0 }
            if abs(p.y - h) < weld { p.y = h }
            if let found = points.firstIndex(where: { (($0 - p) * ($0 - p)).sum() < weld * weld }) {
                return found
            }
            points.append(p)
            return points.count - 1
        }
        var rings: [(ring: [Int], tile: Int)] = []
        for (number, tile) in tiles.enumerated() {
            var ring: [Int] = []
            for corner in tile.corners where corner.x.isFinite && corner.y.isFinite {
                let point = index(of: corner)
                if ring.last != point { ring.append(point) }
            }
            if ring.count > 1, ring.first == ring.last { ring.removeLast() }
            if ring.count >= 3 { rings.append((ring, number)) }
        }
        // Corners of other tiles that lie on an edge become corners here too.
        for number in rings.indices {
            let ring = rings[number].ring
            var full: [Int] = []
            for position in ring.indices {
                let from = ring[position]
                let to = ring[(position + 1) % ring.count]
                full.append(from)
                let a = points[from]
                let chord = points[to] - a
                let squared = (chord * chord).sum()
                guard squared > 0 else { continue }
                var between: [(t: Float, point: Int)] = []
                for (candidate, p) in points.enumerated() where !ring.contains(candidate) {
                    let offset = p - a
                    let t = (offset * chord).sum() / squared
                    guard t > 0, t < 1 else { continue }
                    let off = offset - chord * t
                    if (off * off).sum() < weld * weld { between.append((t, candidate)) }
                }
                full += between.sorted { $0.t < $1.t }.map(\.point)
            }
            rings[number].ring = full
        }
        rings.removeAll { !(polygonArea($0.ring.map { points[$0] }) > 0) }

        var edges: [(a: Int, b: Int)] = []
        var uses: [Int] = []
        var known: [SIMD2<Int32>: Int] = [:]
        var pieces: [Piece] = []
        for (ring, number) in rings {
            var sides: [Side] = []
            for position in ring.indices {
                let from = ring[position]
                let to = ring[(position + 1) % ring.count]
                let key = SIMD2(Int32(min(from, to)), Int32(max(from, to)))
                let edge: Int
                if let found = known[key] {
                    edge = found
                } else {
                    edge = edges.count
                    known[key] = edge
                    edges.append((min(from, to), max(from, to)))
                    uses.append(0)
                }
                uses[edge] += 1
                sides.append(Side(edge: edge, reversed: from > to))
            }
            let tile = tiles[number]
            pieces.append(Piece(sides: sides, color: tile.color, gradient: tile.gradient, path: tile.path))
        }

        var freedom: [Freedom] = points.map { p in
            let onSide = p.x == 0 || p.x == w
            let onTopOrBottom = p.y == 0 || p.y == h
            if onSide && onTopOrBottom { return .fixed }
            if onSide { return .alongY }
            if onTopOrBottom { return .alongX }
            return .free
        }
        var bends: [Bool] = []
        for (number, edge) in edges.enumerated() {
            let a = points[edge.a]
            let b = points[edge.b]
            let onBorder =
                (a.x == 0 && b.x == 0) || (a.x == w && b.x == w) || (a.y == 0 && b.y == 0)
                || (a.y == h && b.y == h)
            bends.append(uses[number] == 2 && !onBorder)
            // An edge inside the picture with a tile on one side only: the tiles did not
            // fit together there. It is left exactly as it is.
            if uses[number] != 2 && !onBorder {
                freedom[edge.a] = .fixed
                freedom[edge.b] = .fixed
            }
        }
        self.points = points
        self.freedom = freedom
        self.edges = edges
        self.bends = bends
        self.offsets = Array(repeating: SIMD2(0, 0), count: edges.count * 2)
        self.pieces = pieces
    }

    /// The two control points of an edge, from its first end.
    func handles(_ edge: Int) -> (SIMD2<Float>, SIMD2<Float>) {
        let a = points[edges[edge].a]
        let chord = points[edges[edge].b] - a
        return (a + chord / 3 + offsets[edge * 2], a + chord * (2 / 3) + offsets[edge * 2 + 1])
    }

    /// The tiles, with their edges as curves, or with `curved` false as the straight-edged
    /// tiles the corners alone make.
    func tiles(curved: Bool = true) -> [Tile] {
        pieces.map { piece in
            var corners: [SIMD2<Float>] = []
            var handles: [SIMD2<Float>] = []
            for side in piece.sides {
                let edge = edges[side.edge]
                corners.append(points[side.reversed ? edge.b : edge.a])
                let (first, second) = self.handles(side.edge)
                handles += side.reversed ? [second, first] : [first, second]
            }
            return Tile(
                corners: corners, color: piece.color, path: piece.path, gradient: piece.gradient,
                handles: curved ? handles : nil)
        }
    }
}

/// Turns a mesh's corners and offsets into the tiles' outlines as polygons, all with the
/// same number of points, as the rasteriser wants, and carries a derivative by those
/// outlines back.
///
/// The corners and the offsets are numbered together as the mesh's sources: first the
/// corners, then each edge's two offsets. Every point of an outline is a weighted sum of
/// sources. An edge has the same points for both its tiles, so the two polygons meet
/// exactly; a tile with fewer points than the most has the first stretch of its outline
/// divided into equal parts, which does not change its shape.
struct CurvedLayout {
    let pieceCount: Int
    /// Points per outline.
    let pointCount: Int
    let sourceCount: Int
    /// For every point of every outline, the sources it is made from and their weights.
    private let terms: [[(source: Int, weight: Float)]]
    /// For each piece, the sources its outline depends on.
    let sources: [[Int]]

    init(_ mesh: CurvedMesh, scale: Float) {
        let cornerCount = mesh.points.count
        // A bending edge is drawn as several straight pieces: more for a longer edge.
        func samples(most: Int) -> [Int] {
            mesh.edges.indices.map { edge in
                guard mesh.bends[edge] else { return 1 }
                let chord = mesh.points[mesh.edges[edge].b] - mesh.points[mesh.edges[edge].a]
                let length = (chord * chord).sum().squareRoot()
                return max(2, min(most, Int((length / (6 * scale)).rounded())))
            }
        }
        func most(_ samples: [Int]) -> Int {
            mesh.pieces.map { $0.sides.reduce(0) { $0 + samples[$1.edge] } }.max() ?? 0
        }
        // The rasteriser's cost grows with the number of points of the largest outline.
        var limit = 8
        var perEdge = samples(most: limit)
        while most(perEdge) > 64, limit > 2 {
            limit -= 1
            perEdge = samples(most: limit)
        }
        let count = max(8, (most(perEdge) + 3) / 4 * 4)

        var terms: [[(source: Int, weight: Float)]] = []
        var sources: [[Int]] = []
        for piece in mesh.pieces {
            var own: [[(source: Int, weight: Float)]] = []
            var used = Set<Int>()
            for side in piece.sides {
                let edge = mesh.edges[side.edge]
                used.formUnion([edge.a, edge.b])
                if mesh.bends[side.edge] {
                    used.formUnion([cornerCount + side.edge * 2, cornerCount + side.edge * 2 + 1])
                }
                for sample in 0..<perEdge[side.edge] {
                    let along = Float(sample) / Float(perEdge[side.edge])
                    let t = side.reversed ? 1 - along : along
                    var point: [(source: Int, weight: Float)] = [(edge.a, 1 - t), (edge.b, t)]
                    if mesh.bends[side.edge], sample > 0 {
                        point.append((cornerCount + side.edge * 2, 3 * t * (1 - t) * (1 - t)))
                        point.append((cornerCount + side.edge * 2 + 1, 3 * t * t * (1 - t)))
                    }
                    own.append(point)
                }
            }
            let parts = count - own.count + 1
            for part in 0..<parts {
                let share = Float(part) / Float(parts)
                terms.append(
                    own[0].map { ($0.source, $0.weight * (1 - share)) }
                        + own[1].map { ($0.source, $0.weight * share) })
            }
            terms += own.dropFirst()
            sources.append(used.sorted())
        }
        self.terms = terms
        self.sources = sources
        pieceCount = mesh.pieces.count
        pointCount = count
        sourceCount = cornerCount + mesh.edges.count * 2
    }

    /// Every outline, one after another: `pieceCount` × `pointCount` points.
    func outlines(_ sources: [SIMD2<Float>]) -> [SIMD2<Float>] {
        terms.map { point in
            point.reduce(SIMD2<Float>(0, 0)) { $0 + sources[$1.source] * $1.weight }
        }
    }

    /// From a derivative by the outlines (x and y of every point, in the order of
    /// `outlines`) to one by the sources. Added up in a fixed order, so that a fit comes
    /// out the same on every run (see `TileEdgeLayout.pointGradient`).
    func sourceGradient(outlineGradient: [Float]) -> [SIMD2<Float>] {
        precondition(outlineGradient.count == terms.count * 2)
        var gradient = [SIMD2<Float>](repeating: SIMD2(0, 0), count: sourceCount)
        for (index, point) in terms.enumerated() {
            let part = SIMD2(outlineGradient[index * 2], outlineGradient[index * 2 + 1])
            for term in point { gradient[term.source] += part * term.weight }
        }
        return gradient
    }
}


/// Converts a tiling to curved tiles: the straight edges between neighbouring tiles
/// become curves, bent by gradient descent through the soft rasteriser to follow the
/// photo. Each edge is still one line shared by its two tiles, so the result is a tiling
/// too: no gaps and no overlaps.
///
/// In `edges` mode every corner stays where it is. In `corners` mode corners move too;
/// those on the border of the picture move along it. Either way a penalty on distance
/// moved, weighted by the resistance, holds the result near the tiling it started from.
///
/// Only outlines are fitted. Fitting the fills along with them was tried and was worse:
/// the soft picture shows thin tiles fainter than they are, the colours drift to make up
/// for it, and the edges then follow the colours. So tiles keep their fills while the
/// edges move, and at the end each flat tile takes the mean colour of the photo inside
/// its new outline, if that brings the picture nearer.
public struct CurveConverter {
    public let target: TargetImage
    /// A picture of tiles, of the target's size.
    public let picture: Picture
    public let settings: ConvertSettings
    public let loss: LossConfig

    public init(
        target: TargetImage, picture: Picture, settings: ConvertSettings = .init(),
        loss: LossConfig = .init()
    ) {
        precondition(target.width == picture.width && target.height == picture.height)
        self.target = target
        self.picture = picture
        self.settings = settings
        self.loss = loss
    }

    /// Blocking. Reports the tiling as it was as level 0, then, when done, the curved
    /// tiles as level 1. Returns the levels finished: both, or level 0 alone if cancelled.
    public func run(progress: (FitProgress) -> Void, isCancelled: () -> Bool) -> [Level] {
        let width = target.width
        let height = target.height
        Memory.cacheLimit = Fitter.bufferCacheLimit
        // Rates and reach are for ~256 px pictures, as in `Fitter`; scale them with ours.
        let scale = Float(max(width, height)) / 256
        var lossConfig = loss
        lossConfig.boundaryReach = loss.boundaryReach * scale
        let pointRate = 1.0 * scale
        let minThickness = max(1, settings.minWidth * scale)
        let steps = max(settings.steps, 1)

        var mesh = CurvedMesh(tiles: picture.tiles, width: width, height: height)
        guard !mesh.pieces.isEmpty else { return [] }
        let layout = CurvedLayout(mesh, scale: scale)
        let pieceCount = layout.pieceCount
        let pointCount = layout.pointCount
        let cornerCount = mesh.points.count
        var levels: [Level] = []

        func made(_ mesh: CurvedMesh, curved: Bool = true) -> Picture {
            var made = Picture(width: width, height: height, background: picture.background, shapes: [])
            made.tiles = mesh.tiles(curved: curved)
            return made
        }
        func finish(_ made: Picture, mse: Float, step: Int) {
            let level = Level(picture: made, mse: mse)
            levels.append(level)
            progress(
                FitProgress(
                    stage: levels.count - 1, stageCount: 1, step: step, stepCount: steps,
                    picture: made, finishedLevel: level))
        }
        // The best state met so far, by how far the picture drawn from it is from the
        // photo. What is fitted is a soft-edged picture with its curves as short straight
        // pieces, which is not quite what is drawn; so the state is measured as drawn
        // every few steps, and the best one is the result. It starts as the tiling
        // itself: a conversion never makes the picture worse.
        let straight = made(mesh, curved: false)
        var best = (mesh: mesh, mse: measuredMSE(straight, against: target))
        finish(straight, mse: best.mse, step: 0)

        // What may move, x and y of every source: the offsets of the edges that bend,
        // and with corners moving, each corner as far as it is free.
        var movable = [SIMD2<Float>](repeating: SIMD2(0, 0), count: layout.sourceCount)
        if settings.mode == .corners {
            for (corner, freedom) in mesh.freedom.enumerated() {
                switch freedom {
                case .free: movable[corner] = SIMD2(1, 1)
                case .alongX: movable[corner] = SIMD2(1, 0)
                case .alongY: movable[corner] = SIMD2(0, 1)
                case .fixed, .slide: break
                }
            }
        }
        for edge in mesh.edges.indices where mesh.bends[edge] {
            movable[cornerCount + edge * 2] = SIMD2(1, 1)
            movable[cornerCount + edge * 2 + 1] = SIMD2(1, 1)
        }
        func flat(_ values: [SIMD2<Float>]) -> MLXArray {
            MLXArray(values.flatMap { [$0.x, $0.y] }, [values.count, 2])
        }
        let movableArray = flat(movable)
        func sources() -> [SIMD2<Float>] { mesh.points + mesh.offsets }
        let start = sources()
        let resistance =
            ConvertSettings.resistanceWeight(settings.resistance) / Float(width * height)
        var geometry = flat(start)
        /// Writes the geometry back to the mesh.
        func store() {
            let values = geometry.asArray(Float.self)
            for corner in 0..<cornerCount {
                mesh.points[corner] = SIMD2(values[corner * 2], values[corner * 2 + 1])
            }
            for offset in mesh.offsets.indices {
                let index = (cornerCount + offset) * 2
                mesh.offsets[offset] = SIMD2(values[index], values[index + 1])
            }
        }

        // The fills, which stay as they are.
        let colours = MLXArray(
            mesh.pieces.flatMap { [$0.color.r, $0.color.g, $0.color.b] }, [pieceCount, 3])
        var fills: (axes: MLXArray, endColors: MLXArray)?
        if mesh.pieces.contains(where: { $0.gradient != nil }) {
            fills = (
                MLXArray(
                    mesh.pieces.flatMap { piece -> [Float] in
                        let from = piece.gradient?.from ?? SIMD2(0, 0)
                        let to = piece.gradient?.to ?? SIMD2(1, 0)
                        return [from.x, from.y, to.x, to.y]
                    }, [pieceCount, 2, 2]),
                MLXArray(
                    mesh.pieces.flatMap { piece -> [Float] in
                        let end = piece.gradient?.endColor ?? piece.color
                        return [end.r, end.g, end.b]
                    }, [pieceCount, 3])
            )
        }

        let rasterizer = Rasterizer(width: width, height: height, softness: loss.softness)
        let cropMargin = max(16 * loss.softness, lossConfig.boundaryReach) + 1
        let targetArray = MLXArray(target.pixels, [height, width, 3])
        let background = colorArray(picture.background)
        // The underlay, as in `TileFitter`: the tiles grown, in reverse order.
        let reversedOrder = MLXArray((0..<pieceCount).reversed().map { Int32($0) })
        let underColours = take(colours, reversedOrder, axis: 0)
        let underFills = fills.map {
            (axes: take($0.axes, reversedOrder, axis: 0), endColors: take($0.endColors, reversedOrder, axis: 0))
        }
        let growth = TileFitter.underlayGrowth * loss.softness
        let farAway = MLXArray.zeros([height, width]) + Rasterizer.noBoundary
        var outlines: [SIMD2<Float>] = []
        var crops: [PixelRect] = []
        var underCrops: [PixelRect] = []
        var underEdges = MLXArray.zeros([0])

        func polygon(_ piece: Int, of outlines: [SIMD2<Float>]) -> [SIMD2<Float>] {
            Array(outlines[(piece * pointCount)..<((piece + 1) * pointCount)])
        }
        func edges(_ outline: MLXArray) -> MLXArray {
            let next = concatenated([outline[0..., 1..., 0...], outline[0..., 0..<1, 0...]], axis: 1)
            return concatenated([outline, next], axis: -1)
        }
        /// Brings what depends on where the tiles are up to date with the mesh.
        func place() {
            outlines = layout.outlines(sources())
            crops = (0..<pieceCount).map {
                cropRect(points: polygon($0, of: outlines), margin: cropMargin, width: width, height: height)
            }
            underCrops = crops.reversed()
            let grown = (0..<pieceCount).reversed().flatMap {
                grownPolygon(polygon($0, of: outlines), by: growth)
            }
            underEdges = edges(flat(grown).reshaped([pieceCount, pointCount, 2]))
        }
        func sound(_ polygon: [SIMD2<Float>]) -> Bool {
            polygonArea(polygon) >= 1 && isSimplePolygon(polygon)
                && thickness(of: polygon) >= minThickness
        }
        // A tile that is unsound as it comes is not held to the rules: it could never
        // move at all.
        place()
        let checked = (0..<pieceCount).filter { sound(polygon($0, of: outlines)) }

        let areaWeight = lossConfig.tileAreaWeight
        let lossAndGradient = valueAndGrad(
            { (arrays: [MLXArray]) -> [MLXArray] in
                let under = rasterizer.render(
                    edges: underEdges, colors: underColours, background: background,
                    crops: underCrops, gradients: underFills)
                let all = edges(arrays[0])  // from the outlines [T, N, 2]
                let (image, boundary) = rasterizer.render(
                    edges: all, colors: colours, background: background, crops: crops,
                    over: (under.image, farAway), gradients: fills)
                // Keeps a tile from shrinking away to nothing.
                let twice = all[0..., 0..., 0] * all[0..., 0..., 3] - all[0..., 0..., 2] * all[0..., 0..., 1]
                let shrunk = maximum(minTileArea - twice.sum(axis: 1) / 2, 0).sum() / minTileArea
                return [
                    tileLoss(
                        image: image, target: targetArray, boundaryDistance: boundary,
                        config: lossConfig) + areaWeight * shrunk
                ]
            }, argumentNumbers: [0])

        var adam = Adam(learningRates: [pointRate])
        for step in 1...steps {
            if isCancelled() { return levels }
            place()
            let outline = flat(outlines).reshaped([pieceCount, pointCount, 2])
            let (_, gradients) = onOneStream { lossAndGradient([outline]) }
            var bySource = layout.sourceGradient(outlineGradient: gradients[0].asArray(Float.self))
            // The pull back to where everything started.
            if resistance > 0 {
                let now = sources()
                for index in bySource.indices { bySource[index] += (now[index] - start[index]) * (2 * resistance) }
            }
            let stepped = adam.step(parameters: [geometry], gradients: [flat(bySource) * movableArray])
            // Moves shrink to a tenth by the last step, so that edges settle.
            let reach = 1 - 0.9 * Float(step - 1) / Float(max(steps - 1, 1))
            geometry = geometry + (stepped[0] - geometry) * movableArray * reach
            MLX.eval(geometry)

            let before = sources()
            store()
            // A step may fold a tile over itself or squeeze it flat. What such a tile is
            // made from goes back; a neighbour may then be unsound in turn, so this is
            // repeated until every tile is sound. At worst the whole step is undone.
            var reverted = Set<Int>()
            while true {
                let now = layout.outlines(sources())
                let unsound = checked.filter { !sound(polygon($0, of: now)) }
                let fresh = Set(unsound.flatMap { layout.sources[$0] }).subtracting(reverted)
                if fresh.isEmpty { break }
                for source in fresh {
                    if source < cornerCount {
                        mesh.points[source] = before[source]
                    } else {
                        mesh.offsets[source - cornerCount] = before[source]
                    }
                }
                reverted.formUnion(fresh)
            }
            if !reverted.isEmpty {
                geometry = flat(sources())
                // Or the next step would only make the same move again.
                var keeping = [SIMD2<Float>](repeating: SIMD2(1, 1), count: layout.sourceCount)
                for source in reverted { keeping[source] = SIMD2(0, 0) }
                adam.forget(parameter: 0, keeping: flat(keeping))
            }
            guard step % Fitter.progressInterval == 0 || step == steps else { continue }
            let now = made(mesh)
            let mse = measuredMSE(now, against: target)
            if mse < best.mse { best = (mesh, mse) }
            if step < steps {
                progress(
                    FitProgress(
                        stage: 1, stageCount: 1, step: step, stepCount: steps, picture: now,
                        finishedLevel: nil))
            }
        }
        mesh = best.mesh

        // Each flat tile in the mean colour of the photo inside its outline as it is now.
        var recoloured = mesh
        let polygons = mesh.tiles().map { $0.flattened() }
        for (index, polygon) in polygons.enumerated() where mesh.pieces[index].gradient == nil {
            let box = cropRect(points: polygon, margin: 0, width: width, height: height)
            var sum = SIMD3<Double>(0, 0, 0)
            var number = 0
            for y in box.y0..<box.y1 {
                for x in box.x0..<box.x1 where polygonContains(polygon, SIMD2(Float(x) + 0.5, Float(y) + 0.5)) {
                    let colour = target.color(x: x, y: y)
                    sum += SIMD3(Double(colour.r), Double(colour.g), Double(colour.b))
                    number += 1
                }
            }
            guard number > 0 else { continue }
            let mean = sum / Double(number)
            recoloured.pieces[index].color = RGB(r: Float(mean.x), g: Float(mean.y), b: Float(mean.z))
        }
        let recolouredMSE = measuredMSE(made(recoloured), against: target)
        if recolouredMSE < best.mse { best = (recoloured, recolouredMSE) }

        finish(made(best.mesh), mse: best.mse, step: steps)
        return levels
    }
}
