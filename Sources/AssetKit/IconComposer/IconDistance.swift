import Foundation

/// Subpixel distance transform of a glass mask.
struct IconDistance {
    private typealias Color = IconColorPipeline
    typealias Point = SIMD2<Float>
    private let inset: Int
    private let n: Int
    private let tiles: Int

    private init(mask: [Float]) {
        let side = GlassRender.n
        // At the canvas boundary, the source extends over half the
        // encoded distance range. Interior shapes need only the one-pixel
        // derivative border if even the highlight blur stays inside.
        let margin = 35
        var nearEdge = false
        for y in 0..<side {
            let start = y * side
            let row = mask[start..<(start + side)]
            if y < margin || y >= side - margin {
                nearEdge = row.contains { $0 != 0 }
            } else {
                nearEdge = row.prefix(margin).contains { $0 != 0 } || row.suffix(margin).contains { $0 != 0 }
            }
            if nearEdge { break }
        }
        inset = nearEdge ? Int(ceil(Double(side) * 0.2)) + 1 : 1
        n = side + inset * 2
        tiles = (n + 15) / 16
    }

    private let empty = Point(repeating: 65504)

    // Bitmap glass follows the 50% contour. The fragment width is taken
    // over a 2×2 quad, so even a binary corner can have fractional coverage.
    static func addBitmap(_ alpha: [Float], to mask: inout [Float]) {
        let side = GlassRender.n
        let inset = Color.half(0.001)
        func distance(_ i: Int) -> Float { Color.half(Color.half(alpha[i]) - 0.5) }
        for i in alpha.indices {
            let d = distance(i)
            let x = i % side, y = i / side
            let dx = x == 0 || x == side - 1 ? inset : abs(Color.half(d - distance(i ^ 1)))
            let dy = y == 0 || y == side - 1 ? inset : abs(Color.half(d - distance(i ^ side)))
            let width = Color.half(dx + dy)
            if width == 0 {
                if d > 0 { mask[i] = 1 }
                continue
            }
            let a = min(1, max(0, Color.halfFMA(d, Color.half(1 / width), 0.5)))
            mask[i] = Color.halfFMA(mask[i], Color.half(1 - a), a)
        }
    }

    // Invert the area of a unit square on one side of a straight edge.
    // Search in normalized distance with a Float mantissa's worth of
    // subdivisions. Taking the covered side of the bracket before rounding
    // to half preserves the observed asymmetry at a rounding boundary.
    private static let offsets: [Float] = (0..<256).map { index in
        let slope = (Float(index >> 4) + 0.5) / 16
        let alpha = (Float(index & 15) + 0.5) / 16
        let length = (1 + slope * slope).squareRoot()
        let extent = (1 + slope) * 0.5
        var high = extent / length, low = -high
        for _ in 0..<Float.significandBitCount {
            let mid = (low + high) * 0.5
            let width = extent - abs(mid * length)
            let area = width < slope ? width * width / (2 * slope) : width - 0.5 * slope
            let coverage = mid >= 0 ? area : 1 - area
            if coverage > alpha { low = mid } else { high = mid }
        }
        return Color.half(low)
    }

    private func offset(alpha: Float, slope: Float) -> Float {
        func position(_ x: Float) -> Float {
            min(15, max(0, (x * 4096 - 128).rounded() / 256))
        }
        let x = position(alpha), y = position(slope)
        let left = Int(x), right = min(15, left + 1)
        let top = Int(y), bottom = min(15, top + 1)
        let u = x - Float(left), v = y - Float(top)
        return IconFilter.bilinear(Self.offsets[top * 16 + left], Self.offsets[top * 16 + right],
                                   Self.offsets[bottom * 16 + left], Self.offsets[bottom * 16 + right], u, v)
    }

    func padded(_ mask: [Float]) -> [Float] {
        let side = GlassRender.n
        var a = [Float](repeating: 0, count: n * n)
        for y in 0..<side {
            let i = (y + inset) * n + inset
            for x in 0..<side { a[i + x] = mask[y * side + x] }
        }
        // The source is clamped 0.2% in from the canvas boundary.
        func extend(_ i: Int, _ step: Int) {
            let v = IconFilter.linear(a[i + step], a[i + step * 2], 140.0 / 256)
            for x in -inset...1 { a[i + x * step] = v }
        }
        for y in inset..<(n - inset) {
            extend(y * n + inset, 1)
            extend((y + 1) * n - 1 - inset, -1)
        }
        for x in 0..<n {
            extend(inset * n + x, n)
            extend((n - 1 - inset) * n + x, -n)
        }
        return a
    }

    func seeds(_ alpha: [Float]) -> [Point] {
        var output = [Point](repeating: empty, count: n * n)
        for y in 0..<n {
            for x in 0..<n {
                let i = y * n + x
                let a = alpha[i]
                let top = y > 0, left = x > 0, bottom = y + 1 < n, right = x + 1 < n
                let tl = top && left ? alpha[i - n - 1] : 0
                let t = top ? alpha[i - n] : 0
                let tr = top && right ? alpha[i - n + 1] : 0
                let l = left ? alpha[i - 1] : 0
                let r = right ? alpha[i + 1] : 0
                let bl = bottom && left ? alpha[i + n - 1] : 0
                let b = bottom ? alpha[i + n] : 0
                let br = bottom && right ? alpha[i + n + 1] : 0
                if tl == br && t == b && tr == bl && l == r { continue }
                // The GPU accumulates the Sobel taps in different orders
                // across and down. Both subtractions round in half precision.
                var dx = Color.half(Color.half(-tl - 2 * l) + 2 * r)
                dx = Color.half(Color.half(Color.half(dx + tr) - bl) + br)
                var dy = Color.half(Color.half(-tl - 2 * t) - tr)
                dy = Color.half(Color.half(Color.half(dy + 2 * b) + bl) + br)
                let q = Color.halfFMA(dy, dy, Color.half(dx * dx))
                guard q > 15 || (q > 0.5 && a > Color.half(1 / 384) && a < Color.half(1 - 1 / 384)) else { continue }
                let inverse = Color.half(1 / q.squareRoot())
                let u = Color.half(dx * inverse), v = Color.half(dy * inverse)
                let slope = Color.half(min(abs(u), abs(v)) / max(abs(u), abs(v)))
                let d = offset(alpha: a, slope: slope)
                output[i] = Point(Color.half(d * u), Color.half(d * v))
            }
        }
        return output
    }

    @inline(__always)
    private func norm(_ p: Point) -> Float {
        (p.x * p.x).addingProduct(p.y, p.y)
    }

    private func refine(_ p: Point, x: Int, y: Int, source: [Point]) -> Point {
        let col = min(n - 1, max(0, x + Int(floorf(p.x + 0.5))))
        let row = min(n - 1, max(0, y + Int(floorf(p.y + 0.5))))
        let sample = source[row * n + col]
        let q = norm(sample)
        guard q > 0 else { return p }
        let t = Point(-sample.y, sample.x) * IconShaderMath.inverseRoot(q)
        let distance = -(p.x * t.x).addingProduct(p.y, t.y)
        guard abs(distance) < 1 else { return p }
        return Point(p.x.addingProduct(t.x, distance), p.y.addingProduct(t.y, distance))
    }

    /// Jump flooding keeps a vector relative to the current pixel. Resolve
    /// ties in sampling order, then quantize once after picking the winner.
    func propagate(_ source: [Point], step: Int, into output: inout [Point]) {
        let delta = Float(step), row = step * n
        for y in 0..<n {
            let above = y >= step, below = y + step < n
            for x in 0..<n {
                let i = y * n + x
                var p = source[i]
                var best = norm(p)
                func sample(_ index: Int, _ dx: Float, _ dy: Float) {
                    let candidate = source[index] + Point(dx, dy)
                    let q = norm(candidate)
                    if q < best { best = q; p = candidate }
                }
                let left = x >= step, right = x + step < n
                if above { sample(i - row, 0, -delta) }
                if left { sample(i - step, -delta, 0) }
                if right { sample(i + step, delta, 0) }
                if below { sample(i + row, 0, delta) }
                if above && left { sample(i - row - step, -delta, -delta) }
                if above && right { sample(i - row + step, delta, -delta) }
                if below && left { sample(i + row - step, -delta, delta) }
                if below && right { sample(i + row + step, delta, delta) }
                if step == 1 && best < 4 { p = refine(p, x: x, y: y, source: source) }
                output[i] = best < 1_000_000 ? Point(Color.half(p.x), Color.half(p.y)) : empty
            }
        }
    }

    func distances(_ a: [Float]) -> ([Float], [Float]) {
        var points = seeds(a)
        var next = [Point](repeating: empty, count: n * n)
        for shift in (0...7).reversed() {
            propagate(points, step: 1 << shift, into: &next)
            swap(&points, &next)
        }
        var centered = [Float](repeating: 0, count: n * n)
        var red = [Float](repeating: 0, count: GlassRender.count)
        for y in 0..<n {
            for x in 0..<n {
                let i = y * n + x
                let q = norm(points[i])
                let distance = q > 0 ? q * IconShaderMath.inverseRoot(q) : 0
                let scale: Float = a[i] < 0.5 ? -1 / 409.6 : 1 / 409.6
                let d = GlassRender.sat(Float(0.5).addingProduct(distance, scale))
                centered[i] = Color.half(d - 0.5)
                if x >= inset && x < n - inset && y >= inset && y < n - inset {
                    red[(y - inset) * GlassRender.n + x - inset] = Color.half(d)
                }
            }
        }
        return (red, centered)
    }

    // Two separable passes at sigma 3.5 give a smoothing radius of 3.5 * sqrt(2).
    private static let kernel = IconFilter.gaussian(sigma: 3.5, pairs: 4)

    // Only the two highlights use the smoothed field. Two seven-pixel
    // kernels and a one-pixel difference need a halo of fifteen pixels.
    // Marking the adjacent 16×16 tiles covers that halo on every pass.

    private func highlightTiles(_ red: [Float]) -> [Bool] {
        var active = [Bool](repeating: false, count: tiles * tiles)
        for i in red.indices {
            let d = (red[i] - 0.5) * 409.6
            guard d > 5 && d < 19 else { continue }
            let x = (i % GlassRender.n + inset) / 16, y = (i / GlassRender.n + inset) / 16
            for row in max(y - 1, 0)...min(y + 1, tiles - 1) {
                for col in max(x - 1, 0)...min(x + 1, tiles - 1) {
                    active[row * tiles + col] = true
                }
            }
        }
        return active
    }

    private func blur(_ input: [Float], horizontal: Bool, tiles active: [Bool], into output: inout [Float]) {
        let stride = horizontal ? 1 : n
        let taps = Self.kernel
        for y in 0..<n {
            let row = y / 16 * tiles
            for x in 0..<n {
                guard active[row + x / 16] else { continue }
                let i = y * n + x
                let p = horizontal ? x : y
                var sum: Float = 0
                for j in 0..<4 {
                    let tap = taps[j]
                    let before = i - min(2 * j, p) * stride
                    let after = i + min(2 * j, n - 1 - p) * stride
                    let left = before - (p > 2 * j ? stride : 0)
                    let right = after + (p + 2 * j < n - 1 ? stride : 0)
                    let a = IconFilter.linear(input[before], input[left], tap.fraction)
                    let b = IconFilter.linear(input[after], input[right], tap.fraction)
                    sum.addProduct(a + b, tap.weight)
                }
                output[i] = Color.half(sum)
            }
        }
    }

    func normals(_ input: [Float], red: [Float]) -> [Point] {
        let active = highlightTiles(red)
        var field = input
        var next = [Float](repeating: 0, count: n * n)
        for _ in 0..<2 {
            blur(field, horizontal: true, tiles: active, into: &next)
            blur(next, horizontal: false, tiles: active, into: &field)
        }
        var output = [Point](repeating: .zero, count: GlassRender.count)
        for y in inset..<(n - inset) {
            for x in inset..<(n - inset) {
                let i = y * n + x
                let j = (y - inset) * GlassRender.n + x - inset
                let d = (red[j] - 0.5) * 409.6
                guard d > 5 && d < 19 else { continue }
                let gx = Color.half(field[i + 1] - field[i - 1])
                let gy = Color.half(field[i + n] - field[i - n])
                let q = norm(Point(gx, gy))
                guard q > 0 else { continue }
                let scale = IconShaderMath.inverseRoot(q) * 0.5
                func component(_ g: Float) -> Float {
                    let encoded = Color.half(Float(0.5).addingProduct(g, scale))
                    return Color.half(1 - 2 * encoded)
                }
                output[j] = Point(component(gx), component(gy))
            }
        }
        return output
    }

    struct Cache {
        // Color and appearance can change without altering a layer's mask.
        // Limit retention to the first few masks per icon compilation.
        private var fields: [(mask: [Float], field: IconGlass)] = []

        mutating func field(_ mask: [Float]) -> IconGlass {
            if let known = fields.first(where: { $0.mask == mask }) { return known.field }
            let grid = IconDistance(mask: mask)
            let (red, centered) = grid.distances(grid.padded(mask))
            let field = IconGlass(red: red, normal: grid.normals(centered, red: red))
            if fields.count < 4 { fields.append((mask, field)) }
            return field
        }
    }
}
