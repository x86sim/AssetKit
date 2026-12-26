import Foundation

/// The 1024 px icon has two conic highlights, a white edge and, on very
/// light or dark backgrounds, a contrasting outline. Only the outline
/// participates in the cutout made by the foreground layers.
enum IconRim {
    private typealias Color = IconColorPipeline
    private typealias RGB = Color.RGB
    private static let n = GlassRender.n

    private struct Pixel {
        var index: Int
        var first: Float
        var second: Float
        var edge: Float
        var outlineRamp: Float
    }

    /// The conic gradient uses an approximation to atan2 on the ratio of
    /// the difference and sum of the two absolute coordinates.
    private static func turn(_ x: Float, _ y: Float) -> Float {
        let v = (x - copysignf(y, x)) * IconShaderMath.reciprocal(abs(x) + abs(y))
        let t = v * v
        var p = Float(0.086615875).addingProduct(-0.012341008, t)
        p = Float(-0.282274455).addingProduct(p, t)
        p = Float(0.992956102).addingProduct(p, t)
        let origin: Float = x < 0 ? -2.356194496 : -0.785398185
        let theta = origin.addingProduct(p, v)
        let angle = y < 0 ? theta : -theta
        return Color.half(GlassRender.sat((angle < 0 ? angle + 6.283185482 : angle) * 0.159154937))
    }

    /// A shape-preserving cubic through 257 equally spaced alpha stops.
    private struct Lobe {
        let coefficients: [SIMD4<Float>]

        init(direction: Double, width: Double) {
            let threshold = cos(width * .pi / 180)
            let stops: [Float] = (0...256).map { i in
                let theta = (Double(i) / 128 - direction / 180) * .pi
                return Float(Float16(max(0, (cos(theta) - threshold) / (1 - threshold))))
            }
            func slope(_ a: Float, _ b: Float) -> Float {
                if (a < 0) != (b < 0) { return 0 }
                return copysignf(min(abs(a + b) / 2, 3 * min(abs(a), abs(b))), a)
            }
            coefficients = (0..<256).map { i in
                let a = stops[i], b = stops[i + 1], delta = b - a
                let start = slope(i == 0 ? 0 : a - stops[i - 1], delta)
                // The terminal stop is held separately from the segments.
                let end = slope(delta, i + 2 < 256 ? stops[i + 2] - b : 0)
                let p = a.addingProduct(start, 1 / 3), q = b.addingProduct(end, -1 / 3)
                return SIMD4(a, Color.half(start), Color.half(3 * (a - 2 * p + q)),
                             Color.half(delta.addingProduct(3, p - q)))
            }
        }

        func alpha(_ turn: Float) -> Float {
            let t = turn == 1 ? 0 : turn * 256
            let i = Int(t), u = t - Float(i), c = coefficients[i]
            return Color.halfFMA(u, Color.halfFMA(u, Color.halfFMA(u, c.w, c.z), c.y), c.x)
        }
    }

    private static let corner: Float = 293.76 // 1.275 times the nominal corner radius of 230.4

    /// A continuous corner uses a polynomial correction to the distance
    /// from a circular arc. Coordinates and lengths share the draw's scale.
    private static func distance(_ x: Float, _ y: Float, end: Float, radius: Float) -> Float {
        let u = abs(x) - end, v = abs(y) - end
        let dx = max(0, u), dy = max(0, v)
        let a = min(dx, dy)
        let delta = IconShaderMath.radialDistance(dx, dy, radius: radius)
        let far = max(dx, dy) + max(0, -delta) * 0.25
        let sum = (a * 0.361).addingProduct(0.639, far)
        let t = sum > 0 ? a * IconShaderMath.reciprocal(sum) : 0
        let p = Float(-0.89735).addingProduct(t, Float(1.346025).addingProduct(-0.53841, t))
        let correction = t * ((t * t) * radius)
        return -min(max(u, v), 0) - delta.addingProduct(correction, p)
    }

    private struct Stroke {
        let inverse, radius, end, width: Float
        let projection: IconProjection

        init(halfWidth: Float, border: Int) {
            let extent = 1 + halfWidth
            let side = 1024 + 2 * extent
            inverse = IconShaderMath.primitiveInverse(side)
            radius = corner * inverse
            end = (512 - corner) * inverse
            width = halfWidth * inverse
            let inset = ((corner - halfWidth) * 0.29289323 + extent + extent) * (1 / side)
            let aspect = side * inverse
            projection = IconProjection(center: .init(repeating: 512), size: .init(repeating: side),
                                        inset: SIMD2(inset / aspect, inset), origin: .init(repeating: -border),
                                        limit: n, aspect: aspect)
        }

        func ramp(_ quad: IconProjection.Quad) -> Float {
            func offset(_ p: SIMD4<Float>) -> Float {
                width - abs(distance(p.x, p.y, end: end, radius: radius))
            }
            let d = offset(quad.center)
            if d >= 2 * inverse { return 1 }
            if d <= -2 * inverse { return 0 }
            let span = Color.half(abs(offset(quad.horizontal) - d) + abs(offset(quad.vertical) - d))
            guard span > 0 else { return d > 0 ? 1 : 0 }
            return Color.half(GlassRender.sat(d / span + 0.5))
        }
    }

    // Both the outer fade and foreground cutout clip the first product
    // of smoothstep. Rounding the completed stroke before clipping changes
    // partially covered pixels.
    private static func coverage(_ t: Float, clip: Float) -> Float {
        guard clip > 1 / 1024 else { return 0 }
        return Color.half(Color.half(clip * Color.half(t * t)) * Color.half(3 - 2 * t))
    }

    /// Cache only the geometry. The output depends on the backdrop, blend
    /// order, and foreground coverage at every pixel.
    private static let pixels = projected(border: 0)
    private static let insetPixels = projected(border: 1)

    private static func projected(border: Int) -> [Pixel] {
        let first = Lobe(direction: 225, width: 78), second = Lobe(direction: 45, width: 65)
        let stroke = Stroke(halfWidth: 22, border: border), outline = Stroke(halfWidth: 4 / 3, border: border)
        // The inverse clip extends by one nominal target width on each
        // side. Its viewport includes the allocation padding after the border.
        let extent = n + 2 * border
        let side = Float(n + 2 * extent)
        let inverse = IconShaderMath.primitiveInverse(side)
        let clip = IconProjection(maskCenter: .init(repeating: Float(n) * 0.5), side: side,
                                  aspect: side * inverse, origin: .init(repeating: -border),
                                  extent: .init(repeating: extent))
        let slope = Color.half(Color.half(1 / 22) * side)
        var pixels: [Pixel] = []
        pixels.reserveCapacity(n * 100)
        for y in 0..<n {
            for x in 0..<n where min(x, y, n - 1 - x, n - 1 - y) < 100 {
                guard let point = clip.sample(x, y)?.center else { continue }
                let d = distance(point.x, point.y, end: (512 - corner) * inverse, radius: corner * inverse)
                guard abs(d) * side < 24 else { continue }
                let fade = Color.half(1 - Color.half(GlassRender.sat(d * slope)))
                guard fade > 1 / 1024, let quad = stroke.projection.sample(x, y) else { continue }
                let edge = coverage(stroke.ramp(quad), clip: fade)
                guard edge > 0 else { continue }
                let angle = turn(quad.center.z, quad.center.w)
                let line = outline.projection.sample(x, y).map { outline.ramp($0) } ?? 0
                pixels.append(Pixel(index: y * n + x,
                                    first: Color.half(edge * first.alpha(angle)),
                                    second: Color.half(edge * second.alpha(angle)),
                                    edge: edge, outlineRamp: line))
            }
        }
        return pixels
    }

    /// A white gradient map has 65 premultiplied stops. The extended
    /// white of the highlights goes through the same P3 conversion as a fill.
    private static let bright = Color.working(RGB(repeating: 1.1)).x

    private static func band(_ rgb: RGB, _ noise: RGB, mask: Float, opacity: Float, white: Float) -> RGB {
        guard mask > 0 else { return rgb }
        let position = mask * 64
        let i = position.rounded(.down), u = position - i
        let left = Color.half(i * (white / 64)), right = Color.half((i + 1) * (white / 64))
        let source = Color.halfFMA(u, right, Color.half(left * (1 - u)))
        // The inverse alpha is fused separately from the source color.
        let k = Color.halfFMA(-mask, opacity, 1)
        func channel(_ d: Float, _ noise: Float) -> Float {
            let v = Color.halfFMA(noise, mask, source)
            return Color.halfFMA(k, d, Color.half(v * opacity))
        }
        return RGB(channel(rgb.x, noise.x), channel(rgb.y, noise.y), channel(rgb.z, noise.z))
    }

    enum Contrast { case dark, normal, bright }

    static func contrast(_ fill: IconComposerCompiler.Fill) -> Contrast {
        // The rim and the glass highlights use the stored colors. The earlier
        // dark-appearance decision uses the unrounded source.
        func lightness(_ value: IconComposerCompiler.IconColor) -> Double {
            var stored = value
            stored.written = nil
            return IconComposerCompiler.lightness(stored)
        }
        let level: Double
        switch fill {
        case .solid(let c): level = lightness(c)
        case .automaticGradient(let c): level = max(0.2, lightness(c))
        case .gradient(let a, let b, _):
            level = max(lightness(a), lightness(b))
        }
        if level < 0.2 { return .dark }
        return level >= 0.99 ? .bright : .normal
    }

    static func apply(to canvas: inout GlassRender.Image, uncovered: [Float], dark: Bool,
                      contrast: Contrast, inset: Int) {
        let outline = Color.half(contrast == .dark ? 0.15 : 0.12)
        let first = Color.half(dark ? 0.4 : 0.6)
        let second = Color.half(dark ? 0.25 : 0.4)
        let base = Color.half(dark ? 0.05 : 0.08)
        let pattern = Color.noise
        for p in inset == 0 ? pixels : insetPixels {
            let i = p.index, x = i % n, y = i / n
            let j = (((y + inset) & 31) * 32 + ((x + inset) & 31)) * 3
            let noise = RGB(pattern[j], pattern[j + 1], pattern[j + 2])
            var rgb = RGB(canvas.r[i], canvas.g[i], canvas.b[i])
            rgb = band(rgb, noise, mask: p.first, opacity: first, white: bright)
            rgb = band(rgb, noise, mask: p.second, opacity: second, white: bright)
            rgb = band(rgb, noise, mask: p.edge, opacity: base, white: 1)
            if contrast != .normal, p.outlineRamp > 0 {
                let coverage = coverage(p.outlineRamp, clip: uncovered[i])
                let k = Color.halfFMA(-coverage, outline, 1)
                let s = contrast == .dark ? Color.half(coverage * outline) : 0
                rgb = RGB(Color.halfFMA(k, rgb.x, s), Color.halfFMA(k, rgb.y, s), Color.halfFMA(k, rgb.z, s))
            }
            canvas.r[i] = rgb.x
            canvas.g[i] = rgb.y
            canvas.b[i] = rgb.z
        }
    }
}
