import Foundation

/// A shadow is a second draw of the group's layers. RenderBox blurs every layer
/// on its own and only then composites them in an 8-bit texture, which it draws
/// below the group.
struct IconShadow {
    typealias Image = GlassRender.Image
    private typealias Color = IconColorPipeline
    private let colored: Bool
    private let opacity: Float
    private var texture = Image()

    init?(colored: Bool, opacity: Float) {
        guard opacity > 0 else { return nil }
        self.colored = colored
        self.opacity = Color.half(opacity * (colored ? 0.5 : 0.1))
    }

    mutating func add(_ drawing: SVGPaints.Drawing?, placed: Image, size: (Int, Int), origin: (Int, Int),
                      extent: SIMD4<Float>, fill: [GlassRender.Stop]?, mode: UInt32, opacity: Float) {
        let layer = Layer(drawing, placed: placed, size: size, origin: origin, extent: extent, fill: fill)
        let blurred = layer.blurred(colored: colored)
        // The layer's opacity is applied after filtering, when the shadow is scaled up.
        IconBlend.draw(blurred, on: &texture, mode: mode, surface: .shadow, opacity: opacity)
    }

    func draw(on canvas: inout Image) {
        for i in texture.a.indices {
            let a = texture.a[i]
            guard a > 0 else { continue }
            let delta = Color.half(1 - Color.halfFMA(a, opacity, 1))
            canvas.r[i] = Color.half(canvas.r[i] + delta)
            canvas.g[i] = Color.half(canvas.g[i] + delta)
            canvas.b[i] = Color.half(canvas.b[i] + delta)
            if colored {
                let s = Color.loadDisplayP3(Color.RGB(texture.r[i], texture.g[i], texture.b[i]) / a)
                let weight = Color.half(a * opacity)
                canvas.r[i] = Color.halfFMA(s.x, weight, canvas.r[i])
                canvas.g[i] = Color.halfFMA(s.y, weight, canvas.g[i])
                canvas.b[i] = Color.halfFMA(s.z, weight, canvas.b[i])
            }
        }
    }
}

/// RenderBox displaces a layer before rasterization and filters the smaller 8-bit surface.
private struct Layer {
    typealias Image = GlassRender.Image
    private typealias Color = IconColorPipeline
    private static let kernel = IconFilter.blurKernel(sigma: 5.25, reduced: false)
    private static let reducedKernel = IconFilter.blurKernel(sigma: 5.25, reduced: true)
    private let scale: Float
    private let side: Int
    private let offset: Float
    private let extraPass: Bool
    private let bounds: SIMD4<Float>
    private var content = Image(count: 0)

    init(_ drawing: SVGPaints.Drawing?, placed: Image, size: (Int, Int), origin: (Int, Int),
         extent: SIMD4<Float>, fill: [GlassRender.Stop]?) {
        // An intermediate mask is drawn at twice the resolution of the
        // Gaussian filter. Reserve the same support in canvas coordinates.
        extraPass = drawing?.needsOffscreenPaint == true
        let factor = extraPass ? 2 : 1
        scale = Float(15 * factor) / 64
        side = 274 * factor
        offset = Float(17 * factor) + 16 * scale
        // Direct draws include the sampling margin of each primitive.
        // A fill through a separate mask uses the unexpanded mask bounds.
        let direct = fill == nil ? drawing?.extent(size: size, origin: origin, pixel: 1 / scale) : nil
        bounds = direct ?? extent
        guard let drawing else {
            content = reduce(placed)
            return
        }
        var unused: [Float]?
        content = drawing.draw(size: size, origin: origin, tinted: false,
                               silhouette: &unused, side: side, zoom: scale,
                               offset: SIMD2(repeating: offset), clipFill: fill != nil,
                               shadowOrigin: cropOrigin)
        guard let fill else { return }
        for y in 0..<side {
            let t = ((Float(y) + 0.5 - offset) / scale - extent.y) / (extent.w - extent.y)
            let c = GlassRender.sample(fill, at: t, smooth: true)
            for x in 0..<side {
                let i = y * side + x
                let a = content.a[i] * c.3
                content.a[i] = a
                content.r[i] = c.0 * a
                content.g[i] = c.1 * a
                content.b[i] = c.2 * a
            }
        }
    }

    private func reduce(_ source: Image) -> Image {
        let n = GlassRender.n
        let factor = extraPass ? 2 : 4
        let level = n / factor
        // A bitmap uses a reduced mip level before the displaced cubic
        // draw. Both the mip level and the shadow target store UNorm8.
        let axis = (0..<side).map { x -> (Int, SIMD4<Float>) in
            let p = (Float(x) + 0.5 - offset) / (Float(factor) * scale)
            let u = (p * 256).rounded() / 256 - 0.5
            let i = Int(u.rounded(.down))
            let t = u - Float(i)
            return (i, SIMD4(GlassRender.keys(t + 1), GlassRender.keys(t),
                             GlassRender.keys(1 - t), GlassRender.keys(2 - t)))
        }
        func plane(_ data: [Float]) -> [Float] {
            var mip = [Float](repeating: 0, count: level * level)
            for y in 0..<level {
                for x in 0..<level {
                    var sum: Float = 0
                    for row in 0..<factor {
                        let j = (y * factor + row) * n + x * factor
                        var line = data[j] + data[j + 1]
                        if factor == 4 { line = line + data[j + 2] + data[j + 3] }
                        sum += line
                    }
                    let average = Color.half(sum / Float(factor * factor))
                    mip[y * level + x] = (GlassRender.sat(average) * 255).rounded(.toNearestOrEven)
                }
            }
            var result = [Float](repeating: 0, count: side * side)
            for y in 0..<side {
                let (top, v) = axis[y]
                guard top >= -1, top < level else { continue }
                for x in 0..<side {
                    let (left, u) = axis[x]
                    guard left >= -1, left < level else { continue }
                    var sample: Float = 0
                    for j in 0..<4 {
                        let row = min(level - 1, max(0, top + j - 1)) * level
                        var line: Float = 0
                        for k in 0..<4 {
                            line.addProduct(mip[row + min(level - 1, max(0, left + k - 1))], u[k])
                        }
                        sample.addProduct(line, v[j])
                    }
                    result[y * side + x] = IconFilter.unormSample(sample)
                }
            }
            return result
        }
        var image = Image(count: side * side)
        image.a = plane(source.a)
        image.r = plane(source.r)
        image.g = plane(source.g)
        image.b = plane(source.b)
        return image
    }

    private func blur(_ plane: [Float]) -> [Float] {
        if extraPass {
            let small = IconFilter.reduce(plane, side: side, bytes: true)
            let result = IconFilter.blur(small, side: side / 2, taps: Self.reducedKernel, bytes: true)
            return IconFilter.expand(result, side: side, bytes: true)
        }
        return IconFilter.blur(plane, side: side, taps: Self.kernel, bytes: true)
    }

    // The blurred texture is a crop of the displaced layer. Its quad
    // snaps to the subpixel grid before interpolation. Even a small shift
    // changes which way a half-precision filter weight rounds.
    private var cropLow: SIMD2<Float> {
        let factor = extraPass ? 2 : 1
        let low = SIMD2(bounds.x, bounds.y) + 16
        let a = low * scale - Float(15 * factor)
        return a.clamped(lowerBound: .zero, upperBound: .init(repeating: Float(240 * factor - 1)))
    }

    private var cropOrigin: SIMD2<Int> {
        let factor = extraPass ? 2 : 1
        // GaussianBlur expands the region of interest by 1.5 texels
        // before rounding out. The sampler needs one more texel outside it.
        return (17 * factor - 1) &+ SIMD2<Int>((cropLow - 1.5).rounded(.down))
    }

    /// The blurred layer in canvas coordinates, premultiplied (Display P3); a neutral shadow needs just its alpha.
    func blurred(colored: Bool) -> Image {
        let n = GlassRender.n
        var image = Image()
        let factor = extraPass ? 2 : 1
        let start = cropLow.rounded(.down)
        let high = SIMD2(bounds.z, bounds.w) + 16
        let b = (high * scale).rounded(.up) + Float(15 * factor)
        let end = b.clamped(lowerBound: start + 1, upperBound: .init(repeating: Float(240 * factor)))
        let pixelSize = 1 / scale
        let offset = start * pixelSize
        let span = (end - start) * pixelSize
        let left = (offset * 256).rounded(.toNearestOrEven) / 256
        let right = ((offset + span) * 256).rounded(.toNearestOrEven) / 256
        let size = right - left
        func axis(_ i: Int) -> [IconFilter.Axis] {
            let origin = cropOrigin[i]
            let border = 17 * factor + Int(start[i]) - origin
            let length = end[i] - start[i]
            let texture = Float((Int(length) + border + 3 + 31) & ~31)
            // The image transform is stored as floats in pixels, inverted
            // in double precision, then applied to clip-space coordinates.
            let extent = Double(texture * span[i] / length)
            let shift = offset[i] - span[i] * Float(border) / length
            let midpoint = Float(n) * 0.5
            let ratio = Float(Double(midpoint) / extent)
            let bias = Float((Double(midpoint) - Double(shift)) / extent)
            let clip = offset[i] / midpoint - 1
            let first = bias.addingProduct(clip, ratio)
            let last = bias.addingProduct(clip + span[i] / midpoint, ratio)
            let positions = IconProjection.axis(first, last, length: size[i], breadth: size[1 - i],
                                                origin: left[i], count: n)
            return positions.map { IconFilter.Axis($0 * texture, limit: side, origin: origin) }
        }
        let horizontal = axis(0), vertical = axis(1)
        let low = SIMD2<Int>(left.rounded(.down).clamped(lowerBound: .zero, upperBound: .init(repeating: Float(n))))
        let top = SIMD2<Int>(right.rounded(.up).clamped(lowerBound: .zero, upperBound: .init(repeating: Float(n))))
        func scaled(_ plane: [Float], to path: WritableKeyPath<Image, [Float]>) {
            let small = blur(plane)
            for y in low.y..<top.y {
                for x in low.x..<top.x {
                    image[keyPath: path][y * n + x] = IconFilter.sample(small, side: side, horizontal[x], vertical[y], bytes: true)
                }
            }
        }
        scaled(content.a, to: \.a)
        guard colored else { return image }
        var color = content
        for i in color.a.indices where color.a[i] > 0 {
            let a = color.a[i]
            let c = Color.displayP3(Color.RGB(color.r[i], color.g[i], color.b[i]) / a) * a
            color.r[i] = Color.half(c.x)
            color.g[i] = Color.half(c.y)
            color.b[i] = Color.half(c.z)
        }
        scaled(color.r, to: \.r)
        scaled(color.g, to: \.g)
        scaled(color.b, to: \.b)
        return image
    }
}
