import Foundation

/// Small text is a glyph mask, including when a large glyph is drawn a
/// second time into a reduced shadow. The scan converter works in font
/// coordinates (positive y up), with 12 fractional bits per pixel.
enum IconGlyph {
    private typealias P = SIMD2<Double>
    private static let unit = 4096

    private struct Edge {
        var p, q: P
        var vector: P { q - p }
        var lo: Double { min(p.y, q.y) }
        var hi: Double { max(p.y, q.y) }

        func x(_ y: Double) -> Double { p.x + (y - p.y) * vector.x / vector.y }
        func point(_ t: Double) -> P { p + vector * t }
    }

    private static func edges(_ path: IconPath, scale: Float) -> [Edge] {
        let factor = Double(path.scale.x * scale)
        let dilation = min(0.3, Double(path.fontSize ?? 0) * Double(scale) * 0.0158)
        var edges = [Edge]()
        var first: P?, last: P?, previous: P?
        var endsWithCurve = false
        func line(_ p: P, _ q: P) {
            let start = (p * Double(unit) + 0.5).rounded(.towardZero)
            let end = (q * Double(unit) + 0.5).rounded(.towardZero)
            if start != end { edges.append(Edge(p: start, q: end)) }
        }
        func close() {
            if let last, let first {
                if endsWithCurve, let previous {
                    // Closing a curve at its starting point still draws a
                    // zero-length line, with no tangent-dependent shift.
                    let center = previous + P(0, dilation)
                    line(last, center)
                    line(center, first)
                } else {
                    line(last, first)
                }
            }
            first = nil
            last = nil
        }
        func flatten(_ p: P, _ a: P, _ b: P, _ q: P, _ depth: Int) {
            let left = p - 2 * a + b, right = a - 2 * b + q
            if depth >= 22 || max((left * left).max(), (right * right).max()) <= 16.0 / 225 {
                line(p, q)
                return
            }
            let pa = (p + a) / 2, ab = (a + b) / 2, bq = (b + q) / 2
            let l = (pa + ab) / 2, r = (ab + bq) / 2, m = (l + r) / 2
            flatten(p, pa, l, m, depth + 1)
            flatten(m, r, bq, q, depth + 1)
        }
        func shift(_ x: Double) -> Double { x == 0 ? 0 : copysign(dilation, x) }
        for curve in path.curves {
            let p = P(curve.start) * factor, q = P(curve.end) * factor
            guard p.x.isFinite, p.y.isFinite, q.x.isFinite, q.y.isFinite else { continue }
            if previous != p { close() }
            // Keep the baseline fixed. On each monotone section the direction
            // of the tangent determines which side grows.
            let delta = P(shift(p.y - q.y), dilation + shift(q.x - p.x))
            if let last { line(last, p + delta) } else { first = p + delta }
            let a = P(curve.first) * factor, b = P(curve.second) * factor
            flatten(p + delta, a + delta, b + delta, q + delta, 0)
            last = q + delta
            previous = q
            endsWithCurve = !curve.isLine
        }
        close()
        return edges
    }

    private static func cross(_ a: P, _ b: P) -> Double { a.x * b.y - a.y * b.x }

    // Clip the outlines as closed contours. At 32.32 precision a new vertex
    // can land just below a scanline, affecting even the opposite edge of a
    // counter (the hole in a glyph).
    private static func fixed(_ p: P) -> P {
        (p * 0x1p32).rounded(.towardZero) * 0x1p-32
    }

    private static func clip(_ edges: [Edge], to band: Int) -> [Edge] {
        let low = Double(band * unit), high = Double((band + 16) * unit)
        var result = [Edge]()
        var initial: P?, last: P?, previous: P?
        func append(_ p: P) {
            if let last, last != p { result.append(Edge(p: last, q: p)) }
            if initial == nil { initial = p }
            last = p
        }
        func close() {
            if let initial { append(initial) }
            initial = nil
            last = nil
        }
        func intersect(_ p: P, _ q: P, _ y: Double) -> P {
            let v = q - p, t = (y - p.y) / v.y
            return fixed(P(p.x.addingProduct(t, v.x), p.y.addingProduct(t, v.y)))
        }
        for edge in edges {
            let p = edge.p, q = edge.q
            if p != previous { close() }
            previous = q
            if low <= p.y, p.y <= high { append(p) }
            if edge.lo < low, high < edge.hi {
                append(intersect(p, q, p.y < q.y ? low : high))
                append(intersect(q, p, p.y < q.y ? high : low))
            } else if edge.lo < low, low < edge.hi {
                append(intersect(p, q, low))
            } else if edge.lo < high, high < edge.hi {
                append(intersect(p, q, high))
            }
        }
        close()
        return result
    }

    // Dilation can leave overlapping lines at a concave join. Only the
    // transitions between zero and nonzero winding contribute to the mask.
    private static func boundary(_ edges: [Edge], _ emit: (P, P) -> Void) {
        for edge in edges where edge.p.y != edge.q.y {
            let v = edge.vector
            var cuts: [Double] = [0, 1]
            guard abs(v.x) < 524288 * abs(v.y) else { continue }
            let neighbors = edges.filter { $0.hi > edge.lo && $0.lo < edge.hi }
            for other in neighbors {
                let w = other.vector
                let det = cross(v, w)
                guard det != 0 else { continue }
                let delta = other.p - edge.p
                let u = cross(delta, v) / det, t = cross(delta, w) / det
                if u >= 0, u <= 1, t > 0, t < 1 { cuts.append(t) }
            }
            cuts.sort()
            for (s, t) in zip(cuts, cuts.dropFirst()) where t > s {
                let point = edge.point((t + s) / 2)
                var left = 0, right = 0
                for other in neighbors where other.lo <= point.y && point.y < other.hi {
                    let sign = other.vector.y > 0 ? 1 : -1
                    let x = other.x(point.y) - point.x
                    if x < -1e-8 { left += sign }
                    if x < 1e-8 { right += sign }
                }
                if (left == 0) == (right == 0) { continue }
                let p = fixed(edge.point(s)), q = fixed(edge.point(t))
                if (right == 0) == (v.y > 0) { emit(p, q) } else { emit(q, p) }
            }
        }
    }

    static func raster(_ path: IconPath, scale: Float, offset: SIMD2<Float>, width: Int, height: Int) -> [Float] {
        let origin = path.translation * scale + offset
        guard abs(origin.x) < 0x1p30, abs(origin.y) < 0x1p30 else {
            return [Float](repeating: 0, count: width * height)
        }
        let ox = Int(floor(origin.x)), oy = Int(ceil(origin.y))
        let stride = width + 2
        var deltas = [Int](repeating: 0, count: stride * height)
        let outlines = edges(path, scale: scale)
        func accumulate(_ p: P, _ q: P, band: Int) {
            guard abs(p.x) < 0x1p53, abs(q.x) < 0x1p53,
                  abs(q.x - p.x) < 524288 * abs(q.y - p.y) else { return }
            let x0 = Int(floor(p.x)), x1 = Int(floor(q.x))
            let y0 = Int(floor(p.y)), y1 = Int(floor(q.y))
            guard y0 != y1 else { return }
            let lo = max(oy - height, band, min(y0, y1) >> 12)
            let hi = min(oy, band + 16, (max(y0, y1) + unit - 1) >> 12)
            guard lo < hi else { return }
            let slope = Int(Double(unit) * (q.x - p.x) / (q.y - p.y))
            for y in lo..<hi {
                let row = (oy - 1 - y) * stride
                let l = y0 - y * unit, r = y1 - y * unit
                let bound = x0 == x1 ? unit - 1 : unit
                let a = max(0, min(bound, l)), b = max(0, min(bound, r))
                let x = x0 + (((a - l) * slope) >> 12)
                let z = x1 + (((b - r) * slope) >> 12)
                let i = ox + (min(x, z) >> 12), j = ox + (max(x, z) >> 12)
                let dy = b - a
                if i >= width { continue }
                if j < 0 { deltas[row] += dy; continue }
                let left = unit - (min(x, z) & 4095), right = max(x, z) & 4095
                func add(_ column: Int, _ amount: Int) {
                    if column < width { deltas[row + max(0, column)] += amount }
                }
                if i == j {
                    let area = (dy * (unit + left - right)) >> 13
                    add(i, area)
                    add(i + 1, dy - area)
                } else if j - i == 1 {
                    let span = abs(x - z)
                    let first = (left * left * dy / span) >> 13
                    let last = (dy * right - left * dy * right / span) >> 13
                    add(i, first)
                    add(j, dy - first - last)
                    add(j + 1, last)
                } else {
                    let k = Int(Double(unit) * (q.y - p.y) / (q.x - p.x)) * (z >= x ? 1 : -1)
                    let h = (left * k) >> 12
                    let first = (h * left) >> 13
                    let tail = unit - right
                    let last = (((tail * k) >> 12) * tail) >> 13
                    add(i, first)
                    add(i + 1, h + (k >> 1) - first)
                    if i + 2 < 0 { add(0, -(i + 2) * k) }
                    if i + 2 < width {
                        for column in max(0, i + 2)..<min(width, j) { add(column, k) }
                    }
                    add(j, k - last)
                    add(j + 1, dy - h - (k >> 1) - (j - i - 1) * k + last)
                }
            }
        }
        for band in Swift.stride(from: (oy - height) & ~15, to: oy, by: 16) {
            boundary(clip(outlines, to: band)) { p, q in accumulate(p, q, band: band) }
        }
        var result = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            var integral = 0
            for x in 0..<width {
                integral += deltas[y * stride + x]
                let byte = min(255, abs(integral) >> 4)
                result[y * width + x] = IconColorPipeline.half(Float(byte) / 255)
            }
        }
        return result
    }
}
