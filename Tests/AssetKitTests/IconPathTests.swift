import Foundation
import Testing
@testable import AssetKit

@Suite("Icon Composer vector paths")
struct IconPathTests {
    private func fill(_ text: String) throws -> IconPath {
        try #require(IconPath.parse(text, commands: true)).fill
    }

    @Test("Cubic bounds use the extrema of the curve")
    func bounds() throws {
        let path = try fill("M2 8C2 0 10 0 10 8Z")
        #expect(path.fillFrame == SIMD4<Float>(2, 2, 8, 6))
        let alpha = path.raster(scale: 1, offset: .zero, width: 12, height: 10)
        #expect(alpha[6 * 12 + 5] == 1)
        #expect(alpha[1 * 12 + 5] == 0)
        #expect(alpha.contains { $0 > 0 && $0 < 1 })
    }

    @Test("Relative and reflected controls follow the current point")
    func smooth() throws {
        let relative = try fill("m2 8c0-4 4-4 4 0s4 4 4 0q1-2 2 0t2 0z")
        let absolute = try fill("M2 8C2 4 6 4 6 8 6 12 10 12 10 8 Q11 6 12 8 13 10 14 8 Z")
        #expect(relative.curves.count == 5)
        #expect(relative.raster(scale: 2, offset: .zero, width: 32, height: 32) ==
                absolute.raster(scale: 2, offset: .zero, width: 32, height: 32))
        let reset = try fill("M1 1Q3 4 5 1L6 2T8 2S10 4 11 2")
        #expect(reset.curves[2].first == SIMD2<Float>(6, 2))
        #expect(reset.curves[3].first == SIMD2<Float>(8, 2))
    }

    @Test("Open subpaths close for filling and retain the nonzero winding rule")
    func winding() throws {
        let a = try fill("M1,1H11V11H1 M3 3V9H9V3")
        let b = try fill("M1 1 11 1 11 11 1 11z m2 2 0 6 6 0 0-6z")
        let mask = a.raster(scale: 1, offset: .zero, width: 12, height: 12)
        #expect(mask == b.raster(scale: 1, offset: .zero, width: 12, height: 12))
        #expect(mask.reduce(0, +) == 64)
        #expect(mask[6 * 12 + 6] == 0)
    }

    @Test("Unsupported and incomplete path commands use the fallback")
    func fallback() {
        for d in ["C0 1 2 3 4 5", "M1 2Q3", "M0 0A4 3 0 0 0 1 1", "M1 1Z4 5", "M0 0C0 8 10 12 20"] {
            #expect(IconPath.parse(d, commands: true) == nil)
        }
    }

    @Test("The screen-space cubic uses eight chords at this scale")
    func flatten() throws {
        let path = try fill("M0 0 C0 6 6 6 6 0 Z")
        // The two second differences have length 12√2 in device pixels.
        // The cubic bound gives ceil(sqrt(3 * 12√2)) = 8 segments.
        let chords = try fill("""
            M0 0 L0.515625 3.9375 1.875 6.75 3.796875 8.4375 6 9
            8.203125 8.4375 10.125 6.75 11.484375 3.9375 12 0 Z
            """)
        let a = path.raster(scale: 2, offset: .zero, width: 12, height: 10)
        let b = chords.raster(scale: 1, offset: .zero, width: 12, height: 10)
        #expect(a == b)
    }

    // Each polygon isolates one pixel whose coverage is almost halfway between
    // two half values. The expected values follow from actool 27.3 output.
    @Test("Edge limits round like the GPU next to a half midpoint", arguments: [
        ("M72.33984375 2.33203125 122.14453125 115.7109375 60 115.7109375 60 2.33203125Z",
         SIMD2(93, 50), Float(2043) / 4096),
        ("""
         M198.53125 383.326171875 200.296875 382.91796875 201.5625 382.482421875
         204 382.482421875 204 383.326171875Z
         """, SIMD2(200, 382), Float(1285) / 8192),
        ("""
         M102.03524 257.5672 107.25686 258.45807 113.180016 259.19348
         100 259.19348 100 257.5672Z
         """, SIMD2(108, 258), Float(1588) / 4096)
    ])
    func midpoint(_ text: String, pixel: SIMD2<Int>, expected: Float) throws {
        let origin = SIMD2<Float>(Float(pixel.x - 4), Float(pixel.y - 4))
        let mask = try fill(text).raster(scale: 1, offset: -origin, width: 8, height: 8, origin: origin,
                                         viewport: SIMD2(512, 512))
        #expect(mask[4 * 8 + 4] == expected)
    }

    // The first control points extend to x = 585, beyond 1.5 in clip space for
    // a surface 459 wide. The clipped triangles reduce the direction of these
    // three chords by one half step. At 480 the triangles are still whole.
    // The values at 459 follow from actool 27.3 output.
    @Test("Chords beyond the guard band interpolate their direction", arguments: [
        (SIMD2(459, 738), [2482, 6588, 5628]), (SIMD2(480, 738), [2484, 6592, 5632])
    ])
    func guardBand(_ viewport: SIMD2<Int>, expected: [Float]) throws {
        let path = try fill("M229 0C477 208 585 478 235 738C-97 508 -55 198 229 0Z")
        let mask = path.raster(scale: 1, offset: .zero, width: 459, height: 738, viewport: viewport)
        for (pixel, value) in zip([SIMD2(8, 296), SIMD2(249, 726), SIMD2(223, 729)], expected) {
            #expect(mask[pixel.y * 459 + pixel.x] == value / 8192)
        }
    }

    // Half of a chord across the left edge of the surface is clipped. What the
    // edges leave over right of the last point isn't drawn.
    @Test("A path ends with its last control point")
    func lastColumn() throws {
        let path = try fill("M-200 100L200.4 150V300L-200 500Z")
        let mask = path.raster(scale: 1, offset: .zero, width: 256, height: 512, viewport: SIMD2(256, 512))
        #expect((0..<512).allSatisfy { y in (202..<256).allSatisfy { mask[y * 256 + $0] == 0 } })
        #expect(mask[250 * 256 + 100] == 1)
    }

    @Test("The glass mask clips a path at its fractional bounds")
    func pathMask() throws {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
          <path d="M204 316.25 H820 C820 900 204 900 204 316.25Z" fill="#808080"/>
        </svg>
        """
        let image = try IconComposerCompiler.loadSVG(Data(svg.utf8))
        var none: [Float]?, mask: [Float]? = Array(repeating: 0, count: 1024 * 1024)
        let visible = try #require(image.drawing).draw(size: (1024, 1024), origin: (0, 0), tinted: false, silhouette: &none)
        _ = try #require(image.shape).draw(size: (1024, 1024), origin: (0, 0), tinted: false, silhouette: &mask)
        let i = 316 * 1024 + 512
        #expect(visible.a[i] == 0.75)
        #expect(mask?[i] == 0.6328125)
    }

    @Test("Cubic fills reach the path rasterizer when importing an SVG")
    func drawing() throws {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="32" height="32" viewBox="0 0 32 32">
          <path d="M3 17 C3 5 26 5 26 17 Q22 28 3 17 Z" fill="#806020"/>
        </svg>
        """
        let image = try IconComposerCompiler.loadSVG(Data(svg.utf8))
        #expect(image.drawing != nil)
    }
}
