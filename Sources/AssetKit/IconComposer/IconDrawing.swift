import Foundation

extension SVGPaints.Drawing {
    private typealias Color = IconColorPipeline
    private typealias Pixel = IconBlend.Pixel

    // Discard when sampling a clip mask, after the mask surface is resolved.
    private static let maskThreshold: Float = 0.001

    var needsExtendedColor: Bool {
        func extended(_ element: Element) -> Bool {
            switch element {
            case .group(let children, _), .masked(let children, _):
                return children.contains(where: extended)
            case .shape(let shape):
                guard case .solid(let c) = shape.paint else { return false }
                return c.x < 0 || c.x > 1 || c.y < 0 || c.y > 1 || c.z < 0 || c.z > 1
            }
        }
        return elements.contains(where: extended)
    }

    var needsOffscreenPaint: Bool {
        func requiresSurface(_ element: Element) -> Bool {
            switch element {
            case .group(let children, _): return children.contains(where: requiresSurface)
            case .masked: return true
            case .shape(let shape):
                if case .pattern = shape.paint { return true }
                return false
            }
        }
        return elements.contains(where: requiresSurface)
    }

    // RenderBox drops a primitive as a whole once its size or its far edge
    // exceeds this many pixels. A stroke of that width covers everything.
    private static let limit: Float = 1e9

    private static func isDrawn(_ frame: SIMD4<Float>, scale: Float, dx: Float, dy: Float) -> Bool {
        let r = frame * scale
        return r.z <= limit && r.w <= limit && dx + r.x + r.z <= limit && dy + r.y + r.w <= limit
    }

    /// By more than a rounding error.
    private static func reaches(from a: SIMD2<Float>, to b: SIMD2<Float>, over low: SIMD2<Float>, _ high: SIMD2<Float>) -> Bool {
        max((low - a).max(), (b - high).max()) > 0x1p-11
    }

    /// Up to 0.005 pixels past a whole one, an edge isn't antialiased.
    private static func isAligned(_ edge: Float) -> Bool { abs(edge - edge.rounded(.towardZero)) <= 0.005 }

    private struct Ramp {
        let start: SIMD2<Float>
        let axis: SIMD2<Float>
        let radial: Bool
        let positions: [Float]?
        let stops: [(offset: Float, color: Pixel)]

        init(_ gradient: Gradient, frame: SIMD4<Float>, scale: Float, origin: SIMD2<Float>,
             viewport: SIMD2<Int>, limit: Int, tinted: Bool) {
            start = gradient.start * scale + origin
            radial = gradient.radial
            let vector = gradient.end - gradient.start
            let direction = IconShaderMath.gradientAxis(vector / gradient.units)
            // Without a radius, too, everything takes the first color.
            axis = radial ? (vector == .zero ? .zero : .one / (vector * scale)) : direction / (gradient.units * scale)
            let k = direction.x == 0 ? 1 : 0
            let length = frame[2 + k] * scale, breadth = frame[3 - k] * scale
            let offset = frame[k] * scale + origin[k] - Float(viewport[k])
            if !radial, direction[k] != 0, direction[1 - k] == 0, length > 0, breadth > 0,
               length == length.rounded(), breadth == breadth.rounded(), offset == offset.rounded() {
                let factor = Double(direction[k]) / Double(gradient.units[k])
                let half = Double(frame[2 + k]) * 0.5
                let center = Float((Double(frame[k]) + half - Double(gradient.start[k])) * factor)
                let delta = Float(half * factor)
                positions = IconProjection.axis(center - delta, center + delta, length: length,
                                                breadth: breadth, origin: offset, count: limit)
            } else {
                positions = nil
            }
            stops = gradient.stops.map { stop in
                let c = stop.linear
                let linear: Color.RGB
                if tinted {
                    let y = IconBlend.luma(Color.half(c.x), Color.half(c.y), Color.half(c.z))
                    linear = .init(repeating: y)
                } else {
                    linear = c
                }
                let rgb = Color.gamma(linear)
                let a = Color.half(stop.alpha)
                return (stop.offset, Pixel(Color.half(rgb.x * a), Color.half(rgb.y * a), Color.half(rgb.z * a), a))
            }
        }

        func interpolate(_ t: Float) -> Pixel {
            if t < stops[0].offset { return stops[0].color }
            for i in 1..<stops.count where t < stops[i].offset {
                let a = stops[i - 1], b = stops[i]
                let u = Color.half((t - a.offset) / (b.offset - a.offset))
                func mix(_ x: Float, _ y: Float) -> Float {
                    Color.mix(x, y, u)
                }
                return Pixel(mix(a.color.x, b.color.x), mix(a.color.y, b.color.y),
                             mix(a.color.z, b.color.z), mix(a.color.w, b.color.w))
            }
            return stops[stops.count - 1].color
        }

        func sample(x: Int, y: Int, origin: SIMD2<Int>) -> Pixel {
            let p = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
            let d = p - start
            let i = axis.x == 0 ? y - origin.y : x - origin.x
            let t: Float
            if radial {
                // A radial ramp computes distance in the fragment shader.
                // Its half conversion rounds to nearest after scaling.
                let q = axis.x == axis.y ? d : d * axis
                let r = IconShaderMath.radialDistance(q.x, q.y, radius: 0)
                t = Color.half(axis.x == axis.y ? r * axis.x : r)
            } else if let positions, positions.indices.contains(i) {
                t = Color.gradientPosition(positions[i], exactScale: true)
            } else {
                t = Color.gradientPosition((d * axis).sum(), exactScale: true)
            }
            let c = interpolate(t)
            let j = (((y - origin.y) & 31) * 32 + ((x - origin.x) & 31)) * 3
            let noise = Color.noise
            return Pixel(Color.halfFMA(c.w, noise[j], c.x), Color.halfFMA(c.w, noise[j + 1], c.y),
                         Color.halfFMA(c.w, noise[j + 2], c.z), c.w)
        }
    }

    /// An image smoothed with a quadratic B-spline. Below half its size it is
    /// first reduced by a power of two, but not from less than 17 pixels. For
    /// that CoreGraphics has a filter of its own, which an average comes near.
    private struct Texture {
        private var width, height: Int
        /// Premultiplied, as bytes.
        private var pixels: [Pixel]
        private let opacity: Float
        private let frame: SIMD4<Float>
        /// At its own size and on whole pixels it is copied.
        private let isCopied: Bool

        init(_ bitmap: Bitmap, frame: SIMD4<Float>) {
            (width, height, opacity) = (bitmap.width, bitmap.height, bitmap.opacity)
            self.frame = frame
            pixels = bitmap.pixels.map { c in
                let a = Float(c.a) / 255
                return Pixel(Float(c.r) * a, Float(c.g) * a, Float(c.b) * a, Float(c.a)).rounded(.toNearestOrAwayFromZero)
            }
            isCopied = frame == SIMD4(frame.x.rounded(), frame.y.rounded(), Float(width), Float(height))
            let scale = (frame.z / Float(width) + frame.w / Float(height)) * 0.5
            var levels = 0
            while levels < 30, scale * Float(1 << (levels + 1)) < 1, min(width, height) >> levels > 16 { levels += 1 }
            guard levels > 0 else { return }
            let (columns, rows) = (width >> levels, height >> levels)
            var sums = [Pixel](repeating: .zero, count: columns * rows), counts = [Float](repeating: 0, count: columns * rows)
            for i in pixels.indices {
                let j = i / width * rows / height * columns + i % width * columns / width
                sums[j] += pixels[i]
                counts[j] += 1
            }
            pixels = zip(sums, counts).map { ($0 / $1).rounded(.toNearestOrAwayFromZero) }
            (width, height) = (columns, rows)
        }

        func sample(_ x: Int, _ y: Int, tinted: Bool) -> Pixel {
            func texel(_ x: Int, _ y: Int) -> Pixel {
                pixels[min(height - 1, max(0, y)) * width + min(width - 1, max(0, x))]
            }
            func bilinear(_ x: Float, _ y: Float) -> Pixel {
                let left = floorf(x - 0.5), top = floorf(y - 0.5), i = Int(left), j = Int(top)
                let a = ((x - 0.5 - left) * 256).rounded() / 256, b = ((y - 0.5 - top) * 256).rounded() / 256
                let ab = a * b
                let sum = texel(i, j) * (1 - a - b + ab) + texel(i + 1, j) * (a - ab)
                    + texel(i, j + 1) * (b - ab) + texel(i + 1, j + 1) * ab
                return Pixel(IconFilter.unormSample(sum.x), IconFilter.unormSample(sum.y),
                             IconFilter.unormSample(sum.z), IconFilter.unormSample(sum.w))
            }
            func mix(_ a: Pixel, _ b: Pixel, _ t: Float) -> Pixel {
                Pixel(Color.mix(a.x, b.x, t), Color.mix(a.y, b.y, t), Color.mix(a.z, b.z, t), Color.mix(a.w, b.w, t))
            }
            let share = (SIMD2(Float(x), Float(y)) + 0.5 - frame.lowHalf) / frame.highHalf
            let position = share * SIMD2(Float(width), Float(height)), base = position.rounded(.down)
            var p: Pixel
            if isCopied {
                p = bilinear(base.x + 0.5, base.y + 0.5)
            } else {
                // Two bilinear samples per axis make up the three weights.
                func axis(_ i: Int) -> (near: Float, far: Float, weight: Float) {
                    let f = Color.half(position[i] - base[i]), square = Color.half(f * f)
                    let weight = Color.halfFMA(square, -0.5, 1)
                    let offset = Color.half(Color.half(Color.half(f - square) + 0.5) / weight)
                    return (base[i] - 0.5 + offset, base[i] + 1.5, weight)
                }
                let x = axis(0), y = axis(1)
                p = mix(mix(bilinear(x.far, y.far), bilinear(x.near, y.far), x.weight),
                        mix(bilinear(x.far, y.near), bilinear(x.near, y.near), x.weight), y.weight)
            }
            p *= opacity
            if tinted {
                let gray = IconBlend.luma(p.x, p.y, p.z)
                return Pixel(gray, gray, gray, Color.half(p.w))
            }
            return Pixel(Color.half(p.x), Color.half(p.y), Color.half(p.z), Color.half(p.w))
        }
    }

    /// A shape's signed distance is normalized by its padded extent. Derivatives
    /// are taken across the matching horizontal and vertical pairs of a 2×2 quad.
    private struct Circle {
        let projection: IconProjection
        let radius: Float
        let halfWidth: Float
        let mask: Bool
        let strokeOpacity: Float

        init(center: SIMD2<Float>, radius: Float, stroke: Float, start: SIMD2<Int>, limit: Int, mask: Bool,
             gradientHeight: Float? = nil, scale: Float = 1) {
            let extent = ceilf(center.x + radius) - floorf(center.x - radius)
            // The stroke is expanded in local coordinates. Its padding
            // includes one device pixel even on a reduced shadow surface.
            let pixel = IconShaderMath.primitiveInverse(scale)
            let pad = stroke * 0.5 / scale + pixel
            let localRadius = radius / scale
            let size = mask ? (radius + extent) * 2 : localRadius * 2 + 2 * pad
            let inverse = IconShaderMath.primitiveInverse(size)
            let width = stroke > 0 ? max(pixel * 0.5, stroke * 0.5 / scale) : 0
            strokeOpacity = stroke > 0 && stroke < 1 ? Color.half(stroke) : 1
            // Small primitives use a single quad. Larger ones draw the
            // curved boundary as a strip around the solid interior.
            let strip = !mask && 4 * radius * localRadius > 4096
            let edge = max(0, localRadius - width) * 0.29289323 + pad
            let inset: Float = strip && edge < localRadius ? (edge + pad) * (1 / size) : 0
            let aspect = size * inverse
            self.mask = mask
            self.radius = localRadius * inverse
            halfWidth = width * inverse
            if mask && limit == GlassRender.n {
                let high = (center + radius).rounded(.up).clamped(lowerBound: .zero, upperBound: .init(repeating: Float(limit)))
                let low = (center - radius).rounded(.down).clamped(lowerBound: .zero, upperBound: .init(repeating: Float(limit)))
                let bounds = high - low
                projection = IconProjection(maskCenter: center, side: size, aspect: aspect, origin: start,
                                            extent: SIMD2<Int>(bounds) &+ SIMD2(repeating: 2))
            } else {
                let stripInset = SIMD2(inset * IconShaderMath.reciprocal(aspect), inset)
                projection = IconProjection(center: center, size: .init(repeating: size * scale),
                                            inset: stripInset, origin: start, limit: limit,
                                            aspect: aspect, gradientHeight: gradientHeight)
            }
        }

        func coverage(_ x: Int, _ y: Int) -> Float? {
            guard let quad = projection.sample(x, y) else { return nil }
            func distance(_ v: SIMD4<Float>) -> Float {
                let d = IconShaderMath.radialDistance(v.x, v.y, radius: radius)
                return halfWidth > 0 ? abs(d) - halfWidth : d
            }
            let value = SVGPaints.Drawing.smoothProduct(distance(quad.center), distance(quad.horizontal),
                                                       distance(quad.vertical), opacity: strokeOpacity)
            return mask && Color.half(value) < SVGPaints.Drawing.maskThreshold ? 0 : value
        }
    }

    /// The outline of a box in the coordinates of a Circle. On whole pixels
    /// both sides of a thin line are equally far from it, and the rounding of
    /// the interpolated position decides which of them is drawn.
    private struct Outline {
        let projection: IconProjection
        let radii: SIMD2<Float>
        let halfWidth: Float
        let opacity: Float

        init(center: SIMD2<Float>, radii: SIMD2<Float>, stroke: Float, scale: Float, start: SIMD2<Int>, limit: Int) {
            let pad = stroke * 0.5 + 1
            let size = (radii + pad) * 2
            let inverse = IconShaderMath.primitiveInverse(size.y)
            let aspect = size.x * inverse
            let isStrip = 4 * radii.x * radii.y > 4096 * scale && pad < min(radii.x, radii.y)
            let inset = isStrip ? 2 * pad / size.y : 0
            projection = IconProjection(center: center, size: size,
                                        inset: SIMD2(inset * IconShaderMath.reciprocal(aspect), inset),
                                        origin: start, limit: limit, aspect: aspect)
            self.radii = radii * inverse
            halfWidth = max(stroke * 0.5, 0.5) * inverse
            opacity = stroke < 1 ? Color.half(stroke) : 1
        }

        func coverage(_ x: Int, _ y: Int) -> Float? {
            guard let quad = projection.sample(x, y) else { return nil }
            func distance(_ v: SIMD4<Float>) -> Float {
                abs(max(abs(v.x) - radii.x, abs(v.y) - radii.y)) - halfWidth
            }
            return SVGPaints.Drawing.smoothProduct(distance(quad.center), distance(quad.horizontal),
                                                   distance(quad.vertical), opacity: opacity)
        }
    }

    // A direct primitive carries the layer's gradient through the same
    // triangles as its outline. Even an axial gradient can vary across a row
    // where the interpolated coordinate is exactly on a half-float boundary.
    func layerGradient(size: (Int, Int), origin: (Int, Int), viewport: SIMD2<Int>) -> IconProjection? {
        guard let shape = single, shape.ellipse, shape.frame.z == shape.frame.w, !isCut else { return nil }
        let (scale, dx, dy) = transform(size: size, origin: origin)
        guard Self.isDrawn(shape.frame, scale: scale, dx: dx, dy: dy) else { return nil }
        let r = shape.frame.z * scale * 0.5
        let stroke = min(shape.strokeWidth * scale, Self.limit)
        let center = SIMD2(dx + shape.frame.x * scale, dy + shape.frame.y * scale) + r
        return Circle(center: center, radius: r, stroke: stroke, start: viewport, limit: GlassRender.n,
                      mask: false, gradientHeight: 2 * r + stroke).projection
    }

    private static func coverage(_ x: Int, _ y: Int, center: SIMD2<Float>, radii: SIMD2<Float>,
                                 ellipse: Bool, halfWidth: Float, origin: SIMD2<Int>, circle: Circle? = nil,
                                 box: Outline? = nil, isDrawn: Bool = true) -> Float {
        let nextX = ((x - origin.x) ^ 1) + origin.x
        let nextY = ((y - origin.y) ^ 1) + origin.y
        func edge(_ d: Float) -> Float { halfWidth > 0 ? abs(d) - halfWidth : d }
        let px = abs(Float(x) + 0.5 - center.x) - radii.x
        let py = abs(Float(y) + 0.5 - center.y) - radii.y
        if !ellipse {
            // Thin boxes use pixel area instead of an edge derivative.
            if halfWidth == 0 && min(radii.x, radii.y) < 1.25 {
                return Color.half(min(2 * radii.x, GlassRender.sat(0.5 - px)) * min(2 * radii.y, GlassRender.sat(0.5 - py)))
            }
            let d = edge(max(px, py))
            if d <= -1 { return 1 }
            if d >= 1 { return 0 }
            if let value = box?.coverage(x, y) { return value }
            let dx = max(abs(Float(nextX) + 0.5 - center.x) - radii.x, py)
            let dy = max(px, abs(Float(nextY) + 0.5 - center.y) - radii.y)
            return smooth(d, edge(dx), edge(dy), rectangle: true)
        }
        // A single shape as a mask isn't drawn, but computed with the paint.
        if circle == nil, isDrawn {
            // The vertices of a box are on a grid of 1/256 of a pixel. A pixel
            // belongs to it if its middle does, or is on its upper or left edge.
            let middle = SIMD2(Float(x), Float(y)) + 0.5
            func isInside(_ reach: SIMD2<Float>) -> Bool {
                let low = ((center - reach) * 256).rounded(.toNearestOrEven) / 256
                let high = ((center + reach) * 256).rounded(.toNearestOrEven) / 256
                return all(middle .>= low) && all(middle .< high)
            }
            // An ellipse is a squeezed circle, and so is the pixel around it.
            let pad = radii / radii.max()
            guard isInside(radii + pad) else { return 0 }
            // The box that fits into a large one is drawn on its own.
            if 4 * radii.y * radii.max() > 4096, isInside(radii - radii * 0.29289323 - pad) { return 1 }
        }
        if let circle {
            let q = (px + radii.x) * (px + radii.x) + (py + radii.y) * (py + radii.y)
            let outer = radii.x + halfWidth + 1
            let inner = radii.x - halfWidth - 1
            if q >= outer * outer { return 0 }
            if inner >= 0 && q <= inner * inner { return halfWidth > 0 ? 0 : 1 }
            if let value = circle.coverage(x, y) { return value }
        }
        let side = (radii.x + halfWidth) * 2 + 2
        let radius = radii.x / side
        func distance(_ x: Int, _ y: Int) -> Float {
            let u = (Float(x) + 0.5 - center.x) / side
            let v = (Float(y) + 0.5 - center.y) / side * (radii.x / radii.y)
            let d = IconShaderMath.radialDistance(u, v, radius: radius)
            return halfWidth > 0 ? abs(d) - halfWidth / side : d
        }
        let d = distance(x, y)
        if abs(d) > 2 / min(side, radii.y * 2 + 2) { return d < 0 ? 1 : 0 }
        return smooth(d, distance(nextX, y), distance(x, nextY))
    }

    private static func smooth(_ d: Float, _ x: Float, _ y: Float, rectangle: Bool = false,
                               opacity: Float = 1) -> Float {
        Color.half(smoothProduct(d, x, y, rectangle: rectangle, opacity: opacity))
    }

    // A clip renders both t²(3−2t) and 1−t²(3−2t) from the same
    // factors. Keep the product until each result can be rounded once.
    private static func smoothProduct(_ d: Float, _ x: Float, _ y: Float, rectangle: Bool = false,
                                      opacity: Float) -> Float {
        let w = Color.half(abs(d - x) + abs(d - y))
        if w == 0 { return d < 0 ? opacity : 0 }
        let ramp = rectangle ? 0.5 - Color.half(d / w) : IconShaderMath.coverageRamp(d, width: w)
        let t = Color.half(GlassRender.sat(ramp))
        // The shader scales the square before the final smoothstep multiply.
        let square = Color.half(Color.half(t * t) * opacity)
        return square * Color.half(3 - 2 * t)
    }

    /// Glyphs take up a pixel more than their outlines on every side, and what
    /// they grow by at the size they are drawn in. CoreGraphics cuts a box with
    /// a gradient or an image at the edges of the layer, as IconRendering does
    /// the box of a fill. Anything else is clipped when it is drawn.
    func fitted(to size: (Int, Int), isFill: Bool = false) -> Self {
        let (scale, dx, dy) = transform(size: size, origin: (0, 0))
        let low = -SIMD2(dx, dy) / scale, high = low + SIMD2(Float(size.0), Float(size.1)) / scale
        var result = self
        func fit(_ elements: [Element]) -> [Element] {
            elements.map { element in
                switch element {
                case .group(let children, let opacity): return .group(fit(children), opacity: opacity)
                case .masked(let children, let mask): return .masked(fit(children), mask: mask)
                case .shape(var shape):
                    if let size = shape.path?.fontSize {
                        let dilation = min(0.3, size * scale * 0.0158)
                        let inset = SIMD2(1 + dilation, 1 + 2 * dilation) / scale
                        shape.frame = SIMD4(lowHalf: shape.frame.lowHalf - inset, highHalf: shape.frame.highHalf + 2 * inset)
                        return .shape(shape)
                    }
                    let a = shape.frame.lowHalf, b = a + shape.frame.highHalf
                    guard Self.reaches(from: a * scale, to: b * scale, over: low * scale, high * scale) else { return element }
                    if shape.isBox, !shape.isSolid || (isFill && single != nil) {
                        let first = pointwiseMax(a, low)
                        shape.frame = SIMD4(lowHalf: first, highHalf: pointwiseMin(b, high) - first)
                    }
                    return .shape(shape)
                }
            }
        }
        result.elements = fit(elements)
        return result
    }

    /// RenderBox paints a box, a circle or an ellipse as it is if the box of
    /// the paint holds all of it, and through a mask otherwise. The two get to
    /// the texture, which is `shift` away from the canvas, by different ways
    /// and are rounded to Float on each. So the last bit decides it for a shape
    /// that isn't on whole pixels.
    func settled(size: (Int, Int), origin: (Int, Int), shift: SIMD2<Int>) -> Self {
        guard let shape = single, let place = shape.exact else { return self }
        let box = SIMD4<Double>(viewBox), corner = SIMD2(Double(origin.0), Double(origin.1))
        let extent = SIMD2(Double(size.0), Double(size.1)), shift = SIMD2<Double>(shift)
        let scale = (extent / box.highHalf).min()
        let offset = corner + (extent - scale * box.highHalf) * 0.5 - box.lowHalf * scale
        let whole = Box(origin: SIMD2(place.low * scale + offset), size: SIMD2(place.size * scale))
        var paint = whole.intersected(with: Box(origin: SIMD2(corner), size: SIMD2(extent)))
        paint.origin += SIMD2(shift)
        var item = place.isPath ? whole.transformed(scale: 1 / scale, offset: -offset / scale)
            : Box(from: SIMD2(place.low), to: SIMD2(place.low + place.size))
        if shape.ellipse {
            // It is kept as a circle that is stretched to the right width.
            let ratio = item.size.x / item.size.y, inverse = 1 / ratio
            item.origin.x = item.origin.x * inverse * ratio
            item.size.x = item.size.x * inverse * ratio
        }
        item = item.transformed(scale: scale, offset: offset + shift)
        var result = self
        result.isCut = !paint.contains(item) && (shape.ellipse || !item.contains(paint))
        return result
    }

    /// RenderBox's rectangle.
    private struct Box {
        var origin, size: SIMD2<Float>

        init(origin: SIMD2<Float>, size: SIMD2<Float>) {
            self.origin = origin
            self.size = size
        }

        /// The size always reaches the far corner.
        init(from low: SIMD2<Float>, to high: SIMD2<Float>) {
            origin = low
            size = high - low
            size.replace(with: SIMD2(size.x.nextUp, size.y.nextUp), where: low + size .< high)
        }

        func transformed(scale: Double, offset: SIMD2<Double>) -> Self {
            guard scale != 1 else { return Box(origin: origin + SIMD2(offset), size: size) }
            func corner(_ p: SIMD2<Float>) -> SIMD2<Float> { SIMD2(offset.addingProduct(SIMD2(p), SIMD2(repeating: scale))) }
            return Box(from: corner(origin), to: corner(origin + size))
        }

        func intersected(with other: Self) -> Self {
            let low = pointwiseMax(origin, other.origin)
            return Box(origin: low, size: pointwiseMin(origin + size, other.origin + other.size) - low)
        }

        func contains(_ other: Self) -> Bool {
            all(origin .<= other.origin) && all(other.origin + other.size .<= origin + size)
        }
    }

    private func transform(size: (Int, Int), origin: (Int, Int)) -> (Float, Float, Float) {
        let scale = min(Float(size.0) / viewBox.z, Float(size.1) / viewBox.w)
        let dx = Float(origin.0) + (Float(size.0) - scale * viewBox.z) * 0.5 - viewBox.x * scale
        let dy = Float(origin.1) + (Float(size.1) - scale * viewBox.w) * 0.5 - viewBox.y * scale
        return (scale, dx, dy)
    }

    private static func shapes(_ elements: [Element]) -> [Shape] {
        elements.flatMap { element -> [Shape] in
            switch element {
            case .shape(let shape): [shape]
            case .group(let children, _), .masked(let children, _): shapes(children)
            }
        }
    }

    /// The only shape there is, whatever groups are around it.
    private var single: Shape? {
        let shapes = Self.shapes(elements)
        return shapes.count == 1 ? shapes[0] : nil
    }

    /// RenderBox fills a single box, circle or glyph as it is, also with the
    /// paint for the whole layer. Anything else becomes a mask, and the paint a
    /// box around the layer.
    private var isPrimitive: Bool {
        guard let shape = single, shape.isSolid, shape.stroke == nil, shape.strokeWidth == 0, !isCut else { return false }
        return shape.path.map { $0.fontSize != nil } ?? true
    }

    /// The box of all shapes, in the units of the drawing.
    private var frame: SIMD4<Float> {
        if let shape = single, shape.strokeWidth == 0 { return shape.frame }
        return Self.union(Self.shapes(elements).map(\.outerFrame))
    }

    private static func union(_ boxes: [SIMD4<Float>]) -> SIMD4<Float> {
        var low = SIMD2<Float>(repeating: .infinity), high = -low
        for box in boxes {
            low = pointwiseMin(low, box.lowHalf)
            high = pointwiseMax(high, box.lowHalf + box.highHalf)
        }
        return SIMD4(lowHalf: low, highHalf: high - low)
    }

    static func enclosing(_ areas: [SIMD4<Float>]) -> SIMD4<Float>? {
        guard let first = areas.first else { return nil }
        return areas.dropFirst().reduce(first) {
            SIMD4(lowHalf: pointwiseMin($0.lowHalf, $1.lowHalf), highHalf: pointwiseMax($0.highHalf, $1.highHalf))
        }
    }

    /// The box a paint is drawn as when the shapes are its mask.
    private struct Frame {
        private let projection: IconProjection
        private let center, radii: SIMD2<Float>
        private let unit: Float
        private let isWhole: Bool

        init(_ frame: SIMD4<Float>, scale: Float, origin: SIMD2<Float>, start: SIMD2<Int>) {
            let rect = frame * scale, low = origin + rect.lowHalf, high = low + rect.highHalf
            radii = rect.highHalf * 0.5
            center = low + radii
            isWhole = [low.x, low.y, high.x, high.y].allSatisfy(SVGPaints.Drawing.isAligned)
            let size = radii * 2 + 2
            unit = IconShaderMath.primitiveInverse(size.y)
            projection = IconProjection(center: center, size: size, inset: .zero, origin: start, limit: GlassRender.n,
                                        aspect: size.x * unit)
        }

        func coverage(_ alpha: Float, _ x: Int, _ y: Int) -> Float {
            guard alpha >= SVGPaints.Drawing.maskThreshold else { return 0 }
            let d = SIMD2(abs(Float(x) + 0.5 - center.x), abs(Float(y) + 0.5 - center.y)) - radii
            if isWhole || d.max() < -2 { return alpha }
            guard let quad = projection.sample(x, y) else { return 0 }
            func distance(_ v: SIMD4<Float>) -> Float { max(abs(v.x) - radii.x * unit, abs(v.y) - radii.y * unit) }
            return SVGPaints.Drawing.smooth(distance(quad.center), distance(quad.horizontal), distance(quad.vertical),
                                            opacity: alpha)
        }
    }

    // The glass shader takes the geometric extent, including strokes,
    // before it is rounded out to the layer's offscreen pixel bounds.
    func extent(size: (Int, Int), origin: (Int, Int), pixel: Float = 0) -> SIMD4<Float>? {
        let (scale, dx, dy) = transform(size: size, origin: origin)
        let clip = SIMD4<Float>(Float(origin.0), Float(origin.1),
                                Float(origin.0 + size.0), Float(origin.1 + size.1))
        var bounds = SIMD4<Float>(.infinity, .infinity, -.infinity, -.infinity)
        func include(_ items: [Element], within clip: SIMD4<Float>) {
            for item in items {
                switch item {
                case .group(let children, _): include(children, within: clip)
                case .masked(let children, let mask):
                    let low = SIMD2(dx, dy) + mask.frame.lowHalf * scale, high = low + mask.frame.highHalf * scale
                    include(children, within: SIMD4(lowHalf: pointwiseMax(clip.lowHalf, low), highHalf: pointwiseMin(clip.highHalf, high)))
                case .shape(let shape):
                    guard Self.isDrawn(shape.frame, scale: scale, dx: dx, dy: dy) else { continue }
                    let r = shape.frame, d = shape.strokeWidth * 0.5
                    let margin = pixel * (shape.path?.fontSize != nil ? 1 : shape.stroke?.projectedMargin ?? 0)
                    let left = max(clip.x, dx + scale * (r.x - d) - margin)
                    let top = max(clip.y, dy + scale * (r.y - d) - margin)
                    let right = min(clip.z, dx + scale * (r.x + r.z + d) + margin)
                    let bottom = min(clip.w, dy + scale * (r.y + r.w + d) + margin)
                    guard left < right, top < bottom else { continue }
                    bounds.x = min(bounds.x, left)
                    bounds.y = min(bounds.y, top)
                    bounds.z = max(bounds.z, right)
                    bounds.w = max(bounds.w, bottom)
                }
            }
        }
        include(elements, within: clip)
        return bounds.y < bounds.w && bounds.x < bounds.z ? bounds : nil
    }

    /// `silhouette` collects what the shapes cover, for the glass. `page` is
    /// what the texture holds that they are drawn into, if not just them.
    func draw(size: (Int, Int), origin: (Int, Int), tinted: Bool,
              silhouette: inout [Float]?, page: SIMD4<Float>? = nil, side: Int = GlassRender.n,
              zoom: Float = 1, offset: SIMD2<Float> = .zero, clipFill: Bool = false,
              shadowOrigin: SIMD2<Int> = .zero) -> GlassRender.Image {
        let (scale, dx, dy) = transform(size: size, origin: origin)
        // On a smaller surface the edges of the layer aren't on whole pixels.
        let layer = SIMD4(Float(origin.0), Float(origin.1), Float(size.0), Float(size.1))
        let clips = zoom == 1 ? [] : [Clip(layer, scale: zoom, origin: offset, start: .zero)]
        // A fill on a compound shape is drawn as a rectangle through a mask.
        // Each pass computes derivatives in its own coordinate system.
        let isBox = single.map { $0.isBox && $0.isSolid } ?? false
        if clipFill, !isBox || includesReference, let bounds = extent(size: size, origin: origin) {
            let lo = SIMD2(bounds.x, bounds.y) * zoom + offset
            let hi = SIMD2(bounds.z, bounds.w) * zoom + offset
            let direct = !includesReference && single.map { $0.ellipse || $0.path != nil } ?? false
            let start = direct ? .zero : SIMD2(Int(floor(lo.x)) - 1, Int(floor(lo.y)) - 1)
            var mask = draw(elements, scale: scale * zoom, dx: dx * zoom + offset.x, dy: dy * zoom + offset.y,
                            tinted: tinted, silhouette: &silhouette, side: side, start: start,
                            end: direct ? nil : SIMD2(Int(ceil(hi.x)) + 1, Int(ceil(hi.y)) + 1), maskFill: direct,
                            clips: direct ? [] : clips)
            let center = (hi + lo) * 0.5, radii = (hi - lo) * 0.5
            for i in mask.a.indices where mask.a[i] != 0 {
                let a = Self.coverage(i % side, i / side, center: center, radii: radii,
                                      ellipse: false, halfWidth: 0, origin: .zero)
                mask.a[i] = Color.half(mask.a[i] * a)
            }
            return mask
        }
        // A mask of several shapes has a texture of its own.
        let isMask = side == GlassRender.n && isShape && !isPrimitive
        let area = zoom == 1 ? (isMask && !isCut ? nil : page) ?? extent(size: size, origin: origin) : nil
        let end = area.map { SIMD2(Int(min(Float(side), max(0, $0.z.rounded(.up)))), Int(min(Float(side), max(0, $0.w.rounded(.up))))) }
        let start = area.map { SIMD2(Int(min(Float(side), max(0, $0.x))), Int(min(Float(side), max(0, $0.y)))) } ?? .zero
        func render(_ silhouette: inout [Float]?) -> GlassRender.Image {
            draw(elements, scale: scale * zoom, dx: dx * zoom + offset.x, dy: dy * zoom + offset.y,
                 tinted: tinted, silhouette: &silhouette, side: side, start: start, end: end,
                 byteCoverage: side != GlassRender.n, shadowOrigin: shadowOrigin, clips: clips)
        }
        guard isMask else { return render(&silhouette) }
        var own = silhouette.map { [Float](repeating: 0, count: $0.count) }
        var image = render(&own)
        let corner = page.map { SIMD2(Int($0.x), Int($0.y)) } ?? start
        let box = Frame(frame, scale: scale, origin: SIMD2(dx, dy), start: corner)
        let glassBox = Frame(frame, scale: scale, origin: SIMD2(dx, dy), start: start &- 1)
        for i in image.a.indices {
            if let alpha = own?[i], alpha != 0, let previous = silhouette?[i] {
                let a = glassBox.coverage(alpha, i % side, i / side)
                silhouette?[i] = Color.halfFMA(previous, Color.half(1 - a), a)
            }
            if image.a[i] != 0 { image.a[i] = box.coverage(image.a[i], i % side, i / side) }
        }
        return image
    }

    /// The elements with one pixel per user unit, for a mask.
    func bitmap(origin: SIMD2<Float>, side: Int) -> GlassRender.Image {
        var unused: [Float]?
        return draw(elements, scale: 1, dx: -origin.x, dy: -origin.y, tinted: false,
                    silhouette: &unused, side: side, start: .zero)
    }

    private func draw(_ elements: [Element], scale: Float, dx: Float, dy: Float, tinted: Bool,
                      silhouette: inout [Float]?, side n: Int, start: SIMD2<Int>, end: SIMD2<Int>? = nil,
                      maskFill: Bool = false, byteCoverage: Bool = false,
                      shadowOrigin: SIMD2<Int> = .zero, clips: [Clip] = []) -> GlassRender.Image {
        var image = GlassRender.Image(count: n * n)
        draw(elements, on: &image, scale: scale, dx: dx, dy: dy, tinted: tinted, silhouette: &silhouette, side: n,
             start: start, end: end, maskFill: maskFill, byteCoverage: byteCoverage, shadowOrigin: shadowOrigin, clips: clips)
        return image
    }

    private func draw(_ elements: [Element], on image: inout GlassRender.Image, scale: Float, dx: Float, dy: Float,
                      tinted: Bool, silhouette: inout [Float]?, side n: Int, start: SIMD2<Int>, end: SIMD2<Int>?,
                      maskFill: Bool, byteCoverage: Bool, shadowOrigin: SIMD2<Int>, clips: [Clip]) {
        lazy var bounds = frame
        let allClips = clips
        for element in elements {
            let reach = Self.union(Self.shapes([element]).map { $0.stroke?.bounds ?? $0.outerFrame }) * scale
            let corner = SIMD2(dx, dy) + reach.lowHalf
            let clips = allClips.filter { $0.cuts(from: corner, to: corner + reach.highHalf) }
            let shape: Shape
            switch element {
            case .shape(let item): shape = item
            case .group(let children, let opacity):
                guard opacity > 0 else { continue }
                // The masks around a group apply to what comes out of it.
                var covered = silhouette.map { [Float](repeating: 0, count: $0.count) }
                let group = draw(children, scale: scale, dx: dx, dy: dy, tinted: tinted, silhouette: &covered, side: n,
                                 start: start, end: end)
                let mask = clips.isEmpty ? nil : group.a.indices.map { group.a[$0] == 0 ? 0 : clips.coverage($0 % n, $0 / n) }
                IconBlend.draw(group, on: &image, mode: 0, surface: .color, opacity: opacity, mask: mask)
                if let covered {
                    for i in covered.indices where covered[i] != 0 {
                        let a = Color.half(covered[i] * opacity * clips.coverage(i % n, i / n)), below = silhouette?[i] ?? 0
                        silhouette?[i] = Color.halfFMA(below, Color.half(1 - a), a)
                    }
                }
                continue
            case .masked(let children, let mask):
                let clip = Clip(mask.frame, mask: mask, scale: scale, origin: SIMD2(dx, dy), start: start)
                draw(children, on: &image, scale: scale, dx: dx, dy: dy, tinted: tinted, silhouette: &silhouette, side: n,
                     start: start, end: end, maskFill: maskFill, byteCoverage: byteCoverage, shadowOrigin: shadowOrigin,
                     clips: allClips + [clip])
                continue
            }
            let ramp: Ramp?
            var bitmap: Texture?
            var pattern: Pattern?
            let value: Pixel
            switch shape.paint {
            case .pattern(let source):
                pattern = source
                ramp = nil
                var c = source.color
                if tinted {
                    let gray = IconBlend.luma(c.x, c.y, c.z)
                    c = Pixel(gray, gray, gray, c.w)
                }
                value = Pixel(Color.half(c.x * c.w), Color.half(c.y * c.w), Color.half(c.z * c.w), c.w)
            case .bitmap(let source):
                let r = source.frame * scale
                bitmap = Texture(source, frame: SIMD4(dx + r.x, dy + r.y, r.z, r.w))
                ramp = nil
                value = .zero
            case .gradient(let gradient):
                ramp = Ramp(gradient, frame: shape.frame, scale: scale, origin: SIMD2(dx, dy),
                            viewport: start, limit: n, tinted: tinted)
                value = .zero
            case .solid(var paint):
                ramp = nil
                if tinted {
                    let gray = IconBlend.luma(paint.x, paint.y, paint.z)
                    paint = Pixel(gray, gray, gray, paint.w)
                }
                value = Pixel(Color.half(paint.x * paint.w), Color.half(paint.y * paint.w),
                              Color.half(paint.z * paint.w), paint.w)
            case nil: continue
            }
            guard Self.isDrawn(shape.frame, scale: scale, dx: dx, dy: dy) else { continue }
            let rect = shape.frame * scale
            let left = dx + rect.x, right = left + rect.z
            let top = dy + rect.y, bottom = top + rect.w
            // Thin strokes keep a one-pixel distance field. The original
            // width controls coverage after the shader's smoothstep.
            let width = min(shape.strokeWidth * scale, Self.limit)
            let rectStroke = !shape.ellipse && width > 0
            let strokeAlpha = width > 0 && width < 1 ? Color.half(width) : 1
            let halfWidth: Float = width > 0 ? max(width * 0.5, 0.5) : 0
            guard left - halfWidth < Float(n), top - halfWidth < Float(n),
                  right + halfWidth > 0, bottom + halfWidth > 0 else { continue }
            let isWhole = halfWidth == 0 && !shape.ellipse && shape.path == nil
                && [left, top, right, bottom].allSatisfy(Self.isAligned)
            let aligned = isWhole && shape.stroke == nil
            // Antialiasing reaches past the corners of a box and the tips of
            // an ellipse. It is cut off where the surface ends, which is with
            // the pixels that the geometry of the layer touches.
            let isOutline = shape.path != nil || shape.stroke != nil
            let margin: Float = halfWidth + (isWhole || (n == GlassRender.n && isOutline) ? 0 : 1)
            let first = n == GlassRender.n && end != nil ? start : .zero
            let last = n == GlassRender.n ? end ?? SIMD2(n, n) : SIMD2(n, n)
            func pixels(_ low: Float, _ high: Float, _ axis: Int) -> (Int, Int) {
                let l = aligned ? low.rounded() : (low - margin).rounded(.down)
                let h = aligned ? high.rounded() : (high + margin).rounded(.up)
                return (max(first[axis], Int(max(0, l))), min(last[axis], Int(min(Float(n), h))))
            }
            // Other surfaces hold the bounds of the whole layer.
            let area = shape.stroke.map { stroke -> SIMD4<Float> in
                guard n != GlassRender.n, stroke.area != stroke.frame else { return stroke.area }
                let low = pointwiseMax(stroke.area.lowHalf, bounds.lowHalf)
                let high = pointwiseMin(stroke.area.lowHalf + stroke.area.highHalf, bounds.lowHalf + bounds.highHalf)
                return SIMD4(lowHalf: low, highHalf: high - low)
            }.map { $0 * scale }
            let (x0, x1) = pixels(area.map { dx + $0.x } ?? left, area.map { dx + $0.x + $0.z } ?? right, 0)
            let (y0, y1) = pixels(area.map { dy + $0.y } ?? top, area.map { dy + $0.y + $0.w } ?? bottom, 1)
            guard x0 < x1, y0 < y1 else { continue }
            let radii = SIMD2(rect.z, rect.w) * 0.5
            let center = SIMD2(left, top) + radii
            let circular = shape.ellipse && radii.x == radii.y && radii.x > 0
            let clipOrigin = start &- SIMD2(repeating: 1)
            let isMask = isShape && n == GlassRender.n && !isPrimitive
            let hasTexture = isMask && !isCut
            let clippedStroke = (circular || rectStroke) && isMask
            let projectedStroke = n != GlassRender.n && width > 0
            let viewport = projectedStroke && byteCoverage ? shadowOrigin : (clippedStroke ? clipOrigin : start)
            let circle = circular ? Circle(center: center, radius: radii.x, stroke: width,
                                           start: viewport, limit: n, mask: maskFill,
                                           scale: projectedStroke ? scale : 1) : nil
            let glass = circular && silhouette != nil
                ? Circle(center: center, radius: radii.x, stroke: width, start: clipOrigin,
                         limit: n, mask: isPrimitive)
                : nil
            func outlined(_ start: SIMD2<Int>) -> Outline {
                Outline(center: center, radii: radii, stroke: width, scale: scale, start: start, limit: n)
            }
            let isBox = rectStroke && max(-shape.frame.min(), shape.frame.max()) <= IconStroke.reach
            let box = isBox ? outlined(viewport) : nil
            let glassBox = isBox && silhouette != nil ? outlined(clipOrigin) : nil
            let shift = SIMD2(dx - Float(x0), dy - Float(y0))
            let glyph = shape.path.flatMap { outline in
                outline.fontSize != nil && n == GlassRender.n && isShape ? outline.reversedGlyph() : nil
            }
            let outline = glyph ?? shape.path
            let clippedLine = shape.stroke?.isSegment == true && n == GlassRender.n
            let local = SIMD2(x0, y0)
            let lineOrigin = clippedLine && isShape ? clipOrigin : start
            let pathOrigin = n == GlassRender.n ? SIMD2<Float>(local &- start) : .zero
            let pathViewport = n == GlassRender.n ? (end ?? SIMD2(n, n)) &- start : nil
            let path = outline?.raster(scale: scale, offset: shift, width: x1 - x0, height: y1 - y0,
                                       origin: pathOrigin, viewport: pathViewport)
                ?? shape.stroke?.raster(scale: scale, offset: shift, width: x1 - x0, height: y1 - y0, origin: lineOrigin &- local)
            // The glass pass re-rasterizes geometric paths in a surface
            // with a one-pixel border, then clips to the fractional frame.
            let vectorMask: [Float]?
            if silhouette != nil, let outline, outline.fontSize == nil, n == GlassRender.n {
                vectorMask = outline.raster(scale: scale, offset: shift, width: x1 - x0, height: y1 - y0,
                                            origin: SIMD2<Float>(local &- clipOrigin),
                                            viewport: pathViewport.map { $0 &+ 2 })
            } else if silhouette != nil, let stroke = shape.stroke, !clippedLine {
                vectorMask = stroke.raster(scale: scale, offset: shift, width: x1 - x0, height: y1 - y0,
                                           origin: clipOrigin &- local)
            } else {
                vectorMask = nil
            }
            let glyphMask = silhouette == nil ? nil : glyph?.raster(
                scale: scale, offset: shift + 1, width: x1 - x0 + 2, height: y1 - y0 + 2)
            let separate = glass != nil || rectStroke || (path == nil && !hasTexture && (start.x | start.y) & 1 != 0)
            for y in y0..<y1 {
                for x in x0..<x1 {
                    let i = y * n + x
                    let j = (y - y0) * (x1 - x0) + x - x0
                    var coverage = path?[j] ??
                        (aligned ? 1 : Self.coverage(x, y, center: center, radii: radii,
                                                   ellipse: shape.ellipse, halfWidth: halfWidth,
                                                   origin: hasTexture ? clipOrigin : start, circle: circle, box: box,
                                                   isDrawn: !isCut))
                    let product = coverage
                    if circle != nil || box != nil { coverage = Color.half(product) }
                    else if strokeAlpha < 1 { coverage = Color.half(coverage * strokeAlpha) }
                    if clippedStroke && coverage < Self.maskThreshold { coverage = 0 }
                    guard coverage > 0 || glyphMask != nil || vectorMask != nil || (separate && silhouette != nil) else { continue }
                    if let previous = silhouette?[i] {
                        let mask = vectorMask?[j] ??
                            glyphMask?[(y - y0 + 1) * (x1 - x0 + 2) + x - x0 + 1] ??
                            (separate && !aligned
                                ? Self.coverage(x, y, center: center, radii: radii, ellipse: shape.ellipse,
                                                halfWidth: halfWidth, origin: rectStroke ? clipOrigin : .zero,
                                                circle: glass, box: glassBox, isDrawn: !isCut) : coverage)
                        let a = (glass != nil || glyphMask != nil) && Color.half(mask) < Self.maskThreshold ? 0 : Color.half(mask)
                        if a != 0 {
                            let share = clips.coverage(x, y) * (bitmap?.sample(x, y, tinted: false).w ?? value.w)
                            let a = Color.half(a * share)
                            let inverse = Color.half(1 - (glass == nil ? a : mask * share))
                            silhouette?[i] = Color.halfFMA(previous, inverse, a)
                        }
                    }
                    guard coverage > 0 else { continue }
                    var pixel = ramp?.sample(x: x, y: y, origin: start) ?? value
                    if let bitmap { pixel = bitmap.sample(x, y, tinted: tinted) }
                    if let pattern {
                        let tile = pattern.tile * scale
                        let item = pattern.rect * scale
                        let tx = dx + tile.x + floorf((Float(x) + 0.5 - dx - tile.x) / tile.z) * tile.z
                        let ty = dy + tile.y + floorf((Float(y) + 0.5 - dy - tile.y) / tile.w) * tile.w
                        let minX = tx + item.x, minY = ty + item.y
                        let maxX = minX + item.z, maxY = minY + item.w
                        if minX.rounded() == minX, minY.rounded() == minY,
                           maxX.rounded() == maxX, maxY.rounded() == maxY {
                            if Float(x) < minX || Float(y) < minY || Float(x) >= maxX || Float(y) >= maxY { continue }
                        } else {
                            let half = SIMD2(item.z, item.w) * 0.5
                            let c = SIMD2(minX, minY) + half
                            coverage *= Self.coverage(x, y, center: c, radii: half, ellipse: false,
                                                      halfWidth: 0, origin: start)
                        }
                    }
                    if pixel.w == 0 { continue }
                    if coverage != 1 { pixel = Self.scale(pixel, by: coverage) }
                    let share = clips.coverage(x, y)
                    if share != 1 {
                        guard share > 0 else { continue }
                        pixel = Self.scale(pixel, by: share)
                    }
                    if image.a[i] != 0, pixel.w != 1 {
                        // Direct shadow draws read the previous coverage from
                        // an 8-bit surface. An intermediate clip keeps half precision.
                        let alpha = byteCoverage ? IconBlend.unorm8(image.a[i]) : image.a[i]
                        let under = Pixel(image.r[i], image.g[i], image.b[i], alpha)
                        pixel = IconBlend.combine(pixel, with: under, mode: 0, surface: .color)
                        // A replacement fill reads only the clip's alpha.
                        if circle != nil && isShape && !byteCoverage && value.w == 1 {
                            pixel.w = Color.halfFMA(alpha, Color.half(1 - product * share), Color.half(coverage * share))
                        }
                    }
                    image.r[i] = pixel.x
                    image.g[i] = pixel.y
                    image.b[i] = pixel.z
                    image.a[i] = pixel.w
                }
            }
        }
    }

    private static func scale(_ pixel: Pixel, by share: Float) -> Pixel {
        Pixel(Color.half(pixel.x * share), Color.half(pixel.y * share), Color.half(pixel.z * share), Color.half(pixel.w * share))
    }

    /// A box that cuts off what is drawn, with the mask that lies in it if any.
    fileprivate struct Clip {
        private let mask: IconMask?
        private let scale: Float
        private let origin, low, high: SIMD2<Float>
        private let start: SIMD2<Int>
        private let isSharp: Bool

        init(_ frame: SIMD4<Float>, mask: IconMask? = nil, scale: Float, origin: SIMD2<Float>, start: SIMD2<Int>) {
            self.mask = mask
            self.scale = scale
            self.origin = origin
            self.start = start
            low = origin + frame.lowHalf * scale
            high = low + frame.highHalf * scale
            isSharp = [low.x, low.y, high.x, high.y].allSatisfy(SVGPaints.Drawing.isAligned)
        }

        /// RenderBox leaves out a box that holds all of what is drawn.
        func cuts(from a: SIMD2<Float>, to b: SIMD2<Float>) -> Bool {
            mask != nil || SVGPaints.Drawing.reaches(from: a, to: b, over: low, high)
        }

        func coverage(_ x: Int, _ y: Int) -> Float {
            let p = SIMD2(Float(x), Float(y)) + 0.5
            let edge: Float = isSharp ? (p.x > low.x && p.y > low.y && p.x < high.x && p.y < high.y ? 1 : 0)
                : SVGPaints.Drawing.coverage(x, y, center: (low + high) * 0.5, radii: (high - low) * 0.5, ellipse: false,
                                             halfWidth: 0, origin: start)
            guard edge > 0, let mask else { return edge }
            return Color.half(mask.sample((p - origin) / scale) * edge)
        }
    }
}

private extension SVGPaints.Drawing.Shape {
    var isBox: Bool { !ellipse && path == nil && stroke == nil && strokeWidth == 0 }
    var isSolid: Bool { if case .solid = paint { true } else { false } }
    var outerFrame: SIMD4<Float> {
        SIMD4(lowHalf: frame.lowHalf - strokeWidth / 2, highHalf: frame.highHalf + strokeWidth)
    }
}

private extension Array where Element == SVGPaints.Drawing.Clip {
    func coverage(_ x: Int, _ y: Int) -> Float {
        reduce(1) { IconColorPipeline.half($0 * $1.coverage(x, y)) }
    }
}
