import Foundation

/// RenderBox sends a strip of triangles for the curved boundary and a
/// separate quad for the interior. Each triangle has two constant gradients
/// and a new intercept at every 32×32 tile. Fragment derivatives use the
/// same triangle even when the adjacent pixel belongs to a different one.
struct IconProjection {
    typealias Point = SIMD2<Float>
    typealias Varying = SIMD4<Float>
    private typealias Value = SIMD4<Double>
    private typealias Position = SIMD2<Double>

    struct Quad {
        let center, horizontal, vertical: Varying
    }

    private struct Vertex {
        let position: Position
        let attribute: Varying
    }

    private static func rounded(_ value: Double, bits: Int) -> Double {
        let half: UInt64 = 1 << (52 - bits)
        let mask = 2 * half - 1
        let v = value.bitPattern
        let last = (v >> (53 - bits)) & 1
        return Double(bitPattern: ((v &+ half &- 1) &+ last) & ~mask)
    }

    // Discard the low columns of the partial products before adding them.
    // Dropping bits after the full multiplication would include their carry.
    private static func product(_ x: Int64, _ y: Int64, dropping cutoff: Int) -> Int64 {
        let mask: Int64 = (1 << cutoff) - 1
        var result = x &* y
        var bits = y & mask
        while bits != 0 {
            result &-= (x << bits.trailingZeroBitCount) & mask
            bits &= bits &- 1
        }
        return result
    }

    // Triangle setup uses a quadratic spline for 1/area. Generate the
    // controls at half steps. The adjacent segments share both the value
    // and the derivative at each of the 256 interval boundaries.
    private static let controls: [Int64] = (255...512).map { i in
        let m = Int64(2 * i + 1), cube = m * m * m
        return (((m * m - 1) << 35) + cube / 2) / cube
    }

    static func inverseArea(_ area: Double) -> Double {
        guard area.isNormal else { return 1 / area }
        // The determinant rounds ties upward at 25 bits. Eight fraction
        // bits select the interval and the other sixteen locate the sample.
        let value = Double(bitPattern: (area.magnitude.bitPattern + (1 << 27)) & ~((1 << 28) - 1))
        let i = Int(value.significandBitPattern >> 44)
        let t = Int64((value.significandBitPattern >> 28) & 0xffff)
        let l = controls[i], m = controls[i + 1], r = controls[i + 2]
        let square = (product(t, t, dropping: 16) + (8 << 16)) >> 21
        let linear = product(2 * (m - l), t, dropping: 11)
        let curve = product(l + r - 2 * m, square, dropping: 7)
        let inverse = (((l + m) << 16) + linear + (curve << 5) + (75 << 11)) >> 18
        return Double(sign: area.sign, exponent: -value.exponent - 25, significand: Double(inverse))
    }

    // Near a tangent, subtracting two almost equal products exposes
    // the low bits of the triangle's interpolation coefficients.
    private static func multiply(_ a: Double, _ b: Double, attribute: Bool) -> Double {
        if a == 0 || b == 0 { return 0 }
        guard a.isFinite, b.isFinite else { return a * b }
        let x = (1 << 27) | Int64(a.significandBitPattern >> 25)
        let y = (1 << 27) | Int64(b.significandBitPattern >> 25)
        // Attribute differences start with Float precision. Subsequent
        // multiplies accept 28-bit significands. Both return 27 bits.
        let cutoff = attribute ? 24 : 23
        let bias: Int64 = attribute ? 15 : 20
        let value = product(x, y, dropping: cutoff) + (bias << cutoff)
        let shift = value >= 1 << 55 ? 29 : 28
        let result = Double(value >> shift)
        return Double(sign: a.sign == b.sign ? .plus : .minus,
                      exponent: a.exponent + b.exponent - 54 + shift, significand: result)
    }

    private static func weighted(_ a: Value, _ b: Double, attribute: Bool = false) -> Value {
        Value(multiply(a.x, b, attribute: attribute), multiply(a.y, b, attribute: attribute),
              multiply(a.z, b, attribute: attribute), multiply(a.w, b, attribute: attribute))
    }

    private static func round(_ v: Value, _ bits: Int) -> Value {
        Value(rounded(v.x, bits: bits), rounded(v.y, bits: bits),
              rounded(v.z, bits: bits), rounded(v.w, bits: bits))
    }

    // An axis-aligned ramp shares its interpolation plane across rows
    // (or columns). Calculate each sample once, preserving the tile reset.
    static func axis(_ a: Float, _ b: Float, length: Float, breadth: Float, origin: Float, count: Int) -> [Float] {
        let width = Double(length), height = Double(breadth)
        let inverse = inverseArea(width * height)
        let gradient = multiply(Double(b - a), height, attribute: true)
        let step = Double(Float(multiply(gradient, inverse, attribute: false)))
        var t = [Float](repeating: 0, count: count)
        for tile in stride(from: 0, to: count, by: 32) {
            let x = multiply(Double(tile) - Double(origin), gradient, attribute: false)
            let delta = multiply(x, inverse, attribute: false)
            let base = Double(Float(rounded(Double(a) + delta, bits: 28)))
            for i in 0..<min(32, count - tile) {
                t[tile + i] = IconShaderMath.interpolate(base + (Double(i) + 0.5) * step)
            }
        }
        return t
    }

    private struct Edge {
        let start: Position
        let normal: Position
        let inclusive: Bool

        init(_ u: Position, _ v: Position) {
            let delta = v - u
            start = u
            normal = Position(-delta.y, delta.x)
            inclusive = delta.y < 0 || (delta.y == 0 && delta.x > 0)
        }

        func contains(_ p: Position) -> Bool {
            let d = ((p - start) * normal).sum()
            return d > 0 || (d == 0 && inclusive)
        }
    }

    private struct Triangle {
        let ab, bc, ca: Edge
        let tileX, tileY, columns: Int
        private let tiles: [Tile]

        // The interpolator shares a fixed-point scale across each 2×2
        // quad. Each component keeps 35 bits below its leading bit.
        private struct Tile {
            let base, unit, stepX, stepY: Value
            let dx, dy: Value

            init(_ intercept: Varying, _ x: Value, _ y: Value) {
                base = Value(intercept)
                var scale = Value.one
                for i in 0..<4 {
                    let largest = max(abs(base[i]), abs(x[i]), abs(y[i]))
                    if largest > 0 {
                        scale[i] = Double(sign: .plus, exponent: largest.exponent - 35, significand: 1)
                    }
                }
                unit = scale
                dx = x / scale
                dy = y / scale
                stepX = dx.rounded(.down) * scale
                stepY = dy.rounded(.down) * scale
            }
        }

        /// For the pixels from `low` up to `high`.
        init?(_ vertices: [Vertex], from low: SIMD2<Int> = .zero, to high: SIMD2<Int>) {
            let base = vertices.indices.min { i, j in
                let a = vertices[i].position, b = vertices[j].position
                return a.y == b.y ? a.x < b.x : a.y < b.y
            }!
            let a = vertices[base], b = vertices[(base + 1) % 3], c = vertices[(base + 2) % 3]
            let m = b.position - a.position, n = c.position - a.position
            let det = m.x * n.y - m.y * n.x
            guard det != 0, det.isFinite else { return nil }
            if det > 0 {
                ab = Edge(a.position, b.position)
                bc = Edge(b.position, c.position)
                ca = Edge(c.position, a.position)
            } else {
                ab = Edge(b.position, a.position)
                bc = Edge(c.position, b.position)
                ca = Edge(a.position, c.position)
            }
            let t = Value(b.attribute - a.attribute), u = Value(c.attribute - a.attribute)
            let gx = IconProjection.round(weighted(t, n.y, attribute: true) - weighted(u, m.y, attribute: true), 28)
            let gy = IconProjection.round(weighted(u, m.x, attribute: true) - weighted(t, n.x, attribute: true), 28)
            let inverse = inverseArea(det)
            let dx = Value(Varying(weighted(gx, inverse)))
            let dy = Value(Varying(weighted(gy, inverse)))
            // Vertices can lie far outside the target, beyond the range of Int.
            let first = Position(low), last = Position(high) - 1
            let least = pointwiseMin(a.position, pointwiseMin(b.position, c.position))
            let most = pointwiseMax(a.position, pointwiseMax(b.position, c.position))
            guard most.x >= first.x, most.y >= first.y, least.x <= last.x + 1, least.y <= last.y + 1 else { return nil }
            func tile(_ p: Position) -> SIMD2<Int> { SIMD2<Int>(p.clamped(lowerBound: first, upperBound: last)) &>> 5 }
            tileX = tile(least).x
            tileY = tile(least).y
            let right = tile(most).x, bottom = tile(most).y
            columns = right - tileX + 1
            var data = [Tile]()
            data.reserveCapacity(columns * (bottom - tileY + 1))
            for j in tileY...bottom {
                let y = weighted(gy, Double(j * 32) - a.position.y)
                for i in tileX...right {
                    let x = weighted(gx, Double(i * 32) - a.position.x)
                    let sum = IconProjection.round(x + y, 28)
                    let delta = weighted(sum, inverse)
                    data.append(Tile(Varying(IconProjection.round(Value(a.attribute) + delta, 28)), dx, dy))
                }
            }
            tiles = data
        }

        func sample(_ x: Int, _ y: Int) -> Quad? {
            let p = Position(Double(x) + 0.5, Double(y) + 0.5)
            guard ab.contains(p), bc.contains(p), ca.contains(p) else { return nil }
            let column = (x >> 5) - tileX, row = (y >> 5) - tileY
            guard column >= 0, column < columns, row >= 0, row * columns < tiles.count else { return nil }
            let tile = tiles[row * columns + column]
            // Signed alignment shifts truncate the two products at the
            // even lane separately from the one-pixel steps.
            let u = (tile.dx * (Double(x & 30) + 0.5)).rounded(.down)
            let w = (tile.dy * (Double(y & 30) + 0.5)).rounded(.down)
            let start = tile.base + (u + w) * tile.unit
            let dx = tile.stepX, dy = tile.stepY
            let v = start + (x & 1 == 0 ? .zero : dx) + (y & 1 == 0 ? .zero : dy)
            func narrow(_ w: Value) -> Varying {
                Varying(IconShaderMath.interpolate(w.x), IconShaderMath.interpolate(w.y),
                        IconShaderMath.interpolate(w.z), IconShaderMath.interpolate(w.w))
            }
            return Quad(center: narrow(v), horizontal: narrow(x & 1 == 0 ? v + dx : v - dx),
                        vertical: narrow(y & 1 == 0 ? v + dy : v - dy))
        }
    }

    private let triangles: [Triangle]
    private let origin: SIMD2<Int>

    // The guard band clips a primitive in homogeneous coordinates. Its
    // reciprocal has one fewer interval bit than the setup unit's 1/area.
    // Average the two endpoint tangents at the midpoint of each interval.
    private static let clipControls: [Int64] = (127...256).map { i in
        let l = Double(i), r = l + 1
        let left = (l - 0.5) / (l * l)
        let right = (r + 0.5) / (r * r)
        return Int64(((left + right) * 0x1p31).rounded())
    }

    private static func clipInverse(_ value: Float) -> Float {
        guard value.isNormal else { return 1 / value }
        let i = Int(value.significandBitPattern >> 16)
        let t = Int64(value.significandBitPattern & 65535)
        let l = clipControls[i], m = clipControls[i + 1], r = clipControls[i + 2]
        let square = (product(t, t, dropping: 12) + (22 << 12)) >> 17
        let linear = product(t, 2 * (m - l), dropping: 10)
        let curve = product(square, l + r - 2 * m, dropping: 10)
        let inverse = (((l + m) << 16) + linear + 2 * curve + (142 << 10)) >> 18
        return Float(sign: .plus, exponent: -value.exponent - 24, significand: Float(inverse))
    }

    private static func clipProduct(_ a: Float, _ b: Float) -> Float {
        if a == 0 || b == 0 { return 0 }
        guard a.isFinite, b.isFinite else { return a * b }
        let x = Int64(0x800000 | a.significandBitPattern)
        let y = Int64(0x800000 | b.significandBitPattern)
        let v = product(x, y, dropping: 18) + (17 << 18)
        let shift = v >= 1 << 47 ? 24 : 23
        return Float(sign: a.sign == b.sign ? .plus : .minus,
                     exponent: a.exponent + b.exponent - 46 + shift, significand: Float(v >> shift))
    }

    // Clip barycentric weights, evaluating each plane from the original
    // triangle. Dividing the edge weights before forming the numerator
    // loses low bits at intersections of two clip planes.
    private static func clipped(_ positions: [Point], _ values: [Varying], odd: Bool,
                                viewport: Point) -> [Vertex] {
        typealias Weights = SIMD3<Float>
        var polygon: [Weights] = [Weights(1, 0, 0), Weights(0, 1, 0), Weights(0, 0, 1)]
        func dot(_ v: Weights, _ q: Weights, alternate: Bool = false) -> Float {
            let a = clipProduct(v.x, q.x), b = clipProduct(v.y, q.y), c = clipProduct(v.z, q.z)
            return alternate ? (a + c) + b : (a + b) + c
        }
        for plane in [1, 3, 2, 0] {
            let axis = plane & 1
            let sign: Float = plane < 2 ? 1 : -1
            let distances = Weights(positions[0][axis], positions[1][axis], positions[2][axis]) * sign + 1.5
            guard var a = polygon.last else { return [] }
            var da = dot(a, distances)
            var output = [Weights]()
            for b in polygon {
                let db = dot(b, distances)
                if (da < 0) != (db < 0) {
                    let inv = clipInverse(abs(da) + abs(db))
                    var w = Weights.zero
                    for k in 0..<3 {
                        let top = clipProduct(a[k], abs(db)) + clipProduct(b[k], abs(da))
                        w[k] = clipProduct(top, inv)
                    }
                    output.append(w)
                }
                if db >= 0 { output.append(b) }
                a = b
                da = db
            }
            polygon = output
        }
        // Keep the strip's provoking vertex last in the attribute sum.
        return polygon.map { w in
            var p = Point.zero, v = Varying.zero
            for k in 0..<2 {
                let q = Weights(positions[0][k], positions[1][k], positions[2][k])
                p[k] = dot(w, q)
            }
            for k in 0..<4 {
                let q = Weights(values[0][k], values[1][k], values[2][k])
                v[k] = dot(w, q, alternate: odd)
            }
            let screen = (p + 1) * (viewport * 0.5)
            let snapped = (Position(screen) * 256).rounded(.toNearestOrEven) / 256
            return Vertex(position: snapped, attribute: v)
        }
    }

    // Shared render targets round both dimensions up to a 32-pixel tile.
    // The content stays anchored at the upper left of the allocated surface.
    init(maskCenter center: Point, side: Float, aspect: Float, origin: SIMD2<Int>, extent: SIMD2<Int>) {
        let viewport = (extent &+ SIMD2(repeating: 31)) & SIMD2(repeating: -32)
        let inverse = 2 / Point(viewport)
        let scale = side * inverse
        let offset = center - Point(origin) - side * 0.5
        let translation = Point(repeating: -1).addingProduct(offset, inverse)
        self.origin = origin
        let corners: [Point] = [Point(1, 0), .zero, .one, Point(0, 1)]
        let positions = corners.map { translation + $0 * scale }
        let values = corners.map { Varying(($0.x - 0.5) * aspect, $0.y - 0.5, 0, 0) }
        triangles = Self.fan(positions, values, viewport: Point(viewport))
    }

    private init(_ triangles: [Triangle]) {
        self.triangles = triangles
        origin = .zero
    }

    /// Each chord of a path covers the area up to the right edge of all the
    /// control points, which can be far outside the surface. A chord inside
    /// the guard band keeps constant varyings and needs no interpolation.
    static func chord(_ values: [Varying], from lo: Point, to hi: Point, viewport: SIMD2<Int>) -> [IconProjection]? {
        let inverse = 2 / Point(viewport)
        let corners = [Point(hi.x, lo.y), lo, hi, Point(lo.x, hi.y)]
        let positions = corners.map { Point(repeating: -1).addingProduct($0, inverse) }
        guard positions.contains(where: { max(abs($0.x), abs($0.y)) > 1.5 }) else { return nil }
        return values.map {
            IconProjection(fan(positions, Array(repeating: $0, count: 4), viewport: Point(viewport)))
        }
    }

    private static func fan(_ positions: [Point], _ values: [Varying], viewport: Point) -> [Triangle] {
        var result = [Triangle]()
        for i in 0...1 {
            let polygon = clipped(Array(positions[i...i + 2]), Array(values[i...i + 2]),
                                  odd: i == 1, viewport: viewport)
            guard polygon.count >= 3 else { continue }
            // Coincident boundary vertices can still carry different varyings.
            // Keep the triangle fan order through setup, including zero-area ears.
            let pivot: Int
            if positions[1] == -positions[2] {
                pivot = polygon.count.isMultiple(of: 2) ? polygon.count - 1 : 0
            } else {
                pivot = polygon.indices.min { polygon[$0].position.x < polygon[$1].position.x }!
            }
            for j in 1..<(polygon.count - 1) {
                let vertices = [polygon[pivot], polygon[(pivot + j) % polygon.count],
                                polygon[(pivot + j + 1) % polygon.count]]
                if let t = Triangle(vertices, to: SIMD2<Int>(viewport)) { result.append(t) }
            }
        }
        return result
    }

    init(positions: [Point], values: [Point], origin: SIMD2<Int>, width: Int, height: Int) {
        self.origin = origin
        let strip = [1, 0, 2, 3].map { i in
            let p = (Position(positions[i]) * 256).rounded(.toNearestOrEven) / 256
            return Vertex(position: p, attribute: Varying(values[i].x, values[i].y, 0, 0))
        }
        triangles = (0...1).compactMap { i in
            Triangle(Array(strip[i...i + 2]), from: Self.visible(from: origin), to: SIMD2(width, height) &- origin)
        }
    }

    init(center: Point, size: Point, inset: Point, origin: SIMD2<Int>, limit: Int,
         aspect: Float = 1, gradientHeight: Float? = nil, direction: Point? = nil) {
        self.origin = origin
        let corners: [Point] = [.zero, Point(1, 0), .one, Point(0, 1)]
        let order = inset == .zero ? [1, 0, 2, 3] : [4, 0, 5, 1, 6, 2, 7, 3, 4, 0]
        let interior = (gradientHeight != nil || direction != nil) && inset != .zero ? [5, 4, 6, 7] : []
        let axis = gradientHeight.map { height in
            IconShaderMath.gradientAxis(Point(0, height)).y * (height * 0.5)
        }
        let strip = (order + interior).map { index -> Vertex in
            var q = corners[index & 3]
            if index >= 4 { q += (1 - 2 * q) * inset }
            var delta = (q - 0.5) * size
            if let direction {
                let side = Point(-direction.y, direction.x)
                delta = (side * delta.y).addingProduct(direction, Point(repeating: delta.x))
            }
            let p = center - Point(origin) + delta
            let position = (Position(p) * 256).rounded(.toNearestOrEven) / 256
            let local = (q - 0.5) * Point(aspect, 1)
            var value = Varying(local.x, local.y, delta.x, delta.y)
            if let axis, let height = gradientHeight {
                let clipY = (size.y / height).addingProduct(-2 * size.y / height, q.y)
                value.z = axis.addingProduct(-axis, clipY)
            }
            return Vertex(position: position, attribute: value)
        }
        let indices = Array(0..<(order.count - 2)) + (interior.isEmpty ? [] : [order.count, order.count + 1])
        triangles = indices.compactMap { i in
            Triangle(Array(strip[i...i + 2]), from: Self.visible(from: origin), to: SIMD2(limit, limit) &- origin)
        }
    }

    /// The first pixel of the canvas on a surface that can start far outside of it.
    private static func visible(from origin: SIMD2<Int>) -> SIMD2<Int> { pointwiseMax(.zero, .zero &- origin) }

    func sample(_ x: Int, _ y: Int) -> Quad? {
        let px = x - origin.x, py = y - origin.y
        guard min(x, y, px, py) >= 0 else { return nil }
        for triangle in triangles {
            if let value = triangle.sample(px, py) { return value }
        }
        return nil
    }
}
