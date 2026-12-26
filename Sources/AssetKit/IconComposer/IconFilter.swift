import Foundation

/// RenderBox combines each pair of adjacent Gaussian samples into a single
/// linear texture fetch. The sampler uses eight bits for the fractional offset.
enum IconFilter {
    private typealias Color = IconColorPipeline

    struct Tap {
        let fraction: Float
        let weight: Float
    }

    // The reduction and expansion contribute part of the target variance.
    // RenderBox subtracts a small bias before selecting the narrow kernel,
    // then snaps to a standard kernel for values within 0.01 of its variance.
    static func blurKernel(sigma: Float, reduced: Bool) -> [Tap] {
        var variance = sigma * sigma - (reduced ? 49.0 / 64 : 0)
        variance = max(0, variance - 0.001)
        for standard: Float in [12.25, 27.5625, 49] where abs(variance - standard) < 0.01 {
            variance = standard
        }
        guard variance > 0 else { return [Tap(fraction: 0, weight: 0.5)] }
        return gaussian(sigma: sqrt(Double(variance)), pairs: variance <= 12.25 ? 4 : 6)
    }

    static func gaussian(sigma: Double, pairs: Int) -> [Tap] {
        func gaussian(_ i: Int) -> Double { exp(-Double(i * i) / (2 * sigma * sigma)) }
        let total = (-15...15).reduce(0.0) { $0 + gaussian($1) }
        var remainder = 0.5
        var taps = [Tap]()
        for j in (0..<pairs).reversed() {
            let a = j == 0 ? 0.5 : gaussian(j * 2)
            let b = gaussian(j * 2 + 1)
            let raw = Float((a + b) / total)
            guard raw >= 0.002 else { continue }
            let fraction = Float((256 * (b / total) / Double(raw)).rounded()) / 256
            let weight = j == 0 ? Float(remainder) : raw
            taps.append(Tap(fraction: fraction, weight: weight))
            remainder -= Double(weight)
        }
        return taps.reversed()
    }

    private static func byte(_ value: Float) -> Float {
        (GlassRender.sat(value) * 255).rounded(.toNearestOrEven)
    }

    // The normalized-byte sampler keeps four fractional bits after
    // interpolation in byte space, before normalizing the component.
    static func unormSample(_ value: Float) -> Float {
        Color.half((value * 16).rounded() / 4080)
    }

    // The texture unit rounds halfway results away from zero, including
    // subnormals. A regular shader write rounds halfway results to even.
    @inline(__always)
    private static func sampleHalf(_ x: Float) -> Float {
        if abs(x) < 0x1p-14 { return (x * 0x1p24).rounded() * 0x1p-24 }
        return Float(bitPattern: (x.bitPattern &+ 0x1000) & 0xffffe000)
    }

    @inline(__always)
    private static func exponent(_ pixel: Float, _ weight: Float) -> UInt32 {
        ((pixel.bitPattern >> 23) & 255) &+ (weight.bitPattern >> 23)
    }

    // Products share an exponent. Drop the low bits of each product
    // before addition, retaining 17 fractional bits at that exponent.
    // Pixel and weight have biased Float exponents, so the scale exponent
    // is 3 * 127 + 17 minus their sum.
    @inline(__always)
    static func linear(_ a: Float, _ b: Float, _ t: Float) -> Float {
        if a == b || t == 0 { return a }
        if t == 1 { return b }
        let u = 1 - t
        let e = max(exponent(a, u), exponent(b, t))
        let scale = Float(bitPattern: (398 &- e) << 23)
        let step = Float(bitPattern: (e &- 144) << 23)
        let x = (a * u * scale).rounded(.towardZero)
        let y = (b * t * scale).rounded(.towardZero)
        return sampleHalf((x + y) * step)
    }

    static func bilinear(_ a: Float, _ b: Float, _ c: Float, _ d: Float,
                         _ u: Float, _ v: Float) -> Float {
        if v == 0 { return linear(a, b, u) }
        if v == 1 { return linear(c, d, u) }
        if u == 0 { return linear(a, c, v) }
        if u == 1 { return linear(b, d, v) }
        if a == b && b == c && c == d { return a }
        let w = (1 - u) * (1 - v), x = u * (1 - v), y = (1 - u) * v, z = u * v
        let e = max(max(exponent(a, w), exponent(b, x)), max(exponent(c, y), exponent(d, z)))
        let scale = Double(Float(bitPattern: (398 &- e) << 23))
        let step = Float(bitPattern: (e &- 144) << 23)
        // A 16-bit weight times an 11-bit significand exceeds Float precision.
        func contribution(_ pixel: Float, _ weight: Float) -> Double {
            (Double(pixel) * Double(weight) * scale).rounded(.towardZero)
        }
        let sum = contribution(a, w) + contribution(b, x) + contribution(c, y) + contribution(d, z)
        return sampleHalf(Float(sum) * step)
    }

    static func reduce(_ source: [Float], side: Int, bytes: Bool) -> [Float] {
        let half = side / 2
        var out = [Float](repeating: 0, count: half * half)
        for y in 0..<half {
            for x in 0..<half {
                let i = (y * side + x) * 2
                let a = source[i], b = source[i + 1], c = source[i + side], d = source[i + side + 1]
                if bytes {
                    let average = (byte(a) + byte(b) + byte(c) + byte(d)) * 0.25
                    out[y * half + x] = byte(unormSample(average)) / 255
                } else {
                    out[y * half + x] = bilinear(a, b, c, d, 0.5, 0.5)
                }
            }
        }
        return out
    }

    static func expand(_ source: [Float], side: Int, bytes: Bool) -> [Float] {
        let n = side / 2
        var out = [Float](repeating: 0, count: side * side)
        for y in 0..<side {
            let i = (y / 2) * n
            let j = min(n - 1, (y + 1) / 2) * n
            let k = max(0, (y - 1) / 2) * n
            for x in 0..<side {
                let a = x / 2
                let b = x & 1 == 0 ? max(a - 1, 0) : min(a + 1, n - 1)
                let l = y & 1 == 0 ? k : j
                let p = source[i + a], q = source[i + b], r = source[l + a], s = source[l + b]
                if bytes {
                    let sample = (p * 9 + q * 3 + r * 3 + s) / 16
                    out[y * side + x] = byte(unormSample(sample))
                } else {
                    out[y * side + x] = bilinear(p, q, r, s, 0.25, 0.25)
                }
            }
        }
        return out
    }

    // A shadow writes normalized bytes, a backdrop writes half floats.
    // The second pass reads the rounded first pass in both cases.
    static func blur(_ plane: [Float], side n: Int, taps: [Tap], bytes: Bool) -> [Float] {
        var source = bytes ? plane.map(byte) : plane
        var result = [Float](repeating: 0, count: source.count)
        for step in [1, n] {
            for i in source.indices {
                let p = step == 1 ? i % n : i / n
                var sum: Float = 0
                for j in 0..<taps.count {
                    let tap = taps[j]
                    let lo = i - min(2 * j, p) * step, hi = i + min(2 * j, n - 1 - p) * step
                    let l = p > 2 * j ? lo - step : lo, r = p + 2 * j < n - 1 ? hi + step : hi
                    func read(_ a: Float, _ b: Float) -> Float {
                        bytes ? unormSample(a * (1 - tap.fraction) + b * tap.fraction) : linear(a, b, tap.fraction)
                    }
                    // The GPU adds opposite samples in Float before the
                    // fused multiply-add with their shared coefficient.
                    let pair = read(source[lo], source[l]) + read(source[hi], source[r])
                    sum.addProduct(pair, tap.weight)
                }
                result[i] = bytes ? byte(Color.half(sum)) : Color.half(sum)
            }
            swap(&source, &result)
        }
        return source
    }

    // A quadratic B-spline in one dimension needs just two texture reads.
    // Fold the first two weights into the position of a linear sample.
    struct Axis {
        let left, middle, right: Int
        let fraction: Float
        let weight: Float
        init(_ u: Float, limit: Int, origin: Int = 0) {
            let base = u.rounded(.down)
            let a = Color.half(u - base)
            let square = Color.half(a * a)
            let i = Int(base) + origin
            left = min(limit - 1, max(0, i - 1))
            middle = min(limit - 1, max(0, i))
            right = min(limit - 1, max(0, i + 1))
            weight = Color.half(1 - 0.5 * square)
            // The numerator rounds after adding the half-texel offset.
            // The texture unit sees a Float position, including the integer
            // part, before rounding to a multiple of 1/256.
            let t = Color.half(Color.half(0.5 + a) - square) / weight
            let coordinate = (base - 0.5) + t
            fraction = ((coordinate - (base - 0.5)) * 256).rounded() / 256
        }
    }

    static func sample(_ data: [Float], side n: Int, _ x: Axis, _ y: Axis, bytes: Bool) -> Float {
        let i = y.left * n, j = y.middle * n, k = y.right * n
        let a = x.fraction, b = y.fraction
        let tl, tr, bl, br: Float
        if bytes {
            func row(_ k: Int) -> Float { data[k + x.left] * (1 - a) + data[k + x.middle] * a }
            tl = unormSample(row(i) * (1 - b) + row(j) * b)
            tr = unormSample(data[i + x.right] * (1 - b) + data[j + x.right] * b)
            bl = unormSample(row(k))
            br = unormSample(data[k + x.right])
        } else {
            tl = bilinear(data[i + x.left], data[i + x.middle], data[j + x.left], data[j + x.middle], a, b)
            tr = linear(data[i + x.right], data[j + x.right], b)
            bl = linear(data[k + x.left], data[k + x.middle], a)
            br = data[k + x.right]
        }
        let top = Color.mix(tr, tl, x.weight)
        let bottom = Color.mix(br, bl, x.weight)
        return Color.mix(bottom, top, y.weight)
    }
}
