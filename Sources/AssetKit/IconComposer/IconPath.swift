import Foundation

/// Ordinary paths are subdivided in surface pixels. Cached glyphs keep
/// their control points in font units until vertex evaluation.
struct IconPath {
    typealias Point = SIMD2<Float>
    private typealias Color = IconColorPipeline
    struct Curve {
        let start, first, second, end: Point
        let isLine: Bool
        var quadraticControl: Point?
    }

    private(set) var curves: [Curve] = []
    private var contours: [Int] = []
    private var position = Point.zero
    private var initial = Point.zero
    var scale = Point.one
    var translation = Point.zero
    var fontSize: Float?
    /// Drawn by CoreGraphics instead of RenderBox.
    var isBitmap = false

    // Fill uses the nonzero winding of all subpaths. Keep a point list
    // only when the stroke can use the existing straight-line tessellator.
    // The box holds every point, as CGPathGetBoundingBox counts them: control
    // points, too, and a move that nothing follows.
    static func parse(_ text: String, commands: Bool)
        -> (fill: IconPath, points: [Point]?, closed: Bool, box: SIMD4<Double>)? {
        typealias Position = SIMD2<Double>
        let scan = Scanner(string: text)
        scan.locale = Locale(identifier: "en_US_POSIX")
        scan.charactersToBeSkipped = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ","))
        var path = IconPath()
        var points: [Point]? = []
        var command: Character = commands ? " " : "L"
        var started = false, closed = false
        var previous = Position.zero, initial = Position.zero, moved: Position?
        var cubicControl: Position?, quadraticControl: Position?
        var low = Position(repeating: .infinity), high = -low
        func include(_ p: Position) {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        /// Coordinates are added up in Double. RenderBox takes the result as Float.
        func isValid(_ p: Position) -> Bool { Float(p.x).isFinite && Float(p.y).isFinite }
        func point(relativeTo origin: Position) -> Position? {
            guard let x = scan.scanDouble(), let y = scan.scanDouble() else { return nil }
            let p = origin + Position(x, y)
            return isValid(p) ? p : nil
        }
        scanning: while !scan.isAtEnd {
            if commands {
                let index = scan.currentIndex
                if let op = scan.scanCharacter(), op.isLetter { command = op }
                else { scan.currentIndex = index }
            }
            let origin = command.isLowercase ? previous : .zero
            let move = command == "M" || command == "m"
            guard started || move || !commands else { return nil }
            var nextCubic: Position?, nextQuadratic: Position?
            if closed && !move {
                // A command following Z starts at the last contour's origin.
                guard command != " " else { return nil }
                path.move(Point(previous))
                points = nil
                closed = false
            }
            if !move, let start = moved {
                include(start)
                moved = nil
            }
            switch command {
            case "M", "m", "L", "l", "H", "h", "V", "v":
                let end: Position
                switch command {
                case "H", "h":
                    guard let x = scan.scanDouble() else { return nil }
                    end = Position(origin.x + x, previous.y)
                case "V", "v":
                    guard let y = scan.scanDouble() else { return nil }
                    end = Position(previous.x, origin.y + y)
                default:
                    guard let p = point(relativeTo: origin) else {
                        // The last of an odd number of coordinates is ignored.
                        guard !commands, started, scan.isAtEnd else { return nil }
                        break scanning
                    }
                    end = p
                }
                guard isValid(end) else { return nil }
                if move || !started {
                    if started {
                        path.close()
                        points = nil
                    }
                    path.move(Point(end))
                    initial = end
                    moved = end
                    started = true
                    closed = false
                    command = command == "m" ? "l" : "L"
                } else {
                    path.line(Point(end))
                    include(end)
                }
                points?.append(Point(end))
                previous = end
            case "C", "c", "S", "s":
                let a: Position
                if command == "C" || command == "c" {
                    guard let first = point(relativeTo: origin) else { return nil }
                    a = first
                } else {
                    a = cubicControl.map { previous + (previous - $0) } ?? previous
                }
                guard isValid(a), let b = point(relativeTo: origin), let end = point(relativeTo: origin) else { return nil }
                path.cubic(Point(a), Point(b), Point(end))
                [a, b, end].forEach(include)
                previous = end
                nextCubic = b
                points = nil
            case "Q", "q", "T", "t":
                let control: Position
                if command == "Q" || command == "q" {
                    guard let c = point(relativeTo: origin) else { return nil }
                    control = c
                } else {
                    control = quadraticControl.map { previous + (previous - $0) } ?? previous
                }
                guard isValid(control), let end = point(relativeTo: origin) else { return nil }
                path.quadratic(Point(control), Point(end))
                [control, end].forEach(include)
                previous = end
                nextQuadratic = control
                points = nil
            case "Z", "z":
                path.close()
                previous = initial
                closed = true
                command = " "
            default: return nil
            }
            cubicControl = nextCubic
            quadraticControl = nextQuadratic
        }
        if started && !closed { path.close() }
        if let moved { include(moved) }
        return (path, points, closed, started ? SIMD4(lowHalf: low, highHalf: high - low) : .zero)
    }

    mutating func move(_ point: Point) {
        if contours.last != curves.count { contours.append(curves.count) }
        initial = point
        position = point
    }

    mutating func line(_ p: Point) {
        guard position != p else { return }
        let d = (p - position) / 3
        curves.append(Curve(start: position, first: position + d, second: p - d, end: p, isLine: true))
        position = p
    }

    mutating func quadratic(_ c: Point, _ p: Point) {
        let third = 1 / Float(3)
        curves.append(Curve(start: position, first: (position + 2 * c) * third,
                            second: (p + 2 * c) * third, end: p, isLine: false, quadraticControl: c))
        position = p
    }

    mutating func cubic(_ a: Point, _ b: Point, _ end: Point) {
        curves.append(Curve(start: position, first: a, second: b, end: end, isLine: false))
        position = end
    }

    mutating func close() { line(initial) }

    /// Glyphs as an ordinary path, in the units of the drawing.
    var unscaled: IconPath {
        func map(_ p: Point) -> Point { translation.addingProduct(p, scale) }
        var result = self
        result.curves = curves.map { c in
            Curve(start: map(c.start), first: map(c.first), second: map(c.second), end: map(c.end),
                  isLine: c.isLine, quadraticControl: c.quadraticControl.map(map))
        }
        result.scale = .one
        result.translation = .zero
        result.fontSize = nil
        return result
    }

    // The mask uses reversed contours. Keep the closing line last, and
    // reverse before subdivision so the same points are used for rounding.
    func reversedGlyph() -> IconPath {
        var result = self
        result.curves.removeAll(keepingCapacity: true)
        for (start, end) in zip(contours, contours.dropFirst() + [curves.count]) where end > start {
            let last = curves[end - 1]
            let close = last.isLine && last.end == curves[start].start
            let limit = close ? end - 1 : end
            func append(_ c: Curve) {
                result.curves.append(Curve(start: c.end, first: c.second, second: c.first, end: c.start,
                                           isLine: c.isLine, quadraticControl: c.quadraticControl))
            }
            for c in curves[start..<limit].reversed() { append(c) }
            if close { append(last) }
        }
        return result
    }

    /// The box of all points, without a move that nothing follows.
    var box: SIMD4<Float>? {
        guard let first = curves.first else { return nil }
        var lo = first.start, hi = first.start
        for c in curves {
            for p in [c.start, c.end] + (c.isLine ? [] : c.quadraticControl.map { [$0] } ?? [c.first, c.second]) {
                lo = pointwiseMin(lo, p)
                hi = pointwiseMax(hi, p)
            }
        }
        return SIMD4(lowHalf: lo, highHalf: hi - lo)
    }

    // RenderBox asks for the bounds of the filled path. A Bézier control
    // point can be outside the shape, so include interior extrema instead.
    var fillFrame: SIMD4<Float>? {
        guard let first = curves.first else { return nil }
        var lo = first.start, hi = first.start
        for c in curves {
            for axis in 0...1 {
                lo[axis] = min(lo[axis], c.start[axis], c.end[axis])
                hi[axis] = max(hi[axis], c.start[axis], c.end[axis])
                if c.isLine { continue }
                let p = Double(c.start[axis]), a = Double(c.first[axis])
                let b = Double(c.second[axis]), q = Double(c.end[axis])
                let u = a - p, v = b - a, w = q - b
                let quadratic = u - 2 * v + w
                let linear = v - u
                func include(_ t: Double) {
                    guard t > 0 && t < 1 else { return }
                    let value = Float(p + t * (3 * u + t * (3 * linear + t * quadratic)))
                    lo[axis] = min(lo[axis], value)
                    hi[axis] = max(hi[axis], value)
                }
                // The derivative divided by three is quadratic*t² + 2*linear*t + u.
                if quadratic == 0 {
                    if linear != 0 { include(-u / (2 * linear)) }
                } else {
                    let discriminant = linear * linear - quadratic * u
                    if discriminant >= 0 {
                        let root = -linear - copysign(discriminant.squareRoot(), linear)
                        include(root / quadratic)
                        if root != 0 { include(u / root) }
                    }
                }
            }
        }
        return SIMD4(lo.x, lo.y, hi.x - lo.x, hi.y - lo.y)
    }

    var frame: SIMD4<Float>? {
        guard let first = curves.first else { return nil }
        var lo = first.start, hi = first.start
        for c in curves {
            for p in [c.start, c.first, c.second, c.end] {
                lo = Point(min(lo.x, p.x), min(lo.y, p.y))
                hi = Point(max(hi.x, p.x), max(hi.y, p.y))
            }
        }
        let a = translation + scale * lo
        let b = translation + scale * hi
        return SIMD4(min(a.x, b.x), min(a.y, b.y), abs(b.x - a.x), abs(b.y - a.y))
    }

    private func segments(scale s: Float, offset: Point, _ emit: (Point, Point) -> Void) {
        let factor = scale * s
        let shift = translation * s + offset
        let cached = fontSize != nil
        let flatness: Float
        if let size = fontSize {
            // The glyph cache groups sizes by the exponent from frexp.
            let bucket = Float(sign: .plus, exponent: min(size * s, .greatestFiniteMagnitude).exponent + 1, significand: 1)
            flatness = 0.25 * (size / abs(scale.x)) / bucket
        } else {
            flatness = 0.25
        }
        func map(_ point: Point) -> Point {
            cached ? point : shift.addingProduct(point, factor)
        }
        func project(_ point: Point) -> Point {
            cached ? shift.addingProduct(point, factor) : point
        }
        for curve in curves {
            let p = map(curve.start), q = map(curve.end)
            if curve.isLine && !cached {
                emit(p, q)
                continue
            }
            // Wang's formula uses the original degree, before lifting a
            // quadratic to the cubic representation used by the shader.
            let a, b, delta: Point
            let coefficient: Float
            if let control = curve.quadraticControl {
                let c = map(control)
                let third = 1 / Float(3)
                a = (p + 2 * c) * third
                b = (q + 2 * c) * third
                delta = p + (q - 2 * c)
                coefficient = 0.5
            } else {
                a = map(curve.first)
                b = map(curve.second)
                let d0 = p + (b - 2 * a), d1 = q + (a - 2 * b)
                delta = Point(max(abs(d0.x), abs(d1.x)), max(abs(d0.y), abs(d1.y)))
                coefficient = 0.75
            }
            let length = sqrtf(delta.x * delta.x + delta.y * delta.y)
            let estimate = sqrtf(coefficient / flatness) * sqrtf(length)
            guard estimate.isFinite else { continue }
            let count = Int(min(1024, max(1, ceilf(estimate))))
            let u = a - p, v = b - a, w = q - b
            let c1 = 3 * u, c2 = 3 * (v - u), c3 = u + (w - 2 * v)
            func point(_ t: Point) -> Point {
                let r = c2.addingProduct(c3, t)
                let value = p.addingProduct(c1.addingProduct(r, t), t)
                return project(value)
            }
            var last = project(p)
            let step = 1 / Float(count)
            for i in 1...count {
                let next = point(Point(repeating: Float(i) * step))
                emit(last, next)
                last = next
            }
        }
    }

    // Every chord extends to the right edge of the control points. RenderBox
    // drops contours outside the surface, and stores an origin and a size.
    private func rightEdge(scale s: Float, offset: Point, viewport: SIMD2<Int>) -> Float {
        let factor = scale * s, shift = translation * s + offset
        var left = Float.infinity, right = -Float.infinity
        for (start, end) in zip(contours, contours.dropFirst() + [curves.count]) where start < end {
            var lo = Point(repeating: .infinity), hi = -lo
            for c in curves[start..<end] {
                let controls = c.isLine ? [] : c.quadraticControl.map { [$0] } ?? [c.first, c.second]
                for q in [c.start, c.end] + controls {
                    let p = shift.addingProduct(q, factor)
                    lo = Point(min(lo.x, p.x), min(lo.y, p.y))
                    hi = Point(max(hi.x, p.x), max(hi.y, p.y))
                }
            }
            guard hi.x >= 0, hi.y >= 0, lo.x <= Float(viewport.x), lo.y <= Float(viewport.y) else { continue }
            left = min(left, lo.x)
            right = max(right, hi.x)
        }
        return left + (right - left)
    }

    /// The edge attachment accumulates the oriented area to the right of
    /// each segment. Keep the sum in Float until the coverage pass writes
    /// the layer. Rounding each contribution loses area at contour crossings.
    func raster(scale: Float, offset: Point, width: Int, height: Int, origin: Point = .zero,
                viewport: SIMD2<Int>? = nil) -> [Float] {
        if isBitmap { return bitmapCoverage(scale: scale, offset: offset, width: width, height: height) }
        if let size = fontSize, (size * scale) * (size * scale) <= 20_000 {
            return IconGlyph.raster(self, scale: scale, offset: offset, width: width, height: height)
        }
        var areas = [Float](repeating: 0, count: width * height)
        // Below 16K pixels RenderBox resolves the entire path directly.
        // Larger paths use a line stencil to separate edges from interiors.
        let stencil = areas.count >= 16_384
        var edges = [Bool](repeating: false, count: stencil ? areas.count : 0)
        func mark(_ x: Float, _ y: Float) {
            guard x >= 0, y >= 0, x < Float(width), y < Float(height) else { return }
            edges[Int(y) * width + Int(x)] = true
        }
        func markEndpoint(_ p: Point) {
            if abs(p.x - floorf(p.x) - 0.5) + abs(p.y - floorf(p.y) - 0.5) < 0.5 {
                mark(p.x, p.y)
            }
        }
        func first(_ x: Float, limit: Int) -> Int { Int(max(0, min(Float(limit), ceilf(x - 0.5)))) }
        let surface = viewport ?? SIMD2<Int>(origin) &+ SIMD2(width, height)
        let right = rightEdge(scale: scale, offset: offset + origin, viewport: surface)
        let last = Int(max(0, min(Float(width), ceilf(right - origin.x))))
        // The area right of an edge, within one pixel in surface coordinates.
        func area(_ x: Float, from a: Float, to b: Float, slope: Float, intercept: Float) -> Float {
            let span = b - a
            let base = intercept - x
            // The GPU rounds the product at the first limit and fuses only
            // the second. Fusing both misses three measured half steps.
            let u = base + a * slope
            let v = base.addingProduct(b, slope)
            let l = GlassRender.sat(u), r = GlassRender.sat(v)
            let area = span.addingProduct(-r, span)
            guard u != v else { return area }
            let correction = (r - l) * ((l + r) * 0.5 - u) * span
            let inverse = copysignf(IconShaderMath.reciprocal(abs(v - u)), v - u)
            return area.addingProduct(correction, inverse)
        }
        // The vertex shader forms the edge equation in surface coordinates.
        // Only the backing array and stencil are local to the path bounds.
        segments(scale: scale, offset: offset + origin) { from, to in
            let p = from - origin, q = to - origin
            let d = to - from
            let xMin = min(p.x, q.x), xMax = max(p.x, q.x)
            let yMin = min(p.y, q.y), yMax = max(p.y, q.y)
            guard d.x.isFinite, d.y.isFinite, d != .zero else { return }
            if stencil {
                markEndpoint(p)
                markEndpoint(q)
                if abs(d.x) > abs(d.y) {
                    for i in first(xMin, limit: width)..<first(xMax, limit: width) {
                        mark(Float(i), p.y + (Float(i) + 0.5 - p.x) * (d.y / d.x))
                    }
                } else {
                    for i in first(yMin, limit: height)..<first(yMax, limit: height) {
                        mark(p.x + (Float(i) + 0.5 - p.y) * (d.x / d.y), Float(i))
                    }
                }
            }
            guard abs(d.y) > 0.0001, xMin < Float(width), yMin < Float(height), yMax > 0 else { return }
            let slope = d.x * copysignf(IconShaderMath.reciprocal(abs(d.y)), d.y)
            let intercept = from.x.addingProduct(-from.y, slope)
            let start = min(last, Int(max(0, floorf(xMin))))
            let direction: Float = d.y > 0 ? 1 : -1
            let top = min(from.y, to.y), bottom = max(from.y, to.y)
            // Beyond the guard band the GPU clips the two triangles. The new
            // vertices have inexact weights, so the varyings change slightly.
            if let planes = IconProjection.chord([SIMD4(top, bottom, slope, intercept), SIMD4(direction, 0, 0, 0)],
                                                 from: Point(min(from.x, to.x), top) - 0.5,
                                                 to: Point(right, bottom) + 0.5, viewport: surface) {
                let corner = SIMD2<Int>(origin)
                for y in Int(max(0, floorf(yMin) - 1))..<Int(max(0, min(Float(height), ceilf(yMax) + 1))) {
                    for x in max(0, start - 1)..<width {
                        guard let edge = planes[0].sample(x + corner.x, y + corner.y)?.center,
                              let sign = planes[1].sample(x + corner.x, y + corner.y)?.center.x else { continue }
                        let a = max(Float(y) + origin.y, edge.x)
                        let b = min(Float(y + 1) + origin.y, edge.y)
                        guard a < b else { continue }
                        // The half varying is truncated. One lost bit in Float
                        // is enough to reduce it from 1 to the next half value.
                        areas[y * width + x] += Color.truncatedHalf(sign) *
                            area(Float(x) + origin.x, from: a, to: b, slope: edge.z, intercept: edge.w)
                    }
                }
                return
            }
            for y in Int(max(0, floorf(yMin)))..<Int(min(Float(height), ceilf(yMax))) {
                let a = max(Float(y) + origin.y, top)
                let b = min(Float(y + 1) + origin.y, bottom)
                let full = direction * (b - a)
                let end = min(last, max(start, Int(min(Float(width), max(0, ceilf(xMax))))))
                for x in start..<end {
                    let i = y * width + x
                    areas[i] += direction * area(Float(x) + origin.x, from: a, to: b, slope: slope, intercept: intercept)
                }
                for x in end..<last {
                    let i = y * width + x
                    areas[i] += full
                }
            }
        }
        for i in areas.indices {
            let coverage = Color.half(min(abs(areas[i]), 1))
            areas[i] = stencil && !edges[i] ? coverage.rounded() : coverage
        }
        return areas
    }
}
