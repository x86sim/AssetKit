import Foundation

/// A glass material samples a snapshot of the layers behind it. The snapshot
/// and both Gaussian passes use half precision, including extended colors.
struct IconBackdrop {
    private typealias Color = IconColorPipeline
    private static let n = GlassRender.n
    private let shrink: Bool
    private let downX, downY, upX, upY: [IconFilter.Axis]
    private let kernel: [IconFilter.Tap]

    // A material packs its mask above the reduced snapshot. The quad's
    // intercepts reset at the backing texture's tile boundaries, including
    // the rows occupied by the mask.
    init(radius: Float, low: SIMD2<Float>, high: SIMD2<Float>) {
        var scale = min(1, 5.25 / radius)
        shrink = scale < 0.125
        if shrink { scale *= 2 }
        kernel = IconFilter.blurKernel(sigma: min(radius, 5.25), reduced: shrink)
        let n = Self.n
        let minPoint = low.clamped(lowerBound: .zero, upperBound: .init(repeating: Float(n))).rounded(.down)
        let maxPoint = high.clamped(lowerBound: minPoint, upperBound: .init(repeating: Float(n))).rounded(.up)
        let mask = SIMD2<Int>(maxPoint - minPoint) &+ 4
        let support = shrink ? 30 : 15
        let start = SIMD2<Int>(((minPoint - 1) * scale).rounded(.down)) &- (support + 1)
        let end = SIMD2<Int>(((maxPoint + 1) * scale).rounded(.up)) &+ (support + 1)
        let size = (end &- start &+ 1) & -2
        let origin = SIMD2(0, mask.y)
        let packed = (SIMD2(max(mask.x, size.x), mask.y + size.y) &+ 31) & -32
        let canvas = (n + 2 + 31) & ~31
        let pixel = 1 / scale

        // A draw maps the source rectangle into clip space, then interpolates
        // normalized texture coordinates starting at the destination tile.
        func axis(_ i: Int, up: Bool) -> [IconFilter.Axis] {
            let source = Float(up ? packed[i] : canvas)
            let midpoint = Float(up ? canvas : packed[i]) * 0.5
            let length = SIMD2<Float>(size)
            let texel = Float(origin[i])
            let span: SIMD2<Float>, from: SIMD2<Float>
            let imageStart, imageSpan: Float
            if up {
                // Both the filter support and a one-texel sampling border
                // lie outside the rectangle drawn back onto the canvas.
                let margin = Float(support + 1)
                imageSpan = length[i] - 2 * margin
                imageStart = texel + margin
                span = (length - 2 * margin) * pixel
                from = (SIMD2<Float>(start) + margin) * pixel + 1
            } else {
                imageSpan = length[i] * pixel
                imageStart = Float(start[i]) * pixel + 1
                span = length
                from = SIMD2<Float>(origin)
            }
            let offset = from[i]
            let extent = Double(source * span[i] / imageSpan)
            let shift = offset - imageStart * span[i] / imageSpan
            let ratio = Float(Double(midpoint) / extent)
            let bias = Float((Double(midpoint) - Double(shift)) / extent)
            let clip = Float(-1).addingProduct(offset, 1 / midpoint)
            let first = bias.addingProduct(clip, ratio)
            let last = bias.addingProduct(clip + span[i] * (1 / midpoint), ratio)
            let left = (from * 256).rounded(.toNearestOrEven) / 256
            let right = ((from + span) * 256).rounded(.toNearestOrEven) / 256
            let bounds = right - left
            let skip = up ? 1 : origin[i]
            let count = up ? n : size[i]
            let values = IconProjection.axis(first, last, length: bounds[i], breadth: bounds[1 - i],
                                             origin: left[i], count: skip + count)
            return values.dropFirst(skip).map {
                IconFilter.Axis($0 * source, limit: up ? size[i] : n + 2, origin: up ? -origin[i] : 0)
            }
        }
        downX = axis(0, up: false)
        downY = axis(1, up: false)
        upX = axis(0, up: true)
        upY = axis(1, up: true)
    }

    private func apply(_ plane: inout [Float], target: [Float], mask: [Float]) {
        let n = Self.n, side = max(downX.count, downY.count)
        var snapshot = [Float](repeating: 0, count: side * side)
        for y in 0..<side {
            let v = downY[min(y, downY.count - 1)]
            for x in 0..<side {
                let u = downX[min(x, downX.count - 1)]
                snapshot[y * side + x] = IconFilter.sample(target, side: n + 2, u, v, bytes: false)
            }
        }
        if shrink { snapshot = IconFilter.reduce(snapshot, side: side, bytes: false) }
        snapshot = IconFilter.blur(snapshot, side: shrink ? side / 2 : side, taps: kernel, bytes: false)
        if shrink { snapshot = IconFilter.expand(snapshot, side: side, bytes: false) }
        for y in 0..<n {
            for x in 0..<n {
                let i = y * n + x, a = mask[i]
                guard a > 0 else { continue }
                let value = IconFilter.sample(snapshot, side: side, upX[x], upY[y], bytes: false)
                // This is a canvas blend. Both products round before addition.
                let under = Color.half(Color.half(1 - a) * plane[i])
                plane[i] = Color.half(under + Color.half(value * a))
            }
        }
    }

    /// `background` paints the border of the working target, which no layer reaches.
    func apply(to image: inout GlassRender.Image, field: IconGlass, background: (Int) -> (Int) -> SIMD3<Float>) {
        let red = field.red, n = Self.n
        var mask = [Float](repeating: 0, count: red.count)
        for i in red.indices {
            let r = red[i]
            let dx = abs(r - red[i ^ 1])
            let dy = abs(r - red[i ^ n])
            let width = Color.half(dx + dy)
            mask[i] = width == 0 ? (r >= 0.5 ? 1 : 0)
                : GlassRender.sat(Color.half(0.5 + Color.half((r - 0.5) / width)))
        }
        let side = n + 2
        for (channel, plane) in [\GlassRender.Image.r, \.g, \.b].enumerated() {
            var target = [Float](repeating: 0, count: side * side)
            for y in 0..<side {
                let inside = 1...n ~= y, color = background(y - 1)
                if inside { target.replaceSubrange((y * side + 1)..<(y * side + 1 + n), with: image[keyPath: plane][((y - 1) * n)..<(y * n)]) }
                for x in inside ? [0, side - 1] : Array(0..<side) { target[y * side + x] = color(x - 1)[channel] }
            }
            apply(&image[keyPath: plane], target: target, mask: mask)
        }
    }
}
