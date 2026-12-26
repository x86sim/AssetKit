import Foundation

/// The glass passes share one distance field. Keep the red channel as
/// sampled, because glow, translucency and highlight round at different
/// points when converting it to pixels.
struct IconGlass {
    private typealias Color = IconColorPipeline
    private static let n = GlassRender.n

    private(set) var red: [Float]
    private(set) var normal: [SIMD2<Float>]

    init(red: [Float], normal: [SIMD2<Float>]) {
        self.red = red
        self.normal = normal
    }

    /// A layer's glass hides the glass of the layers below it, up to 0.9
    /// pixels outside its own edge.
    mutating func cover(with upper: IconGlass) {
        for i in red.indices where upper.red[i] >= 2039 / 4096 {
            red[i] = upper.red[i]
            normal[i] = upper.normal[i]
        }
    }

    private static func width(_ value: Float, _ x: Float, _ y: Float) -> Float {
        let dx = Color.half(abs(x - value))
        let dy = Color.half(abs(y - value))
        return Color.half(min(2, max(1 / 1024, Color.half(dx + dy))) * Color.half(0.833))
    }

    private static func coverage(_ value: Float, _ width: Float) -> Float {
        GlassRender.sat(Color.half(Color.half(value / width) + 0.5))
    }

    private static func glow(_ d: Float) -> Float {
        Color.half(Color.half(d) / 42.38)
    }

    func translucency(_ amount: Float, bounds: (top: Float, height: Float)) -> [Float] {
        let scale = Float(Self.n + 2) / Float(Self.n)
        let top = bounds.top * scale, height = bounds.height * scale
        let lower = Color.half(1 - amount)
        let upper = Color.half(1 - 0.8 * amount)
        var result = [Float](repeating: 1, count: red.count)
        for y in 0..<Self.n {
            let v = Color.half(GlassRender.sat((Float(y) + 1.5 - top) / height))
            let inner = Color.mix(1, lower, v)
            let outer = Color.mix(upper, Color.half(0.61), v)
            for x in 0..<Self.n {
                let i = y * Self.n + x
                let d = Color.half((red[i] - 0.5) * 409.6)
                guard d > -1 else { continue }
                let t = Color.half(GlassRender.sat(d / 25.8))
                let opacity = GlassRender.sat(Color.mix(outer, inner, t))
                let smooth = Color.half(Color.half(opacity * opacity) * Color.half(3 - 2 * opacity))
                result[i] = Color.mix(1, smooth, GlassRender.sat(Color.half(d + 1)))
            }
        }
        return result
    }

    func illuminate(_ image: inout GlassRender.Image, specular: Bool, brightBackground: Bool, opacity: Float, inset: Int) {
        let glowAlpha = Color.half(0.03 * opacity)
        let keyAlpha = Color.half((brightBackground ? 0.2 : 0.3) * opacity)
        let fillAlpha = Color.half((brightBackground ? 0.04 : 0.08) * opacity)
        let light = Color.half(-0.70710677)
        let n = Self.n
        let size: Float = 409.6

        for i in red.indices {
            let d = (red[i] - 0.5) * size
            guard d > -1 else { continue }
            // The 2×2 fragment quads start at the edge of the render target,
            // including the border allocated for a backdrop read.
            let x = i % n, y = i / n
            let nx = min(n - 1, max(0, ((x + inset) ^ 1) - inset))
            let ny = min(n - 1, max(0, ((y + inset) ^ 1) - inset))
            let dx = (red[y * n + nx] - 0.5) * size
            let dy = (red[ny * n + x] - 0.5) * size
            let u = Self.glow(d)
            let w = Self.width(u, Self.glow(dx), Self.glow(dy))
            let gaussian = Color.half(expf(-0.5 * u * u))
            let glow = Color.half(Self.coverage(u, w) * gaussian)

            func add(_ value: Float) {
                guard value != 0 else { return }
                image.r[i] = Color.half(image.r[i] + value)
                image.g[i] = Color.half(image.g[i] + value)
                image.b[i] = Color.half(image.b[i] + value)
            }
            add(Color.half(glow * glowAlpha))
            guard specular, d > 5, d < 19 else { continue }
            let offset = Color.half(d - 6)
            let width = Self.width(offset, Color.half(dx - 6), Color.half(dy - 6))
            let far = Color.half(GlassRender.sat((12 - offset) / width + 0.5))
            let edge = Color.half(far * Self.coverage(offset, width))
            let t = Color.half(GlassRender.sat(offset / 12))
            let falloff = Color.halfFMA(Color.half(-0.8), Color.half(1 - Color.half(1 - t)), 1)
            let dot = Color.halfFMA(light, normal[i].y, Color.half(light * normal[i].x))

            func highlight(_ threshold: Float, alpha: Float) -> Float {
                let amount = GlassRender.sat((dot - threshold) / Color.half(1 - Color.half(threshold)))
                let intensity = Color.half(edge * Color.half(amount * falloff))
                return Color.half(intensity * alpha)
            }
            add(highlight(-0.309017, alpha: keyAlpha))
            add(highlight(-1000, alpha: fillAlpha))
        }
    }
}
