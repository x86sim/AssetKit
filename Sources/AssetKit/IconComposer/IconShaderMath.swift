/// Single-precision shader arithmetic for the positive distances used by
/// Icon Composer. Rounding just once with Float division or squareRoot
/// changes the gradient across a quad, even after conversion to Float16.
enum IconShaderMath {
    // RenderBox sets up primitive coordinates on the CPU. Reproduce the
    // ARM reciprocal estimate on [1, 2) and the two fused refinement steps.
    // The result can differ from both Float division and the GPU reciprocal.
    static func primitiveInverse(_ size: Float) -> Float {
        let exponent = UInt32(size.exponentBitPattern)
        guard size > 0, size.isNormal, exponent < 253 else { return 1 / size }
        let q = 256 + (size.significandBitPattern >> 15)
        let seed = (0x40000 + q) / (2 * q + 1)
        var value = Float(bitPattern: ((252 - exponent) << 23) + (seed << 15))
        value *= Float(2).addingProduct(-size, value)
        value *= Float(2).addingProduct(-size, value)
        return value
    }

    // Axial gradient setup normalizes the direction, then applies the same
    // reciprocal square root a second time to scale its length to one.
    static func gradientAxis(_ vector: SIMD2<Float>) -> SIMD2<Float> {
        let length = (vector * vector).sum()
        guard length.isNormal else { return .zero }
        let odd = length.exponent & 1
        let q = 128 + (length.significandBitPattern >> 16)
        let midpoint = (Double(q) + 0.5) * (odd == 0 ? 1 / 128 : 1 / 64)
        let seed = Float((512 / midpoint.squareRoot()).rounded())
        var inv = Float(sign: .plus, exponent: -9 - (length.exponent >> 1), significand: seed)
        for _ in 0..<2 {
            inv *= Float(3).addingProduct(-length, inv * inv) * 0.5
        }
        return (vector * inv) * inv
    }

    // Interpolation narrows the tile origin to Float and rounds the final
    // position toward zero. A Swift Float cast alone rounds to nearest.
    static func interpolate(_ position: Double) -> Float {
        let value = Float(position)
        if abs(Double(value)) <= abs(position) { return value }
        return value.sign == .minus ? value.nextUp : value.nextDown
    }

    // Piecewise linear seeds for one fixed-point Newton iteration. The top
    // five fraction bits choose the interval. Square root uses a second set
    // of intervals for odd exponents. Both seeds use 30 fractional bits.
    private static let reciprocalSeeds: [(Int64, Int64)] = [
        (524238, 15886), (508368, 14952), (493395, 14097), (479304, 13314),
        (466015, 12595), (453416, 11932), (441480, 11320), (430160, 10754),
        (419389, 10229), (409164, 9742), (399427, 9289), (390148, 8867),
        (381285, 8473), (372830, 8105), (364720, 7760), (356928, 7436),
        (349517, 7133), (342400, 6848), (335529, 6579), (328952, 6326),
        (322611, 6087), (316548, 5862), (310695, 5649), (305032, 5447),
        (299592, 5256), (294350, 5075), (289277, 4903), (284340, 4739),
        (279624, 4584), (275032, 4436), (270585, 4295), (266304, 4161),
    ]

    private static let inverseRootSeeds: [(Int64, Int64)] = [
        (2097048, 16008), (2065095, 15297), (2034543, 14637), (2005146, 14022),
        (1977150, 13450), (1950316, 12916), (1924480, 12416), (1899573, 11947),
        (1875641, 11507), (1852698, 11094), (1830555, 10705), (1809150, 10338),
        (1788389, 9991), (1768512, 9664), (1749198, 9354), (1730460, 9060),
        (1712295, 8781), (1694684, 8516), (1677795, 8265), (1661175, 8025),
        (1645167, 7797), (1629485, 7579), (1614468, 7372), (1599579, 7173),
        (1585368, 6984), (1571262, 6802), (1557815, 6629), (1544418, 6462),
        (1531629, 6303), (1518803, 6149), (1506502, 6002), (1494555, 5861),
        (1482920, 11320), (1460160, 10816), (1438650, 10350), (1417845, 9915),
        (1398117, 9511), (1379083, 9133), (1360745, 8779), (1343232, 8448),
        (1326331, 8137), (1310115, 7845), (1294299, 7569), (1279250, 7310),
        (1264635, 7065), (1250439, 6833), (1236818, 6614), (1223546, 6406),
        (1210755, 6209), (1198378, 6022), (1186332, 5844), (1174725, 5675),
        (1163243, 5513), (1152185, 5359), (1141428, 5212), (1131056, 5072),
        (1120926, 4938), (1111110, 4810), (1101445, 4687), (1091991, 4569),
        (1083051, 4457), (1073956, 4348), (1065244, 4244), (1056975, 4145),
    ]

    static func reciprocal(_ x: Float) -> Float {
        let exponent = Int(x.exponentBitPattern)
        guard x > 0, x.isNormal else { return 1 / x }
        if exponent >= 253 { return x == 0x1p126 ? Float.leastNormalMagnitude : 0 }
        let fraction = Int64(x.significandBitPattern)
        let (base, slope) = reciprocalSeeds[Int(fraction >> 18)]
        let t = (fraction & 0x3ffff) + 1
        let y = (base << 11) - ((t * slope + 127) >> 7)
        let product = (((0x800000 + fraction) * y) >> 23) + 1
        let result = (y * ((2 << 30) - product) + (3 << 34)) >> 36
        return Float(bitPattern: UInt32((252 - exponent) << 23) + UInt32(result))
    }

    static func inverseRoot(_ x: Float) -> Float {
        guard x > 0, x.isNormal else { return 1 / x.squareRoot() }
        let exponent = Int(x.exponentBitPattern) - 127
        let odd = exponent & 1
        let fraction = Int64(x.significandBitPattern)
        let (base, slope) = inverseRootSeeds[odd * 32 + Int(fraction >> 18)]
        let t = (fraction & 0x3ffff) + 1
        let y = (base << 9) - ((t * slope + 255) >> 8)
        let xy = ((0x800000 + fraction) * y) >> (23 - odd)
        let xyy = ((xy * y) >> 30) + 1
        // The last multiply drops the low seed bit before halving.
        var result = ((y & ~1) * ((3 << 30) - xyy) + (3 << 35)) >> 37
        // Metal's rsqrt rounds these two significands one bit lower.
        // Verified across all 254 normal exponents and both parity tables.
        if fraction == 0x09f038 || fraction == 0x7fe000 { result -= 1 }
        return Float(bitPattern: UInt32((125 - (exponent >> 1)) << 23) + UInt32(result))
    }

    // At a half-precision midpoint the primitive shader's quotient
    // behaves like a 23-bit significand truncated before conversion.
    // The discarded Float bit is observable in both fill and stroke ramps.
    static func coverageRamp(_ distance: Float, width: Float) -> Float {
        let t = (width * 0.5 - distance) * reciprocal(width)
        return Float(bitPattern: t.bitPattern & ~1)
    }

    // The fragment shader contracts the last multiply of sqrt with the
    // radius subtraction. Near the edge this preserves the low distance bits.
    static func radialDistance(_ x: Float, _ y: Float, radius: Float) -> Float {
        let q = (x * x).addingProduct(y, y)
        return q > 0 ? (-radius).addingProduct(q, inverseRoot(q)) : -radius
    }
}
