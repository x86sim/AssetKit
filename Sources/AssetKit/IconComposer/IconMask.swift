import Foundation

/// CoreSVG draws the content of a mask with CoreGraphics, into a bitmap with
/// one pixel per user unit, and stretches that bitmap over the mask's region.
/// A mask in a 24-unit icon is therefore as soft as 24 pixels are.
struct IconMask {
    typealias Point = SIMD2<Float>
    private typealias Color = IconColorPipeline
    let frame: SIMD4<Float>
    private let width, height: Int
    private let values: [Float]

    /// `unit` maps the content's units when they are fractions of a box.
    init?(_ elements: [SVGPaints.Drawing.Element], region: SIMD4<Double>, unit: SIMD4<Float>?) {
        guard region.z > 0, region.w > 0, region.z * region.w <= 0x1p24, max(region.z, region.w) <= 0x1p13 else { return nil }
        let width = Int(region.z.rounded(.up)), height = Int(region.w.rounded(.up)), frame = SIMD4<Float>(region)
        guard let content = Self.paths(elements, unit: unit) else { return nil }
        let drawing = SVGPaints.Drawing(viewBox: .zero, elements: content)
        let side = max(width, height), image = drawing.bitmap(origin: Point(frame.x, frame.y), side: side)
        // The gray of a color is its luminance under D50, as in the ICC
        // profile of sRGB, on the same tone curve.
        func byte(_ v: Float) -> Float { (GlassRender.sat(v) * 255).rounded() / 255 }
        self.frame = frame
        self.width = width
        self.height = height
        values = (0..<width * height).map { i in
            let j = i / width * side + i % width
            let (r, g, b) = (byte(image.r[j]), byte(image.g[j]), byte(image.b[j]))
            if r == g && g == b { return r }
            let y = 0.2225 * GlassRender.toLinear(r) + 0.7169 * GlassRender.toLinear(g) + 0.0606 * GlassRender.toLinear(b)
            return byte(GlassRender.toGamma(y))
        }
    }

    /// Everything CoreGraphics fills is a path to it.
    private static func paths(_ elements: [SVGPaints.Drawing.Element], unit: SIMD4<Float>?) -> [SVGPaints.Drawing.Element]? {
        var result = [SVGPaints.Drawing.Element]()
        for element in elements {
            switch element {
            case .group(let children, let opacity):
                guard let content = paths(children, unit: unit) else { return nil }
                result.append(.group(content, opacity: opacity))
            case .masked(let children, let mask):
                guard unit == nil, let content = paths(children, unit: nil) else { return nil }
                result.append(.masked(content, mask: mask))
            case .shape(let shape):
                guard var path = shape.path ?? shape.outline(scale: unit.map { Point($0.z, $0.w) } ?? .one) else { return nil }
                path.isBitmap = true
                var frame = shape.frame
                if let unit {
                    guard case .solid = shape.paint, path.fontSize == nil else { return nil }
                    path.scale = Point(unit.z, unit.w)
                    path.translation = Point(unit.x, unit.y)
                    frame = path.frame ?? .zero
                } else if shape.path == nil {
                    frame = path.fillFrame ?? .zero
                }
                var paint = shape.paint
                if case .gradient(let gradient) = paint { paint = .gradient(gradient.interpolatedInGenericRGB) }
                result.append(.shape(.init(frame: frame, ellipse: false, paint: paint, path: path)))
            }
        }
        return result
    }

    /// The mask at a point in user units, with the GPU's bilinear filter.
    /// Outside of the region, it goes on with the pixels on the edge.
    func sample(_ point: Point) -> Float {
        let q = ((point - Point(frame.x, frame.y)) / Point(frame.z, frame.w)).clamped(lowerBound: .zero, upperBound: .one)
        let p = q * Point(Float(width), Float(height)) - 0.5
        let low = p.rounded(.down), t = ((p - low) * 256).rounded(.toNearestOrAwayFromZero) / 256
        let x = Int(low.x), y = Int(low.y)
        func row(_ y: Int) -> Float {
            let start = min(max(y, 0), height - 1) * width
            let a = values[start + min(max(x, 0), width - 1)], b = values[start + min(x + 1, width - 1)]
            return a + (b - a) * t.x
        }
        let a = row(y), b = row(y + 1)
        return a + (b - a) * t.y
    }
}

extension SVGPaints.Drawing.Gradient {
    /// RenderBox takes only the stops from a gradient. CoreGraphics also mixes
    /// them in the gradient's own color space, and leaves the alpha out of it.
    var interpolatedInGenericRGB: Self {
        typealias Color = IconColorPipeline
        typealias Stop = SVGPaints.Drawing.Stop
        let steps = 64
        var result = self
        result.stops = []
        for (a, b) in zip(stops, stops.dropFirst()) {
            let from = Color.generic(a.linear), change = Color.generic(b.linear) - from
            for step in 0..<steps {
                let t = Float(step) / Float(steps)
                let linear = Color.linear(generic: from + change * t)
                result.stops.append(Stop(offset: a.offset + (b.offset - a.offset) * t, linear: linear,
                                         alpha: a.alpha + (b.alpha - a.alpha) * t))
            }
        }
        result.stops += stops.suffix(1)
        return result
    }
}

extension SVGPaints.Drawing.Shape {
    /// The area a shape or a stroke covers, as a path. A gradient stroke is
    /// drawn that way, too: CoreSVG clips the gradient to the outline.
    func outline(scale: SIMD2<Float>) -> IconPath? {
        if let stroke { return stroke.outline(scale: scale) }
        let r = strokeWidth / 2
        if ellipse {
            var path = IconPath()
            path.ellipse(frame + SIMD4(-r, -r, strokeWidth, strokeWidth), clockwise: true)
            if r > 0, frame.z > strokeWidth, frame.w > strokeWidth {
                path.ellipse(frame + SIMD4(r, r, -strokeWidth, -strokeWidth), clockwise: false)
            }
            return path
        }
        let a = SIMD2(frame.x, frame.y), size = SIMD2(frame.z, frame.w)
        let corners = [a, a + SIMD2(size.x, 0), a + size, a + SIMD2(0, size.y)]
        if r > 0 { return IconStroke(points: corners, width: strokeWidth, closed: true, miterLimit: 4)?.outline(scale: scale) }
        var path = IconPath()
        path.polygon(corners)
        return path
    }
}

extension IconStroke {
    /// CoreGraphics follows one side of the line and comes back on the other.
    /// On the inside of a corner it goes straight from one edge to the next.
    /// Its thresholds are in pixels, of which there are `scale` to a unit.
    /// Round corners and ends would be curves.
    func outline(scale: Point) -> IconPath? {
        guard closed || cap != .round, join != .round || joints.count == 2 else { return nil }
        var points = closed ? Array(joints.dropLast()) : joints
        let count = points.count
        if !closed, cap == .square {
            for (end, inner) in [(0, 1), (count - 1, count - 2)] {
                let d = joints[end] - joints[inner]
                points[end] += d / sqrtf((d * d).sum()) * radius
            }
        }
        let edges = (0..<(closed ? count : count - 1)).map { i -> (length: Float, axis: Point, normal: Point) in
            let d = points[(i + 1) % count] - points[i], length = sqrtf((d * d).sum())
            return (length, d / length, Point(-d.y, d.x) / length * radius)
        }
        var front = [Point](), back = [Point]()
        func corner(at p: Point, _ i: Int, _ j: Int) {
            let a = edges[i], b = edges[j]
            func length(_ v: Point) -> Float { sqrtf((v * v * scale * scale).sum()) }
            let isShort = length(a.axis * a.length) < length(a.normal) || length(b.axis * b.length) < length(b.normal)
            let k = 1 + (a.axis * b.axis).sum(), change = length(a.normal - b.normal)
            let isMiter = join == .miter && change * change >= 0.05 && miterLimit * miterLimit * k >= 2
            back.append(p - a.normal)
            if a.axis.x * b.axis.y >= a.axis.y * b.axis.x {
                if isMiter { back.append(p - (a.normal + b.normal) / k) }
                if isShort { front.append(p) }
            } else {
                if isShort { back.append(p) }
                if isMiter { front.append(p + (a.normal + b.normal) / k) }
            }
            front.append(p + b.normal)
        }
        for (i, edge) in edges.enumerated() {
            if i > 0 { corner(at: points[i], i - 1, i) } else { front.append(points[0] + edge.normal) }
            back.append(points[i] - edge.normal)
            front.append(points[(i + 1) % count] + edge.normal)
        }
        var path = IconPath()
        if closed {
            corner(at: points[0], count - 1, 0)
            path.polygon(front)
            path.polygon([points[0] - edges[0].normal] + back.reversed())
        } else {
            path.polygon(front + [points[count - 1] - edges[count - 2].normal] + back.reversed())
        }
        return path
    }
}

extension IconPath {
    mutating func polygon(_ points: [Point]) {
        move(points[0])
        points.dropFirst().forEach { line($0) }
        close()
    }

    mutating func ellipse(_ frame: SIMD4<Float>, clockwise: Bool) {
        let radii = Point(frame.z, frame.w) / 2, center = Point(frame.x, frame.y) + radii
        let k: Float = 0.5522847498307936
        var a = Point(1, 0)
        move(center + a * radii)
        for _ in 0..<4 {
            let b = clockwise ? Point(-a.y, a.x) : Point(a.y, -a.x)
            cubic(center + (a + k * b) * radii, center + (b + k * a) * radii, center + b * radii)
            a = b
        }
        close()
    }

    func bitmapCoverage(scale s: Float, offset: Point, width: Int, height: Int) -> [Float] {
        var bitmap = IconBitmap()
        typealias Vector = IconBitmap.Vector
        func map(_ p: Point) -> Vector {
            Vector(Point((Vector(p) * Vector(scale) + Vector(translation)) * Double(s) + Vector(offset)))
        }
        var last: Point?
        for c in curves {
            if last != c.start { bitmap.move(map(c.start)) }
            if c.isLine { bitmap.line(map(c.end)) } else { bitmap.curve(map(c.first), map(c.second), map(c.end)) }
            last = c.end
        }
        bitmap.close()
        return bitmap.coverage(width: width, height: height)
    }
}
