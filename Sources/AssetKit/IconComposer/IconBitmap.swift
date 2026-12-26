import Foundation

/// CoreGraphics' scan converter, which fills the bitmap of a mask. Its numbers
/// have 12 fractional bits, slopes too, which shows along shallow edges. A row
/// is split where edges start, end or cross, so contours that overlap cover a
/// pixel only once.
struct IconBitmap {
    typealias Vector = SIMD2<Double>
    private typealias Fixed = SIMD2<Int>

    private struct Edge {
        /// From top to bottom, whatever the direction.
        let x, end, top, bottom, winding: Int
        /// Rows per column and columns per row. A line that is almost level or
        /// upright is drawn upright through its middle.
        let rise, run: Int
        var position = 0
        var side = Side.inner
        var isSlanted: Bool { rise != 0 }
    }
    private enum Side: Int { case right = -1, inner, left }
    private enum Step: Int { case leave, sort, enter }
    private struct Event {
        let y: Int, step: Step
        var edge = 0
    }

    private var edges: [Edge] = []
    private var start = Fixed.zero, last = Fixed.zero, position = Vector.zero

    private func fixed(_ p: Vector) -> Fixed {
        // Far beyond any bitmap, but within the range of CoreGraphics' Int32.
        let limit = Vector(repeating: 0x1p30), q = (p * 4096 + 0.5).clamped(lowerBound: -limit, upperBound: limit)
        return Fixed(Int(q.x), Int(q.y))
    }

    mutating func move(_ p: Vector) {
        close()
        position = p
        start = fixed(p)
        last = start
    }

    mutating func line(_ p: Vector) {
        position = p
        add(fixed(p))
    }

    /// A curve is halved until its control points are within 1/15 pixel of a
    /// straight, even course.
    mutating func curve(_ a: Vector, _ b: Vector, _ q: Vector, depth: Int = 0) {
        let p = position, u = p + b - 2 * a, v = a + q - 2 * b
        if depth == 22 || max(u.max(), v.max(), -u.min(), -v.min()) <= 1.0 / 15 {
            line(q)
            return
        }
        let l = (p + a) / 2, m = (a + b) / 2, r = (b + q) / 2, lm = (l + m) / 2, mr = (m + r) / 2
        curve(l, lm, (lm + mr) / 2, depth: depth + 1)
        curve(mr, r, q, depth: depth + 1)
    }

    mutating func close() { add(start) }

    private mutating func add(_ p: Fixed) {
        let from = last, d = p &- last
        last = p
        guard d.y != 0 else { return }
        let run = (d.x << 12) / d.y, rise = run == 0 ? 0 : (d.y << 12) / d.x, middle = (from.x + p.x) >> 1
        let (upper, lower) = d.y > 0 ? (from, p) : (p, from)
        edges.append(Edge(x: rise == 0 ? middle : upper.x, end: rise == 0 ? middle : lower.x, top: upper.y,
                          bottom: lower.y, winding: d.y.signum(), rise: rise, run: run))
    }

    /// The share of each pixel that lies inside, by the nonzero rule.
    func coverage(width: Int, height: Int) -> [Float] {
        var edges = edges, active = [Int]()
        var rows = [[Event]](repeating: [], count: height)
        let limit = height << 12
        // At the same height, edges leave before others are sorted or enter.
        func insert(_ event: Event) {
            let row = event.y >> 12
            guard row < height else { return }
            let i = rows[row].firstIndex { ($0.y, $0.step.rawValue) >= (event.y, event.step.rawValue) } ?? rows[row].count
            if event.step == .sort, i < rows[row].count, rows[row][i].y == event.y, rows[row][i].step == .sort { return }
            rows[row].insert(event, at: i)
        }
        for i in edges.indices {
            let e = edges[i], top = max(0, e.top), bottom = min(limit, e.bottom)
            guard top < bottom else { continue }
            edges[i].position = e.isSlanted ? e.x + (e.run * (top - e.top)) >> 12 : e.x
            insert(Event(y: top, step: .enter, edge: i))
            insert(Event(y: bottom, step: .leave, edge: i))
        }
        /// Two neighbors have to be sorted again right after they cross.
        func watch(_ a: Int, _ b: Int, from y: Int) {
            let a = edges[a], b = edges[b]
            let first = max(a.top, b.top, y), last = min(a.bottom, b.bottom, limit)
            guard a.run != b.run, first < last, min(a.x, a.end) < max(b.x, b.end), min(b.x, b.end) < max(a.x, a.end) else { return }
            func gap(_ y: Int) -> Double {
                (Double(a.x) + Double(y - a.top) / 4096 * Double(a.run)) - (Double(b.x) + Double(y - b.top) / 4096 * Double(b.run))
            }
            let before = gap(first), after = gap(last)
            guard (before > 0) == (after <= 0) else { return }
            let crossing = first + Int(abs(before) / (abs(after) + abs(before)) * Double(last - first))
            if crossing < last { insert(Event(y: crossing + 1, step: .sort)) }
        }
        func isBefore(_ a: Int, _ b: Int) -> Bool { (edges[a].position, edges[a].run) <= (edges[b].position, edges[b].run) }
        func apply(_ event: Event) {
            let y = event.y
            switch event.step {
            case .enter:
                let i = active.firstIndex { !isBefore($0, event.edge) } ?? active.count
                if i > 0 { watch(active[i - 1], event.edge, from: y) }
                if i < active.count { watch(event.edge, active[i], from: y) }
                active.insert(event.edge, at: i)
            case .leave:
                guard let i = active.firstIndex(of: event.edge) else { return }
                active.remove(at: i)
                if i > 0, i < active.count { watch(active[i - 1], active[i], from: y) }
            case .sort:
                for i in active.indices {
                    let edge = active[i]
                    var j = i
                    while j > 0, !isBefore(active[j - 1], edge) { j -= 1 }
                    guard j < i else { continue }
                    active.remove(at: i)
                    active.insert(edge, at: j)
                    if i + 1 < active.count { watch(active[i], active[i + 1], from: y) }
                    if j > 0 { watch(active[j - 1], edge, from: y) }
                }
            }
        }

        var cells = [Int](repeating: 0, count: width)
        func add(_ area: Int, to cell: Int) { if cells.indices.contains(cell) { cells[cell] += area } }
        /// What an edge and the level line through its lower end enclose, and
        /// the full pixels between a left and a right edge.
        func fill(from: Int, to: Int) {
            let span = to - from
            var left = 0
            for i in active {
                let e = edges[i], sign = e.side.rawValue
                var x = e.x
                if e.isSlanted {
                    x += (e.run * (to - e.top)) >> 12
                    edges[i].position = x
                    guard e.side != .inner else { continue }
                    var cell = e.position >> 12, edge = cell << 12, start = e.position, y = 0
                    if e.rise < 0, edge > x {
                        y = e.top + (e.rise * (edge - e.x)) >> 12 - from
                        add(sign * (edge - start) * y * 8, to: cell)
                        cell -= 1
                        while x < edge - 4096 {
                            add(-sign * (2 * y - e.rise) << 15, to: cell)
                            (cell, edge, y) = (cell - 1, edge - 4096, y - e.rise)
                        }
                        start = edge
                    } else if e.rise > 0, edge + 4096 < x {
                        edge += 4096
                        y = e.top + (e.rise * (edge - e.x)) >> 12 - from
                        add(sign * (edge - start) * y * 8, to: cell)
                        cell += 1
                        while edge + 4096 < x {
                            add(sign * (2 * y + e.rise) << 15, to: cell)
                            (cell, edge, y) = (cell + 1, edge + 4096, y + e.rise)
                        }
                        start = edge
                    }
                    add(sign * (x - start) * (span + y) * 8, to: cell)
                }
                if e.side == .left { left = max(0, x) }
                guard e.side == .right, left < x, left < width << 12 else { continue }
                let right = min(x, width << 12), first = left >> 12, last = right >> 12
                if first < last {
                    cells[first] += (span - ((left & 4095) * span) >> 12) << 16
                    for cell in first + 1..<last { cells[cell] += span << 16 }
                }
                add(span * 16 * (right - max(left, last << 12)), to: last)
            }
        }

        var result = [Float]()
        result.reserveCapacity(width * height)
        for row in 0..<height {
            var y = row << 12, next = 0
            while true {
                let target = next < rows[row].count ? rows[row][next].y : (row + 1) << 12
                if y < target { fill(from: y, to: target) }
                y = target
                guard next < rows[row].count else { break }
                while next < rows[row].count, rows[row][next].y == y {
                    apply(rows[row][next])
                    next += 1
                }
                var winding = 0
                for i in active {
                    let wasInside = winding != 0
                    winding += edges[i].winding
                    edges[i].side = wasInside == (winding != 0) ? .inner : wasInside ? .right : .left
                }
            }
            for i in cells.indices {
                result.append(Float(min(max(cells[i] >> 20, 0), 255)) / 255)
                cells[i] = 0
            }
        }
        return result
    }
}
