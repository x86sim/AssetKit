import Foundation

/// Color processing of a flat Icon Composer rendition. The working pixels, the
/// intermediate PNG and the rendition use three different pixel formats.
enum IconColorPipeline {
    typealias RGB = SIMD3<Float>
    typealias RGB16 = SIMD3<UInt16>

    // Rounds to half precision, ties to even. Swift calls a function for each
    // conversion on x86_64, which took up to half of the time. The sum with a
    // power of two 2^13 times as large has just the bits of a half left.
    @inline(__always)
    static func half(_ x: Float) -> Float {
        let size = x.magnitude
        guard size < 65520 else { return Float(Float16(x)) }
        let exponent = size.bitPattern & 0x7f80_0000
        let power = Float(bitPattern: (exponent < 0x3880_0000 ? 0x3880_0000 : exponent) + 0x0680_0000)
        return Float(bitPattern: ((size + power) - power).bitPattern | x.bitPattern & 0x8000_0000)
    }

    // The interpolator discards the low bits of a half varying.
    static func truncatedHalf(_ x: Float) -> Float {
        let h = Float16(x)
        return Float(Float(h).magnitude > x.magnitude ? (x < 0 ? h.nextUp : h.nextDown) : h)
    }

    // Keep the product and sum exact until the one rounding to half. On
    // Linux, Float16.addingProduct can round through Float at a midpoint.
    // A Double needs 2^42 to round as above.
    @inline(__always)
    static func halfFMA(_ x: Float, _ y: Float, _ bias: Float) -> Float {
        let sum = Double(x) * Double(y) + Double(bias), size = sum.magnitude
        guard size < 65520 else { return Float(Float16(sum)) }
        let exponent = size.bitPattern & 0x7ff0_0000_0000_0000
        let power = Double(bitPattern: (exponent < 0x3f10_0000_0000_0000 ? 0x3f10_0000_0000_0000 : exponent) + 0x02a0_0000_0000_0000)
        return Float(Double(bitPattern: ((size + power) - power).bitPattern | sum.bitPattern & 0x8000_0000_0000_0000))
    }

    // The complement of t is never materialized in half precision.
    static func mix(_ a: Float, _ b: Float, _ t: Float) -> Float {
        halfFMA(t, b, halfFMA(-t, a, a))
    }

    // The projected gradient coordinate is truncated on input to the
    // fragment stage. A non-binary reciprocal can put the projected
    // position just below a representable endpoint.
    static func gradientPosition(_ t: Float, exactScale: Bool = false) -> Float {
        guard t > 0 else { return 0 }
        guard t < 1 else { return 1 }
        let h = Float16(t)
        if Float(h) > t || (!exactScale && Float(h) == t) { return Float(h.nextDown) }
        return Float(h)
    }

    // RenderBox samples its transfer functions at the midpoint of each group
    // of eight consecutive half values, preserving zero and one exactly.
    private static let curves: [SIMD2<Float>] = (0..<4096).map { bin in
        if bin == 0 { return .zero }
        if bin == 1920 { return .one }
        let x = Float(Float16(bitPattern: UInt16(bin * 8 + 4)))
        let linear = x <= 0.04045 ? x * 0.07739938
            : exp2f(log2f(Float(0.0521327).addingProduct(x, 0.9478673)) * 2.4)
        let gamma = x <= 0.0031308 ? x * 12.92
            : Float(-0.055).addingProduct(exp2f(log2f(x) * 0.41667), 1.055)
        return SIMD2(half(linear), half(gamma))
    }

    private static func component(_ bin: UInt16, _ table: Int) -> Float {
        let v = curves[Int(bin & 0x0fff)][table]
        return bin & 0x1000 == 0 ? v : -v
    }

    private static func bins(_ color: RGB) -> RGB16 {
        RGB16(Float16(color.x).bitPattern >> 3, Float16(color.y).bitPattern >> 3,
              Float16(color.z).bitPattern >> 3)
    }

    private static func linear(_ key: RGB16) -> RGB {
        RGB(component(key.x, 0), component(key.y, 0), component(key.z, 0))
    }

    static func gamma(_ color: RGB) -> RGB {
        let key = bins(color)
        return RGB(component(key.x, 1), component(key.y, 1), component(key.z, 1))
    }

    // The host converts Display P3 gradient stops using a float matrix.
    static func working(_ p3: RGB) -> RGB {
        let v = linear(bins(p3))
        let r = RGB(1.2250025, -0.042092208, -0.019624919) * v.x
        let rg = r.addingProduct(RGB(-0.22497544, 1.0420709, -0.07860994), RGB(repeating: v.y))
        return gamma(rg.addingProduct(RGB(-0.000027239323, 0.000021466985, 1.0982349), RGB(repeating: v.z)))
    }

    private static func dotHalf(_ rgb: RGB, _ r: Float, _ g: Float, _ b: Float) -> Float {
        let green = half(rgb.y * half(g))
        let rg = halfFMA(rgb.x, half(r), green)
        return halfFMA(rgb.z, half(b), rg)
    }

    private static func clip(_ v: Float) -> Float { min(1, max(0, v)) }

    // At the end of the offscreen pass, unassociate the 8-bit components
    // before converting from sRGB to the gray space with a D50 white point.
    static func gray(_ rgb: RGB, alpha: Float) -> Float {
        let straight = linear(bins(rgb / alpha))
        let y = dotHalf(straight, 0.22253, 0.7168, 0.06061)
        return half(alpha * component(Float16(y).bitPattern >> 3, 1))
    }

    // Loading the gray-alpha image into a color texture goes through an
    // 8-bit straight component. The reciprocal is truncated before use.
    static func reloadGray(_ value: Int, alpha: Int) -> Float {
        guard alpha > 0 else { return 0 }
        let straight = min(255, ((255 * value + alpha / 2) * (65536 / alpha)) >> 16)
        return half(Float((straight * alpha + 127) / 255) / 255)
    }

    // The display list clamps in *linear Display P3*. Its half-precision
    // matrix operations happen in green, red, blue order on the GPU.
    private static func resolve(_ key: RGB16) -> RGB {
        workingFromLinearP3(linearP3(linear(key)))
    }

    private static func linearP3(_ v: RGB) -> RGB {
        RGB(clip(dotHalf(v, 0.8224262, 0.17755699, 0.000016897917)),
            clip(dotHalf(v, 0.033219825, 0.96679831, -0.000018069521)),
            clip(dotHalf(v, 0.017074177, 0.07237478, 0.9105511)))
    }

    private static func workingFromLinearP3(_ p: RGB) -> RGB {
        return gamma(RGB(dotHalf(p, 1.2250025, -0.22497544, -0.000027239323),
                         dotHalf(p, -0.042092208, 1.0420709, 0.000021466985),
                         dotHalf(p, -0.019624919, -0.07860994, 1.0982349)))
    }

    static func displayP3(_ rgb: RGB) -> RGB {
        gamma(linearP3(linear(bins(rgb))))
    }

    static func loadDisplayP3(_ p3: RGB) -> RGB {
        workingFromLinearP3(linear(bins(p3)))
    }

    // The vector gamma curve has its own rounding. Even a one-ULP change
    // before half or 16-bit quantization can change a dithered output byte.
    // Reduce log2 to a mantissa in [1/sqrt(2), sqrt(2)), evaluating the odd
    // and even parts of the polynomial separately on either side of one.
    private static func power(_ x: Float, _ exponent: Float) -> Float {
        let mantissa = Float(bitPattern: (x.bitPattern & 0x7fffff) | 0x3f800000)
        let high = mantissa >= Float(2).squareRoot()
        let t = (high ? 0.5 * mantissa : mantissa) - 1
        let square = t * t
        var odd: Float = high ? 0.32821524 : 0.27361158
        odd.addProduct(square, high ? 0.5719912 : 0.068463914)
        odd = Float(high ? 0.48112187 : 0.48076934).addingProduct(square, odd)
        odd = Float(1.442695).addingProduct(square, odd)
        var even: Float = high ? 0.35632285 : 0.35868642
        even.addProduct(square, high ? 0.06115606 : 0.17991029)
        even = Float(high ? 0.7213432 : 0.72134435).addingProduct(square, even)
        let e = Int(x.bitPattern >> 23) - (high ? 126 : 127)
        let log = Float(e) + t * odd.addingProduct(-t, even)
        let y = log * exponent
        let whole = y.rounded(.down)
        let fraction = y - whole
        let scale = Float(bitPattern: UInt32(Int(whole) + 127) << 23)
        var p = Float(0.001268653).addingProduct(fraction, 0.0002084048)
        p = Float(0.009652687).addingProduct(fraction, p)
        p = Float(0.055495847).addingProduct(fraction, p)
        p = Float(0.24022722).addingProduct(fraction, p)
        p = Float(0.6931472).addingProduct(fraction, p)
        return scale.addingProduct(scale, fraction * p)
    }

    private static func decode(_ x: Float) -> Float {
        x < 0.04045 ? x * 0.07739938 : power(Float(0.0521327).addingProduct(x, 0.9478673), 2.4)
    }

    private static func encode(_ x: Float) -> Float {
        x < 0.003130805 ? x * 12.92 : power(1.137119 * x, 1 / 2.4) - 0.055
    }

    // CoreSVG creates its gradients without an explicit color space. A stop
    // goes through bounded Generic RGB, then into linear sRGB for RenderBox.
    // The clipping must happen between the two color transforms.
    static func gradientStop(_ rgb: RGB, displayP3: Bool) -> RGB {
        linear(generic: generic(RGB(decode(rgb.x), decode(rgb.y), decode(rgb.z)), displayP3: displayP3))
    }

    /// Linear light in Generic RGB's own encoding.
    static func generic(_ linear: RGB, displayP3: Bool = false) -> RGB {
        let r = displayP3 ? RGB(1.19309914, -0.06821336, -0.017564224)
                          : RGB(0.9748596, -0.020008111, 0.0016837505)
        let g = displayP3 ? RGB(-0.19070818, 1.1057743, -0.07711326)
                          : RGB(0.027293762, 1.0542303, 0.0015554272)
        let b = displayP3 ? RGB(-0.0023909213, -0.037560903, 1.0946774)
                          : RGB(-0.002153419, -0.034222253, 0.99676085)
        let rg = (g * linear.y).addingProduct(r, RGB(repeating: linear.x))
        let v = rg.addingProduct(b, RGB(repeating: linear.z))
        func channel(_ v: Float) -> Float {
            let x = clip(v)
            return x < 1 / 512 ? x * 16 : power(x, 1 / 1.8)
        }
        return RGB(channel(v.x), channel(v.y), channel(v.z))
    }

    static func linear(generic v: RGB) -> RGB {
        func channel(_ v: Float) -> Float { v < 1 / 32 ? v / 16 : power(v, 1.8) }
        let green = RGB(-0.026545243, 0.94800884, -0.0014344937) * channel(v.y)
        let red = RGB(1.0252417, 0.019400764, -0.0017621303)
        let blue = RGB(0.0013035525, 0.032590352, 1.0031966)
        return green.addingProduct(red, RGB(repeating: channel(v.x)))
            .addingProduct(blue, RGB(repeating: channel(v.z)))
    }

    private static func word(_ x: Float) -> UInt16 {
        UInt16((clip(x) * 65535).rounded(.toNearestOrEven))
    }

    // ImageIO clips extended sRGB first, then writes a Display P3 PNG via
    // a half-float intermediate. CoreUI decodes the resulting 16-bit words.
    private static let pngInput = (0...Float16(1).bitPattern).map { decode(Float(Float16(bitPattern: $0))) }
    private static let pngOutput = (0...Float16(1).bitPattern).map {
        decode(Float(word(Float(Float16(bitPattern: $0)))) * (1 / 65535))
    }

    private static func pngLinear(_ rgb: RGB) -> RGB {
        func input(_ v: Float) -> Float { pngInput[Int(Float16(clip(v)).bitPattern & 0x7fff)] }
        func output(_ v: Float) -> Float { pngOutput[Int(Float16(clip(encode(v))).bitPattern & 0x7fff)] }
        let p = RGB(0.17755700647831, 0.96679824590683, 0.07237478345633) * input(rgb.y)
        let q = p.addingProduct(RGB(0.82242608070374, 0.03321982920170, 0.01707417704165), RGB(repeating: input(rgb.x)))
        let v = q.addingProduct(RGB(0.00001689172132, -0.00001806962609, 0.91055107116699), RGB(repeating: input(rgb.z)))
        return RGB(output(v.x), output(v.y), output(v.z))
    }

    private static func srgb16(_ png: RGB) -> RGB16 {
        let p = RGB(-0.22497552633286, 1.04207074642181, -0.07860995084047) * png.y
        let q = p.addingProduct(RGB(1.22500276565552, -0.04209221526980, -0.01962491683662), RGB(repeating: png.x))
        let v = q.addingProduct(RGB(-0.00002723318539, 0.00002146464067, 1.09823489189148), RGB(repeating: png.z))
        return RGB16(word(encode(v.x)), word(encode(v.y)), word(encode(v.z)))
    }

    // The wide gray rendition is made from the deep PNG before 8-bit
    // quantization. Convert its linear P3 values to D50 luminance.
    static func extendedGray(_ rgb: RGB) -> UInt16 {
        let p = pngLinear(resolve(bins(rgb)))
        let rg = (p.y * 0.69223493).addingProduct(p.x, 0.241192)
        return Float16(encode(rg.addingProduct(p.z, 0.06657308))).bitPattern
    }

    // RenderBox's noise for gradients is the mean, rounded down, of the two
    // 32 by 32 textures LDR_RGB1_40 and LDR_RGB1_42 (blue, green, red) in
    // Christoph Peters' CC0 blue noise set. The other 127 by 127 thresholds
    // belong to vImage's reproducible ordered dither with uniform blue noise.
    // They were measured by finding, for every position, the 16-bit input to
    // vImageConvert_ARGB16UtoARGB8888_dithered where the result goes up.
    static let noise: [Float] = PackageResources.Dither_dat.prefix(32 * 32 * 3).map {
        halfFMA(half(Float($0) / 255), half(2 / 255), half(-1 / 255))
    }
    static let bias = Array(PackageResources.Dither_dat.dropFirst(32 * 32 * 3))

    /// Memoize only the color conversion. The same color at two coordinates
    /// can quantize to different bytes, including in otherwise flat artwork.
    struct Converter {
        private struct Entry {
            var key = RGB16(repeating: .max)
            var pixel = RGB16.zero
        }
        private var entries = [Entry](repeating: Entry(), count: 16384)

        mutating func convert(_ color: RGB) -> RGB16 {
            let key = bins(color)
            let packed = UInt64(key.x) << 26 | UInt64(key.y) << 13 | UInt64(key.z)
            let i = Int((packed &* 0x9e3779b97f4a7c15) >> 50)
            if entries[i].key == key { return entries[i].pixel }
            let pixel = srgb16(pngLinear(resolve(key)))
            entries[i] = Entry(key: key, pixel: pixel)
            return pixel
        }
    }
}
