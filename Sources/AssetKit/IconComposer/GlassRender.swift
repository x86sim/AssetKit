import Foundation

/// Icon Composer pre-render, following the RenderBox display list that IconRendering builds for
/// actool 27.0 (`renderedLegacyCompatibleIconWithConfiguration:forDeviceClass:`; recorded from the
/// framework, glass-lab/FINDINGS-recipe.md). Working space: extended sRGB, gamma-encoded and
/// unclamped (a Display P3 color keeps its components outside 0...1, as RenderBox's),
/// premultiplied Float planes. Per group, back to front: colored or black shadow (blur 22.4,
/// offset +16/+16, plus-darker), backdrop blur 64 inside the shape (blur material), content
/// masked by the translucency shader, glow and two glass highlights (plus-lighter). Then the
/// chiclet rim overlay. Output: sRGB 8-bit BGRA.
enum GlassRender {
    static let n = 1024
    static let count = n * n

    struct Image {
        var r: [Float], g: [Float], b: [Float], a: [Float]
        init(fill r: Float = 0, _ g: Float = 0, _ b: Float = 0, _ a: Float = 0, count: Int = GlassRender.count) {
            self.r = [Float](repeating: r, count: count)
            self.g = [Float](repeating: g, count: count)
            self.b = [Float](repeating: b, count: count)
            self.a = [Float](repeating: a, count: count)
        }
    }

    // MARK: color

    static func toLinear(_ c: Float) -> Float {
        let a = abs(c)
        let v = a <= 0.04045 ? a / 12.92 : powf((a + 0.055) / 1.055, 2.4)
        return c < 0 ? -v : v
    }

    static func toGamma(_ c: Float) -> Float {
        let a = abs(c)
        let v = a <= 0.0031308 ? a * 12.92 : 1.055 * powf(a, 1 / 2.4) - 0.055
        return c < 0 ? -v : v
    }

    // Core Graphics sRGB → Display P3 primaries measured on the linear segment of
    // the transfer curve, with neutral preserved, and the inverse. The small cross
    // terms matter at actool's dark and light cutoffs.
    static let srgbToP3: [Float] = [
        0.82242610, 0.17755701, 0.00001689,
        0.03321983, 0.96679823, -0.00001806,
        0.01707418, 0.07237479, 0.91055103,
    ]
    static let p3ToSRGB: [Float] = [
        1.22500260, -0.22497541, -0.00002719,
        -0.04209227, 1.04207082, 0.00002145,
        -0.01962492, -0.07860997, 1.09823489,
    ]

    static func convert(_ rgb: (Float, Float, Float), _ m: [Float]) -> (Float, Float, Float) {
        let l = (toLinear(rgb.0), toLinear(rgb.1), toLinear(rgb.2))
        return (toGamma(m[0] * l.0 + m[1] * l.1 + m[2] * l.2),
                toGamma(m[3] * l.0 + m[4] * l.1 + m[5] * l.2),
                toGamma(m[6] * l.0 + m[7] * l.1 + m[8] * l.2))
    }

    /// An Icon Composer color as P3 gamma components + alpha.
    static func p3(_ color: IconComposerCompiler.IconColor) -> (Float, Float, Float, Float) {
        let c = color.components.map(Float.init)
        switch color.colorSpaceID {
        case 2, 6: return (c[0], c[0], c[0], c.count > 1 ? c[1] : 1)
        case 3: return (c[0], c[1], c[2], c[3])
        default:
            let p = convert((c[0], c[1], c[2]), srgbToP3)
            return (p.0, p.1, p.2, c[3])
        }
    }

    typealias Stop = (color: (Float, Float, Float, Float), location: Float)

    /// A fill's stops in the working space. An automatic gradient is RenderBox's
    /// `RBColorMakeGradient` (actool 27.3): the color's luma picks how far a second stop moves
    /// toward white, lighter at the top with the color at 0.7, or for a light color darker at
    /// the bottom with the color at 0.3; both first gain 20% saturation.
    static func stops(_ fill: IconComposerCompiler.Fill, monochrome: Bool = false) -> [Stop] {
        func stop(_ r: Float, _ g: Float, _ b: Float, _ a: Float) -> (Float, Float, Float, Float) {
            var channels = IconColorPipeline.RGB(r, g, b)
            if monochrome {
                channels = .init(repeating: 0.2126 * r + 0.7152 * g + 0.0722 * b)
            }
            let c = IconColorPipeline.working(channels)
            return (c.x, c.y, c.z, a)
        }
        func colorStop(_ color: IconComposerCompiler.IconColor) -> (Float, Float, Float, Float) {
            let (r, g, b, a) = p3(color)
            return stop(r, g, b, a)
        }
        switch fill {
        case .solid(let c): return [(colorStop(c), Float(0))]
        case .gradient(let a, let b, _): return [(colorStop(a), Float(0)), (colorStop(b), Float(1))]
        case .automaticGradient(let color):
            // The automatic shade is computed after conversion to Display P3
            // but before rounding the two colors to the display list's halves.
            let (r, g, b, alpha) = p3(color)
            let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let k: Float = y <= 0.25 ? 0.2 : y <= 0.5 ? 0.25 : y <= 0.75 ? 0.3 : -0.1
            func shade(_ v: Float) -> Float {
                let m = v + (v - y) * 0.2
                return sat(k < 0 ? m * (1 + k) : m + (1 - m) * k)
            }
            // Clip each shade before computing its monochrome value.
            let lit = stop(shade(r), shade(g), shade(b), alpha)
            let base = stop(r, g, b, alpha)
            return y <= 0.75 ? [(lit, Float(0)), (base, Float(0.7))] : [(base, Float(0.3)), (lit, Float(1))]
        }
    }

    /// The premultiplied mix of the stops at `t`; layers ease each segment (smoothstep).
    static func sample(_ stops: [Stop], at t: Float, smooth: Bool,
                       projected: Bool = false) -> (Float, Float, Float, Float) {
        guard stops.count == 2 else { return stops[0].color }
        let p = stops[0].color, q = stops[1].color
        typealias Color = IconColorPipeline
        let length = stops[1].location - stops[0].location
        let scale = Color.half(1 / length)
        let bias = Color.half(-stops[0].location / length)
        if !smooth {
            // The cover gradient spans 10% ... 90% of the canvas. On the 1024 px
            // target its interior samples land just below the exact half boundary.
            guard t > 0 else { return p }
            guard t < 1 else { return q }
            let x = Color.gradientPosition(t)
            let u = sat(Color.halfFMA(x, scale, bias))
            func mix(_ a: Float, _ b: Float) -> Float {
                IconColorPipeline.mix(a, b, u)
            }
            return (mix(p.0, q.0), mix(p.1, q.1), mix(p.2, q.2), 1)
        }
        // Smooth layer fills store a cubic per premultiplied component. The
        // two high coefficients are rounded before evaluating the polynomial.
        let u = sat(Color.halfFMA(Color.gradientPosition(t, exactScale: projected), scale, bias))
        func cubic(_ a: Float, _ b: Float) -> Float {
            let c = Color.halfFMA(u, Color.half(2 * (a - b)), Color.half(3 * (b - a)))
            return Color.halfFMA(u, Color.half(u * c), a)
        }
        let alpha = cubic(p.3, q.3)
        guard alpha > 0 else { return (0, 0, 0, 0) }
        func channel(_ a: Float, _ b: Float) -> Float {
            cubic(Color.half(a * p.3), Color.half(b * q.3)) / alpha
        }
        return (channel(p.0, q.0), channel(p.1, q.1), channel(p.2, q.2), alpha)
    }

    /// Where an SVG that librsvg has drawn starts and ends.
    static func bounds(_ a: [Float]) -> SIMD4<Float>? {
        var left = n, top = n, right = 0, bottom = 0
        for y in 0..<n {
            let row = a[(y * n)..<((y + 1) * n)]
            guard let first = row.firstIndex(where: { $0 > 0 }), let last = row.lastIndex(where: { $0 > 0 }) else { continue }
            left = min(left, first - y * n)
            right = max(right, last - y * n + 1)
            top = min(top, y)
            bottom = y + 1
        }
        return bottom > top ? SIMD4(Float(left), Float(top), Float(right), Float(bottom)) : nil
    }

    // MARK: resampling and placement

    static func keys(_ x: Float) -> Float {
        let x = abs(x), a: Float = -0.5
        if x < 1 { return (a + 2) * x * x * x - (a + 3) * x * x + 1 }
        if x < 2 { return a * x * x * x - 5 * a * x * x + 8 * a * x - 4 * a }
        return 0
    }

    /// Cubic (Keys a=-0.5) resampling weights: for each output index that is
    /// on the canvas, 4 (index, weight) taps.
    static func taps(input: Int, output: Int, origin: Int) -> (visible: Range<Int>, taps: [(Int, [Float])]) {
        let low = min(max(0, -origin), output), high = max(low, min(output, n - origin))
        return (low..<high, (low..<high).map { o in
            let x = (Float(o) + 0.5) * Float(input) / Float(output) - 0.5
            let lo = Int(x.rounded(.down)) - 1
            var w = (0..<4).map { keys(Float(lo + $0) - x) }
            let s = w.reduce(0, +)
            w = w.map { $0 / s }
            return (lo, w)
        })
    }

    /// Resamples a plane of an image to `size` and puts it on the canvas at `origin`.
    private struct Placement {
        private let width, height, left, top: Int
        private let columns, rows: (visible: Range<Int>, taps: [(Int, [Float])])
        private let isCopy: Bool

        init(_ image: IconComposerCompiler.LoadedImage, size: (Int, Int), origin: (Int, Int)) {
            (width, height) = image.raster ?? (image.width, image.height)
            (left, top) = origin
            columns = taps(input: width, output: size.0, origin: left)
            rows = taps(input: height, output: size.1, origin: top)
            isCopy = (width, height) == size
        }

        func callAsFunction(_ plane: [Float]) -> [Float] {
            var out = [Float](repeating: 0, count: count)
            for y in rows.visible {
                let start = (top + y) * n + left
                if isCopy {
                    for x in columns.visible { out[start + x] = plane[y * width + x] }
                    continue
                }
                var line = [Float](repeating: 0, count: width)
                let (first, weights) = rows.taps[y - rows.visible.lowerBound]
                for k in 0..<4 {
                    let base = min(max(first + k, 0), height - 1) * width, weight = weights[k]
                    for x in 0..<width { line[x] += plane[base + x] * weight }
                }
                for (x, (first, weights)) in zip(columns.visible, columns.taps) {
                    var sum: Float = 0
                    for k in 0..<4 { sum += line[min(max(first + k, 0), width - 1)] * weights[k] }
                    out[start + x] = sum
                }
            }
            return out
        }
    }

    static func sat(_ x: Float) -> Float { min(max(x, 0), 1) }

    // MARK: render

    struct Output {
        let bgra: [UInt8]
        let gray16: [UInt8]?
    }

    /// A layer at its place on the canvas, in one appearance.
    private struct Part {
        private typealias C = IconComposerCompiler
        private let image: IconComposerCompiler.LoadedImage
        private let placement: Placement
        let size, origin: (Int, Int)
        let fill: IconComposerCompiler.Fill?
        let hasGlass, isVector: Bool
        let opacity: Float
        let mode: UInt32
        /// The glass of an SVG has the shape a fill for the layer has.
        let drawing, shape: SVGPaints.Drawing?
        /// The boxes around what is painted and around the glass.
        let area, glassArea: SIMD4<Float>?

        init(_ layer: IconComposerCompiler.Layer, image: IconComposerCompiler.LoadedImage,
             group: IconComposerCompiler.Group, fill: IconComposerCompiler.Fill?, appearance: Appearance?) {
            let rect = C.placedRect(image: image, layer: layer, group: group)
            let size = (rect.w, rect.h), origin = (rect.ox, rect.oy)
            let placement = Placement(image, size: size, origin: origin)
            self.image = image
            self.placement = placement
            self.fill = fill
            self.size = size
            self.origin = origin
            hasGlass = layer.glass(appearance)
            isVector = layer.imageName(appearance).lowercased().hasSuffix(".svg")
            opacity = C.resolveOpacity(layer.opacities, appearance: appearance)
            mode = C.blendModeWord(C.specializedValue(layer.blends, appearance: appearance))
            shape = image.shape?.fitted(to: size, isFill: fill != nil)
            drawing = fill == nil ? image.drawing?.fitted(to: size) : shape
            if let shape, let drawing {
                area = drawing.extent(size: size, origin: origin)
                glassArea = fill == nil ? shape.extent(size: size, origin: origin) : area
            } else if isVector {
                area = bounds(placement(Self.alpha(image, asShape: fill != nil)))
                glassArea = fill != nil || image.mask == nil ? area : bounds(placement(Self.alpha(image, asShape: true)))
            } else {
                area = SIMD4(Float(origin.0), Float(origin.1), Float(origin.0 + size.0), Float(origin.1 + size.1))
                glassArea = area
            }
        }

        /// What the layer covers, or what its glass does.
        func coverage(asShape: Bool) -> [Float] { placement(Self.alpha(image, asShape: asShape)) }

        private static func alpha(_ image: IconComposerCompiler.LoadedImage, asShape: Bool) -> [Float] {
            asShape ? image.mask?.map { Float($0) / 255 } ?? alpha(image, asShape: false) : image.pixels.map { Float($0.a) / 255 }
        }

        /// A bitmap, or what librsvg has made of an SVG, premultiplied.
        func raster(tinted: Bool) -> Image {
            let pixels = tinted ? image.tintedPixels ?? image.pixels : image.pixels
            let alpha = fill == nil ? pixels.map { Float($0.a) / 255 } : Self.alpha(image, asShape: true)
            var out = Image(count: 0)
            out.r = placement(zip(pixels, alpha).map { Float($0.r) / 255 * $1 })
            out.g = placement(zip(pixels, alpha).map { Float($0.g) / 255 * $1 })
            out.b = placement(zip(pixels, alpha).map { Float($0.b) / 255 * $1 })
            out.a = placement(alpha)
            return out
        }
    }

    static func render(model: IconComposerCompiler.IconModel, images: [String: IconComposerCompiler.LoadedImage],
                       appearance: Appearance?) -> Output {
        var distances = IconDistance.Cache()
        return render(model: model, images: images, appearance: appearance, distances: &distances)
    }

    static func render(model: IconComposerCompiler.IconModel, images: [String: IconComposerCompiler.LoadedImage],
                       appearance: Appearance?, distances: inout IconDistance.Cache) -> Output {
        typealias C = IconComposerCompiler
        let tinted = appearance == .tinted
        var fillForRim = tinted ? nil : Optional(C.backgroundFill(model, appearance: appearance))
        if case .solid(let color)? = fillForRim, color.components.last == 0 {
            // A clear background renders as a fixed gray gradient in light and
            // as system-dark in dark (actool 27.0 flat images, iOS and macOS).
            fillForRim = appearance == .dark ? C.presetFill("system-dark")
                : .gradient(C.IconColor(colorSpaceID: 2, components: [0.886, 1]),
                            C.IconColor(colorSpaceID: 2, components: [0.753, 1]))
        }
        var canvas = Image(fill: 0, 0, 0, 1)
        // The 32 px RGB pattern belongs to the background, including tinted black.
        // An opaque layer hides it and a translucent layer lets it through.
        let opaque = fillForRim.map { fill in
            stops(fill).map { (color: ($0.color.0, $0.color.1, $0.color.2, Float(1)), location: $0.location) }
        }
        let noise = IconColorPipeline.noise
        // A backdrop read adds a one-pixel border to the working target.
        let inset = model.groups.contains { group in
            C.resolveBlur(group.blurs, appearance: appearance) > 0 && group.opacity(appearance) > 0
                && group.layers.contains { $0.glass(appearance) && images[$0.imageName(appearance)] != nil }
        } ? 1 : 0
        func background(row y: Int) -> (Int) -> SIMD3<Float> {
            let t = (Float(y) + 0.5) * (1.25 / Float(n)) - 0.125
            let c = opaque.map { sample($0, at: t, smooth: false) } ?? (0, 0, 0, 1)
            let row = (y + inset) % 32 * 32
            return { x in
                let j = (row + (x + inset) % 32) * 3
                return SIMD3(IconColorPipeline.half(c.0 + noise[j]), IconColorPipeline.half(c.1 + noise[j + 1]),
                             IconColorPipeline.half(c.2 + noise[j + 2]))
            }
        }
        for y in 0..<n {
            let color = background(row: y)
            for x in 0..<n {
                let i = y * n + x, c = color(x)
                canvas.r[i] = c.x
                canvas.g[i] = c.y
                canvas.b[i] = c.z
            }
        }
        let contrast = fillForRim.map(IconRim.contrast)
        var covered = [Float](repeating: 1, count: count)
        for group in model.groups.reversed() {
            let groupOpacity = group.opacity(appearance)
            guard groupOpacity > 0 else { continue }
            let spec = C.resolveShadow(group.shadows, appearance: appearance)
            func fill(_ layer: C.Layer, _ image: C.LoadedImage) -> C.Fill? {
                (appearance == .dark ? C.automaticDarkFill(model, layer: layer, lightShape: image.lightShape) : nil)
                    ?? C.resolveFill(layer.fills, appearance: appearance)
            }
            var shadow = IconShadow(colored: !tinted && spec.kind == "layer-color",
                                    opacity: spec.style == 0 ? 0 : spec.opacity * groupOpacity)
            // An out-of-gamut SVG solid promotes the group's monochrome
            // surface to extended gray. That surface stays in half precision.
            let extended = tinted && group.layers.contains {
                images[$0.imageName(appearance)]?.drawing?.needsExtendedColor == true
            }
            let surface: IconBlend.Surface = tinted && !extended ? .tinted : .color
            var content = Image()
            var glassMask: [Float]?
            var field: IconGlass?
            let lightsLayers = group.lightsLayers(appearance)
            var drawn = false
            // Where the layers with glass are: the translucency fades over it, the backdrop blurs in it.
            var low = SIMD2<Float>(repeating: .infinity), high = SIMD2<Float>(repeating: -.infinity)
            let parts = group.layers.reversed().compactMap { layer in
                images[layer.imageName(appearance)].map {
                    Part(layer, image: $0, group: group, fill: fill(layer, $0), appearance: appearance)
                }
            }
            // The layers of a group share a texture that is as large as all of
            // them. The pixels and the noise of each one count from its corner.
            let painted = parts.filter { $0.opacity > 0 }.compactMap(\.area)
            let page = painted.count > 1 ? SVGPaints.Drawing.enclosing(painted) : nil
            for part in parts {
                let (size, origin, fill) = (part.size, part.origin, part.fill)
                let corner = (page ?? part.area).map { SIMD2(Int($0.x), Int($0.y)) } ?? .zero
                let drawing = fill == nil ? part.drawing : part.drawing?.settled(size: size, origin: origin, shift: 0 &- corner)
                var silhouette = part.hasGlass ? glassMask ?? [Float](repeating: 0, count: count) : nil
                if part.hasGlass { glassMask = nil }
                var placed: Image
                if let drawing, let shape = part.shape?.settled(size: size, origin: origin, shift: SIMD2(1, 1)) {
                    if fill != nil, page == nil, shape.isCut == drawing.isCut {
                        placed = shape.draw(size: size, origin: origin, tinted: tinted, silhouette: &silhouette)
                    } else {
                        var none: [Float]?
                        placed = drawing.draw(size: size, origin: origin, tinted: tinted, silhouette: &none, page: page)
                        if part.hasGlass {
                            _ = shape.draw(size: size, origin: origin, tinted: false, silhouette: &silhouette)
                        }
                    }
                } else {
                    placed = part.raster(tinted: tinted)
                    if part.hasGlass, part.isVector {
                        let covered = fill == nil ? part.coverage(asShape: true) : placed.a
                        for i in 0..<count where covered[i] > 0 {
                            let a = min(covered[i], 1), below = silhouette?[i] ?? 0
                            silhouette?[i] = IconColorPipeline.halfFMA(below, 1 - a, a)
                        }
                    } else if part.hasGlass {
                        IconDistance.addBitmap(placed.a, to: &silhouette!)
                    }
                }
                if part.hasGlass, let area = part.glassArea {
                    low = pointwiseMin(low, area.lowHalf)
                    high = pointwiseMax(high, area.highHalf)
                    drawn = true
                }
                if let silhouette {
                    if lightsLayers {
                        let own = distances.field(silhouette)
                        if field == nil { field = own } else { field?.cover(with: own) }
                    } else {
                        glassMask = silhouette
                    }
                }
                guard part.opacity > 0, let area = part.area else { continue }
                drawn = true
                let layerStops = fill.map { stops($0, monochrome: tinted) }
                if let fillStops = layerStops {
                    let projection = fillStops.count > 1 ? drawing?.layerGradient(
                        size: size, origin: origin, viewport: corner) : nil
                    for y in 0..<n {
                        let row = sample(fillStops, at: (Float(y) + 0.5 - area.y) / (area.w - area.y), smooth: true)
                        for x in 0..<n {
                            let i = y * n + x
                            guard placed.a[i] > 0 else { continue }
                            let c = projection?.sample(x, y).map {
                                sample(fillStops, at: $0.center.z, smooth: true, projected: true)
                            } ?? row
                            let a = placed.a[i] * c.3
                            if fillStops.count > 1 {
                                let j = (((y - corner.y) & 31) * 32 + ((x - corner.x) & 31)) * 3
                                let cover = placed.a[i]
                                func channel(_ value: Float, _ dither: Float) -> Float {
                                    IconColorPipeline.halfFMA(c.3, dither, value * c.3) * cover
                                }
                                placed.r[i] = channel(c.0, noise[j])
                                placed.g[i] = channel(c.1, noise[j + 1])
                                placed.b[i] = channel(c.2, noise[j + 2])
                            } else {
                                placed.r[i] = c.0 * a
                                placed.g[i] = c.1 * a
                                placed.b[i] = c.2 * a
                            }
                            placed.a[i] = a
                        }
                    }
                }
                if tinted, fill == nil, drawing == nil {
                    for i in 0..<count where placed.a[i] > 0 {
                        let v = IconBlend.luma(IconColorPipeline.half(placed.r[i]), IconColorPipeline.half(placed.g[i]),
                                               IconColorPipeline.half(placed.b[i]))
                        placed.r[i] = v
                        placed.g[i] = v
                        placed.b[i] = v
                    }
                }
                shadow?.add(drawing, placed: placed, size: size, origin: origin, extent: area,
                            fill: layerStops, mode: part.mode, opacity: part.opacity)
                IconBlend.draw(placed, on: &content, mode: part.mode, surface: surface, opacity: part.opacity)
            }
            guard drawn else { continue }
            if tinted { IconBlend.resolveTint(&content, extended: extended) }
            shadow?.draw(on: &canvas)
            let tr = C.resolveTranslucency(group.translucency, appearance: appearance)
            if let glassMask { field = distances.field(glassMask) }
            if !(low.y < high.y) { field = nil }
            let blur = C.resolveBlur(group.blurs, appearance: appearance)
            if let field, blur > 0 {
                let backdrop = IconBackdrop(radius: 64 * min(blur, 1), low: low, high: high)
                backdrop.apply(to: &canvas, field: field, background: background)
            }
            let mask = tr > 0 ? field?.translucency(tr, bounds: (low.y, high.y - low.y)) : nil
            IconBlend.draw(content, on: &canvas, mode: group.blendMode(appearance), surface: .canvas,
                           opacity: groupOpacity, mask: mask)
            field?.illuminate(&canvas, specular: group.specular(appearance), brightBackground: contrast == .bright,
                              opacity: groupOpacity, inset: inset)
            let opacityForClip = IconColorPipeline.half(groupOpacity)
            for i in 0..<count where content.a[i] != 0 {
                let k = IconColorPipeline.halfFMA(-content.a[i], opacityForClip, 1)
                covered[i] = IconColorPipeline.half(covered[i] * k)
            }
        }
        if let contrast {
            IconRim.apply(to: &canvas, uncovered: covered, dark: appearance == .dark,
                          contrast: contrast, inset: inset)
        }
        var out = [UInt8](repeating: 255, count: count * 4)
        var converter = IconColorPipeline.Converter()
        let bias = IconColorPipeline.bias
        var monochrome = tinted
        func color(_ i: Int) -> SIMD3<Float> {
            let a = max(canvas.a[i], 1e-6)
            return SIMD3(canvas.r[i] / a, canvas.g[i] / a, canvas.b[i] / a)
        }
        for y in 0..<n {
            for x in 0..<n {
                let i = y * n + x
                let rgb = converter.convert(color(i))
                // CoreUI checks for color on the undithered 8-bit image.
                if monochrome {
                    let g = (Int(rgb.y) + 128) / 257
                    monochrome = (Int(rgb.x) + 128) / 257 == g && (Int(rgb.z) + 128) / 257 == g
                }
                let d = Int(bias[(y % 127) * 127 + x % 127])
                out[i * 4] = UInt8((Int(rgb.z) + d) / 257)
                out[i * 4 + 1] = UInt8((Int(rgb.y) + d) / 257)
                out[i * 4 + 2] = UInt8((Int(rgb.x) + d) / 257)
            }
        }
        guard monochrome else { return Output(bgra: out, gray16: nil) }
        var extended = [UInt8](repeating: 0, count: count * 4)
        for i in 0..<count {
            let j = i * 4
            out[j] = out[j + 1]
            out[j + 2] = out[j + 1]
            let gray = IconColorPipeline.extendedGray(color(i))
            extended[j] = UInt8(truncatingIfNeeded: gray)
            extended[j + 1] = UInt8(gray >> 8)
            extended[j + 3] = 0x3c // opaque (half 1.0)
        }
        return Output(bgra: out, gray16: extended)
    }
}
