import Foundation

/// A straight stroke is a transformed box. A chain of segments shares the
/// vertices at its joins.
struct IconStroke {
    typealias Point = SIMD2<Float>
    private typealias Color = IconColorPipeline
    enum Cap: String { case butt, round, square }
    enum Join: String { case miter, round, bevel }
    let joints: [Point]
    let closed: Bool
    let radius: Float
    let cap: Cap
    let join: Join
    let miterLimit: Float
    /// The bounds as RenderBox finds them.
    let frame: SIMD4<Float>
    /// The bounds with every tip of a corner. Those the frame leaves out are
    /// still drawn as far as the layer reaches.
    let area: SIMD4<Float>
    /// RenderBox makes a box only of a line within this range.
    let isSegment: Bool
    static let reach: Float = 32767

    /// Whether the outline is a box to CoreGraphics. Square ends add points.
    var isBox: Bool { isSegment && cap == .butt && (joints[0].x == joints[1].x || joints[0].y == joints[1].y) }

    /// Where RenderBox expects a stroke to reach. For a single line that is
    /// more than it covers.
    var bounds: SIMD4<Float> {
        guard isSegment else { return frame }
        let r = radius * (cap == .square ? 1.4142135 : 1), a = pointwiseMin(joints[0], joints[1]) - r
        return SIMD4(lowHalf: a, highHalf: pointwiseMax(joints[0], joints[1]) + r - a)
    }

    // An oblique segment is rasterized as a rotated rectangle. Project
    // its one-pixel antialiasing margin onto the two device axes.
    var projectedMargin: Float {
        guard isSegment else { return 0 }
        let d = joints[1] - joints[0]
        guard d.x != 0, d.y != 0 else { return 0 }
        return (abs(d.x) + abs(d.y)) / sqrtf((d * d).sum())
    }

    init?(points: [Point], width: Float, closed: Bool, miterLimit: Float, join: Join = .miter, cap: Cap = .butt) {
        var joints = Self.distinct(points)
        if closed, joints.count > 1, joints.last == joints[0] { joints.removeLast() }
        guard joints.count > 1, width > 0 else { return nil }
        // Wider ones cover the same pixels, but lose their edges to rounding.
        let r = min(width, 1e6) / 2, count = points.count
        var directions: [Point] = []
        for i in 0..<(closed ? count : count - 1) {
            let delta = points[(i + 1) % count] - points[i]
            let length = sqrtf((delta * delta).sum())
            guard length > 0 || delta == .zero, length.isFinite else { return nil }
            directions.append(length > 0 ? delta / length : .zero)
        }
        var lo = points[0], hi = lo, low = lo, high = lo, tips = lo, tops = lo
        func include(_ p: Point, _ direction: Point) {
            let d = Point(r * abs(direction.y), r * abs(direction.x))
            lo = pointwiseMin(lo, p - d)
            hi = pointwiseMax(hi, p + d)
        }
        for (i, p) in points.enumerated() {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
            if !closed, i == 0 || i == count - 1 {
                let d = directions[i == 0 ? 0 : i - 1]
                include(p, d)
                // A single line stays in its rotated box, whatever its ends.
                if cap == .square || (cap == .round && count == 2) { include(p + (i == 0 ? -d : d) * r, d) }
                else if cap == .round { include(p, .one) }
                continue
            }
            let a = directions[(i + count - 1) % count], b = directions[i], cosine = (a * b).sum()
            if join == .bevel {
                include(p, a)
                include(p, b)
                continue
            }
            include(p, .one)
            // RenderBox leaves out the tip of a right angle and of a corner
            // that is in the path twice.
            if abs(cosine) > 1e-5, Self.join(join, from: a, to: b, limit: miterLimit) == .miter {
                include(p, (a + b) / (1 + cosine))
            }
        }
        for i in joints.indices where join == .miter && (closed || (i > 0 && i < joints.count - 1)) {
            let p = joints[i], u = p - joints[(i + joints.count - 1) % joints.count], v = joints[(i + 1) % joints.count] - p
            let a = u / sqrtf((u * u).sum()), b = v / sqrtf((v * v).sum())
            guard Self.join(join, from: a, to: b, limit: miterLimit) == .miter else { continue }
            let sum = (a + b) / (1 + (a * b).sum()) * r, d = pointwiseMax(Point(sum.y, sum.x), -Point(sum.y, sum.x))
            tips = pointwiseMin(tips, p - d)
            tops = pointwiseMax(tops, p + d)
        }
        self.joints = closed ? joints + [joints[0]] : joints
        self.closed = closed
        self.radius = r
        self.cap = cap
        self.join = join
        self.miterLimit = miterLimit
        frame = .init(lowHalf: lo, highHalf: hi - lo)
        tips = pointwiseMin(lo, tips)
        area = .init(lowHalf: tips, highHalf: pointwiseMax(hi, tops) - tips)
        isSegment = count == 2 && !closed && max(-low.min(), high.max()) <= Self.reach
    }

    static func distinct(_ points: [Point]) -> [Point] {
        points.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
    }

    /// A miter past its limit is a bevel. Where a line hardly bends, all but
    /// bevels are round.
    private static func join(_ join: Join, from a: Point, to b: Point, limit: Float) -> Join {
        guard join == .miter else { return join }
        let cosine = (a * b).sum()
        return cosine > 0.99 ? .round : (cosine + 1) * limit * limit < 2 ? .bevel : .miter
    }

    private static func smooth(_ value: Float, opacity: Float = 1) -> Float {
        let t = Color.half(GlassRender.sat(value))
        return Color.half(Color.half(Color.half(t * t) * opacity) * Color.half(3 - 2 * t))
    }

    func raster(scale: Float, offset: Point, width: Int, height: Int, origin: SIMD2<Int>) -> [Float] {
        var r = radius * scale
        var result = [Float](repeating: 0, count: width * height)
        if isSegment {
            // A line thinner than a pixel is drawn a pixel wide, with its
            // width as the opacity.
            let opacity = r < 0.5 ? Color.half(2 * r) : 1
            r = max(r, 0.5)
            let p = joints[0] * scale + offset, q = joints[1] * scale + offset
            let axis = q - p, distance = sqrtf((axis * axis).sum())
            guard distance > 0 else { return result }
            let length = cap == .butt ? distance : distance + 2 * r
            // The stroke is a rotated rectangle. Its antialiasing strip
            // and solid interior have independent interpolation planes.
            let size = Point(length + 2, 2 * r + 2)
            let inverse = IconShaderMath.primitiveInverse(size.y)
            let aspect = size.x * inverse
            let corner = cap == .round ? r * 0.29289323 : 0
            let amount: Float = length * r * 2 > 4096 * scale && min(length, 2 * r) > 2 * (corner + 1) ? (corner + 2) / size.y : 0
            let inset = Point(amount * IconShaderMath.reciprocal(aspect), amount)
            let projection = IconProjection(center: (p + q) * 0.5, size: size, inset: inset, origin: origin,
                                            limit: max(width, height), aspect: aspect, direction: axis / distance)
            let radii = Point(length * 0.5, r) * inverse, straight = distance * 0.5 * inverse
            func edge(_ v: SIMD4<Float>) -> Float {
                cap == .round ? IconShaderMath.radialDistance(max(abs(v.x) - straight, 0), v.y, radius: radii.y)
                    : max(abs(v.x) - radii.x, abs(v.y) - radii.y)
            }
            // How much of a pixel a box covers along one of its axes.
            func overlap(_ v: Float, _ pixel: Float, _ radius: Float) -> Float {
                max(0, min(v.addingProduct(pixel, 0.5), radius) - max(v.addingProduct(-pixel, 0.5), -radius))
            }
            // A thin box is measured by its area. The distance to the
            // nearest edge doesn't tell the two sides of a line apart.
            // Its sides are scaled by the estimated reciprocal of the length.
            let unit = SIMD2<Double>(axis * IconShaderMath.primitiveInverse(distance))
            let side = Double(min(length, 2 * r)), isThin = side * side * (unit * unit).sum() < 6.25
            for y in 0..<height {
                for x in 0..<width {
                    guard let quad = projection.sample(x, y) else { continue }
                    if isThin {
                        let v = quad.center, a = quad.horizontal, b = quad.vertical
                        let u = abs(a.x - v.x) + abs(b.x - v.x), w = abs(a.y - v.y) + abs(b.y - v.y)
                        let area = overlap(v.x, u, radii.x) * overlap(v.y, w, radii.y)
                        let share = GlassRender.sat(area * IconShaderMath.reciprocal(u * w))
                        result[y * width + x] = Color.half(Color.half(share) * opacity)
                        continue
                    }
                    let d = edge(quad.center)
                    let f = Color.half(abs(edge(quad.horizontal) - d) + abs(edge(quad.vertical) - d))
                    result[y * width + x] = f == 0 ? (d < 0 ? opacity : 0)
                        : Self.smooth(IconShaderMath.coverageRamp(d, width: f), opacity: opacity)
                }
            }
            return result
        }
        let aa = 1 / scale
        let extent = radius + aa * 0.5, reach = max(radius, aa * 0.5)
        let shift = (offset - Point(origin)) / scale
        func dot(_ a: Point, _ b: Point) -> Float { (a.x * b.x).addingProduct(a.y, b.y) }
        func normal(_ v: Point) -> Point { Point(-v.y, v.x) }
        func unit(_ v: Point) -> Point { v * IconShaderMath.inverseRoot(dot(v, v)) }

        // Line and join coverage accumulate independently in the same mask.
        // Each quad carries its own local distance coordinates through setup.
        func rasterize(_ p: Point, _ deltas: [Point], _ values: [Point], distance: (Point) -> Float) {
            let positions = deltas.map { (p + $0) * scale }
            var xl = width, xr = 0, yl = height, yr = 0
            for point in positions {
                // Far beyond the canvas, but within the range of Int.
                let q = point.clamped(lowerBound: Point(repeating: -0x1p24), upperBound: Point(repeating: 0x1p24))
                xl = min(xl, Int(floorf(q.x)) + origin.x)
                xr = max(xr, Int(ceilf(q.x)) + origin.x)
                yl = min(yl, Int(floorf(q.y)) + origin.y)
                yr = max(yr, Int(ceilf(q.y)) + origin.y)
            }
            guard xl < width, xr > 0, yl < height, yr > 0 else { return }
            let quad = IconProjection(positions: positions, values: values, origin: origin, width: width, height: height)
            for y in max(0, yl)..<min(height, yr) {
                for x in max(0, xl)..<min(width, xr) {
                    let i = y * width + x
                    guard result[i] < 1, let v = quad.sample(x, y)?.center else { continue }
                    let d = distance(Point(v.x, v.y))
                    let coverage = Self.smooth((aa * 0.5 - d) * scale)
                    result[i] = max(result[i], coverage)
                }
            }
        }

        let chain = Self.distinct(joints.map { $0 + shift })
        let segments = zip(chain, chain.dropFirst()).map { p, q -> (length: Float, axis: Point) in
            let delta = q - p, square = dot(delta, delta), inverse = IconShaderMath.inverseRoot(square)
            return (square * inverse, delta * inverse)
        }
        // Lines of up to half a pixel have round joins only.
        let given = r > 0.25 ? join : .round
        let joins = segments.indices.map { i in
            Self.join(given, from: segments[i].axis, to: segments[(i + 1) % segments.count].axis, limit: miterLimit)
        }
        for (i, segment) in segments.enumerated() {
            let p = chain[i], q = chain[i + 1], axis = segment.axis, side = normal(axis)
            let low = !closed && i == 0, high = !closed && i == segments.count - 1
            let last = (i + segments.count - 1) % segments.count, after = (i + 1) % segments.count
            var length = segment.length
            let trimStart = low && cap == .butt && length > aa
            if trimStart { length -= aa }
            if high && cap == .butt && length > aa { length -= aa }
            let start = trimStart ? p + axis * aa : p
            let base = side * extent
            func corner(atEnd: Bool, _ sign: Float) -> Point {
                let isCap = atEnd ? high : low, isRound = joins[atEnd ? i : last] == .round
                let neighbor = segments[atEnd ? after : last].axis
                if !isCap, isRound, dot(neighbor, axis) > 0 {
                    // Up to a right angle, the two lines meet in the middle.
                    let middle = normal(unit(axis + neighbor))
                    let across = middle * (sign * (extent / dot(side, middle)))
                    return across.addingProduct(axis, Point(repeating: atEnd ? length + aa * 0.5 : -aa * 0.5))
                }
                let more = isCap || isRound ? extent : 0
                return (base * sign).addingProduct(axis, Point(repeating: atEnd ? length + more : -more))
            }
            let corners = [corner(atEnd: false, -1), corner(atEnd: true, -1), corner(atEnd: true, 1), corner(atEnd: false, 1)]
            rasterize(start, corners, corners.map { Point(dot($0, axis), dot($0, side)) }) { sample in
                var d = abs(sample.y)
                if sample.x < 0 || sample.x > length {
                    let past = abs(min(sample.x, length - sample.x))
                    switch (sample.x > length * 0.5 ? high : low) ? cap : .round {
                    case .butt: d = max(reach + past - aa, d)
                    case .square: d = max(past, d)
                    case .round: d = sqrtf((past * past).addingProduct(d, d))
                    }
                }
                return d - reach
            }

            guard !high, joins[i] != .round else { continue }
            let next = segments[after].axis
            let turn = dot(normal(next), axis)
            let sign: Float = turn > 0 ? 1 : -1
            let a = side * (sign * radius), b = normal(next) * (sign * radius)
            let u1 = axis * -sign, u2 = next * -sign
            if joins[i] == .bevel {
                guard a != b else { continue }
                let c = unit(a - b) * sign, inner = Point(repeating: sign * -aa), outer = Point(repeating: sign * extent)
                let quad = [(side * inner).addingProduct(inner, normal(next)), (side * outer).addingProduct(inner, normal(next)),
                            (side * outer).addingProduct(outer, normal(next)), (side * inner).addingProduct(outer, normal(next))]
                rasterize(q, quad, quad) { sample in
                    max(dot(normal(u1), a - sample), dot(normal(u2), b - sample), dot(normal(c), a - sample))
                }
                continue
            }
            guard abs(turn) >= 0.05 else { continue }
            let denom = dot(normal(u2), u1)
            let offset = dot(normal(a - b), u2) * (IconShaderMath.reciprocal(abs(denom)) * sign)
            let tip = a.addingProduct(u1, Point(repeating: offset))
            let extra = normal(unit(axis + next)) * (sign * aa)
            let quad = [-extra, side * (sign * extent), tip + extra, normal(next) * (sign * extent)]
            rasterize(q, quad, quad) { sample in
                max(dot(normal(u1), a - sample), dot(normal(u2), b - sample))
            }
        }
        if r < 0.5 {
            let alpha = Color.half(2 * r)
            for i in result.indices { result[i] = Color.half(result[i] * alpha) }
        }
        return result
    }
}
