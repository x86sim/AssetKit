import Foundation

/// Premultiplied components in the extended sRGB working space. The surface
/// a draw targets determines where the hardware rounds its blend operation.
enum IconBlend {
    private typealias Color = IconColorPipeline
    typealias Pixel = SIMD4<Float>

    enum Surface {
        case canvas, color, tinted, shadow
        var isUnorm: Bool { self == .tinted || self == .shadow }
    }

    private static func byte(_ value: Float) -> Int {
        Int((GlassRender.sat(value) * 255).rounded(.toNearestOrEven))
    }

    static func unorm8(_ value: Float) -> Float {
        Color.half(Float(byte(value)) / 255)
    }

    static func luma(_ r: Float, _ g: Float, _ b: Float) -> Float {
        let red = Color.half(r * Color.half(0.2126))
        let rg = Color.halfFMA(g, Color.half(0.7152), red)
        return Color.halfFMA(b, Color.half(0.0722), rg)
    }

    static func resolveTint(_ image: inout GlassRender.Image, extended: Bool) {
        for i in image.a.indices where image.a[i] > 0 {
            let rgb = Color.RGB(image.r[i], image.g[i], image.b[i])
            let a = image.a[i]
            let gray = Color.gray(rgb, alpha: a)
            let y = extended ? gray : Color.reloadGray(byte(gray), alpha: byte(a))
            image.r[i] = y
            image.g[i] = y
            image.b[i] = y
        }
    }

    static func combine(_ source: Pixel, with backdrop: Pixel, mode: UInt32, surface: Surface) -> Pixel {
        let a = source.w, b = backdrop.w
        let inverse = Color.half(1 - a), behind = Color.half(1 - b)
        let sum = Color.half(a + b)
        let alpha: Float
        switch mode {
        case 26, 27: alpha = GlassRender.sat(sum)
        case 0, 2: alpha = Color.halfFMA(inverse, b, a)
        default: alpha = Color.halfFMA(behind, a, b)
        }

        func channel(_ s: Float, _ d: Float) -> Float {
            let overlap: Float
            switch mode {
            case 1:
                let factor = Color.half(inverse + s)
                if surface == .tinted { return Color.halfFMA(s, behind, Color.half(d * factor)) }
                return Color.halfFMA(factor, d, Color.half(s * behind))
            case 3:
                if d <= b * 0.5 {
                    overlap = Color.half(2 * s * d)
                } else {
                    let screen = Color.halfFMA(d, Color.half(a - s), Color.half(s * b))
                    overlap = Color.half(2 * screen - Color.half(a * b))
                }
            case 4: overlap = min(Color.half(d * a), Color.half(s * b))
            case 5: overlap = max(Color.half(d * a), Color.half(s * b))
            case 8:
                let square = Color.half(d * d)
                let bias = Color.half(Color.half(a - 2 * s) * square)
                let curve = Color.half(bias / max(b, Color.half(0.005)))
                let factor = Color.half(behind + 2 * d)
                if surface == .tinted { return Color.halfFMA(s, factor, Color.halfFMA(d, inverse, curve)) }
                let value = Color.halfFMA(d, inverse, Color.halfFMA(s, factor, curve))
                return surface == .canvas ? max(0, value) : value
            case 9:
                if s <= a * 0.5 {
                    overlap = Color.half(2 * s * d)
                } else {
                    overlap = Color.halfFMA(-2 * Color.half(b - d), Color.half(a - s), Color.half(a * b))
                }
            case 26: return Color.half(Color.half(s + d) + Color.half(alpha - sum))
            case 27: return Color.half(s + d)
            default:
                // Normal and screen use the same operation with different
                // factors. A draw directly onto the canvas first rounds
                // the attenuated destination, then adds the source.
                let k = mode == 2 ? Color.half(1 - s) : inverse
                if surface == .canvas { return Color.half(s + Color.half(d * k)) }
                return Color.halfFMA(d, k, s)
            }
            return Color.halfFMA(d, inverse, Color.halfFMA(s, behind, overlap))
        }
        let r = channel(source.x, backdrop.x)
        let g = channel(source.y, backdrop.y)
        let bColor = channel(source.z, backdrop.z)
        if surface.isUnorm {
            return Pixel(unorm8(r), unorm8(g), unorm8(bColor), unorm8(alpha))
        }
        return Pixel(r, g, bColor, alpha)
    }

    static func draw(_ source: GlassRender.Image, on destination: inout GlassRender.Image, mode: UInt32,
                     surface: Surface, opacity: Float = 1, mask: [Float]? = nil) {
        let opacity = Color.half(opacity)
        guard opacity > 0 else { return }
        // A glass mask on a blend group interpolates between the backdrop
        // and the blended pixel. The ordinary source-over draw instead
        // uses the mask as coverage on its input.
        let maskedBlend = mode != 0 && mask != nil
        for i in source.a.indices where source.a[i] != 0 {
            let amount = maskedBlend ? opacity : mask.map { Color.half(opacity * Color.half($0[i])) } ?? opacity
            // A non-normal layer blend first draws its source to a texture.
            func component(_ c: Float) -> Float {
                let v = Color.half(c * amount)
                return surface == .tinted && mode != 0 ? unorm8(v) : v
            }
            let a = component(source.a[i])
            let r = component(source.r[i])
            let g = component(source.g[i])
            let b = component(source.b[i])
            if destination.a[i] == 0 || (a == 1 && mode == 0) {
                if surface.isUnorm {
                    destination.r[i] = unorm8(r)
                    destination.g[i] = unorm8(g)
                    destination.b[i] = unorm8(b)
                    destination.a[i] = unorm8(a)
                } else {
                    destination.r[i] = r
                    destination.g[i] = g
                    destination.b[i] = b
                    destination.a[i] = a
                }
                continue
            }
            let backdrop = Pixel(destination.r[i], destination.g[i], destination.b[i], destination.a[i])
            var pixel = combine(Pixel(r, g, b, a), with: backdrop, mode: mode, surface: surface)
            if maskedBlend, let mask {
                for j in 0..<4 { pixel[j] = Color.mix(backdrop[j], pixel[j], mask[i]) }
            }
            destination.r[i] = pixel.x
            destination.g[i] = pixel.y
            destination.b[i] = pixel.z
            destination.a[i] = pixel.w
        }
    }
}
