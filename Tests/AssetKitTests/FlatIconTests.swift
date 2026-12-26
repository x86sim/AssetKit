import Foundation
import Testing
@testable import AssetKit

/// Pixels of the pre-rendered (flat) icon against the same icons compiled by Apple's actool 27.3
/// (Xcode 27.3), read from its Assets.car.
@Suite("Icon Composer pre-render")
struct FlatIconTests {
    typealias C = IconComposerCompiler

    static let p3Red = "display-p3:1.00000,0.00000,0.00000,1.00000"
    static let p3Green = "display-p3:0.00000,1.00000,0.00000,1.00000"
    static let p3Blue = "display-p3:0.00000,0.00000,1.00000,1.00000"
    static let p3Yellow = "display-p3:1.00000,1.00000,0.00000,1.00000"

    /// A 1024 px layer image, `color` inside the square 212...811, clear around it.
    static func square(_ color: (UInt8, UInt8, UInt8) = (255, 255, 255), alpha: UInt8 = 255) -> C.LoadedImage {
        var pixels = [C.Pixel](repeating: C.Pixel(), count: 1024 * 1024)
        for y in 212..<812 {
            for x in 212..<812 { pixels[y * 1024 + x] = C.Pixel(r: color.0, g: color.1, b: color.2, a: alpha) }
        }
        return C.LoadedImage(width: 1024, height: 1024, pixels: pixels, mask: pixels.map { $0.a > 0 ? 255 : 0 })
    }

    /// A 1024 px layer image, a white disc of `radius` around (512, `cy`), clear around it.
    static func disc(cy: Int, radius: Int) -> C.LoadedImage {
        var pixels = [C.Pixel](repeating: C.Pixel(), count: 1024 * 1024)
        for y in 0..<1024 {
            for x in 0..<1024 where (x - 512) * (x - 512) + (y - cy) * (y - cy) < radius * radius {
                pixels[y * 1024 + x] = C.Pixel(r: 255, g: 255, b: 255, a: 255)
            }
        }
        return C.LoadedImage(width: 1024, height: 1024, pixels: pixels)
    }

    /// The pre-render of an icon with `fill` and one group holding `layer` (no glass, shadow or
    /// translucency unless `group` says so), as RGB rows.
    static func render(fill: Any, layer: [String: Any]? = nil, group: [String: Any] = [:], image: C.LoadedImage = square(),
                       appearance: Appearance? = nil, imageName: String = "shape.svg") throws -> (Int, Int) -> [Int] {
        var groups: [[String: Any]] = []
        if let layer {
            var base: [String: Any] = ["name": "shape", "glass": false]
            if layer["image-name-specializations"] == nil { base["image-name"] = imageName }
            let plain: [String: Any] = ["layers": [base.merging(layer) { $1 }],
                                        "shadow": ["kind": "none", "opacity": 0], "translucency": ["enabled": false, "value": 0]]
            groups.append(plain.merging(group) { $1 })
        }
        let model = try C.parseModel(["groups": groups, "fill": fill])
        let bgra = C.render(model: model, images: [imageName: image], appearance: appearance)
        return { x, y in let i = (y * 1024 + x) * 4; return [Int(bgra[i + 2]), Int(bgra[i + 1]), Int(bgra[i])] }
    }

    static func near(_ pixel: [Int], _ expected: [Int], within tolerance: Int = 2) -> Bool {
        zip(pixel, expected).allSatisfy { abs($0 - $1) <= tolerance }
    }

    // FNV-1a over the uncompressed 1024×1024 BGRA bytes of each 27C47
    // rendition, including the corners, the glass edge and the alpha plane.
    static func checkRenditions(_ svg: String, background: [String: Any], layer: [String: Any],
                                shadow: Bool = false, groupOptions: [String: Any] = [:],
                                expected: [UInt64]) throws {
        let source = """
        <svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
        \(svg)
        </svg>
        """
        let image = try C.loadSVG(Data(source.utf8))
        var item: [String: Any] = ["name": "shape", "image-name": "shape.svg"]
        item.merge(layer) { $1 }
        var group: [String: Any] = [
            "layers": [item],
            "translucency": ["enabled": shadow, "value": shadow ? 0.5 : 0],
            "shadow": ["kind": shadow ? "neutral" : "none", "opacity": shadow ? 0.5 : 0],
        ]
        group.merge(groupOptions) { $1 }
        let model = try C.parseModel(["groups": [group], "fill": background])
        let appearances: [Appearance?] = [nil, .dark, .tinted]
        try #require(expected.count == appearances.count)
        for (appearance, reference) in zip(appearances, expected) {
            let bytes = C.render(model: model, images: ["shape.svg": image], appearance: appearance)
            try #require(bytes.count == 1024 * 1024 * 4)
            let digest = bytes.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
            #expect(digest == reference, "Appearance \(String(describing: appearance))")
        }
    }

    @Test("Translucent gradients cut through the dark appearance outline")
    func outlineRenditions() throws {
        let alphas = [(1.0, 0.5), (0.5, 1.0), (0.1, 1.0), (1.0, 0.1),
                      (0.1, 0.8), (0.5, 0.2), (1.0, 0.0), (0.0, 1.0)]
        var gradients = "", rows = ""
        for (i, pair) in alphas.enumerated() {
            gradients += ##"""
            <linearGradient id="g\##(i)">
              <stop offset="0" stop-color="#ffffff" stop-opacity="\##(pair.0)"/>
              <stop offset="1" stop-color="#000000" stop-opacity="\##(pair.1)"/>
            </linearGradient>
            """##
            rows += #"<rect y="\#(i * 128)" width="1024" height="128" fill="url(#g\#(i))"/>"#
        }
        try Self.checkRenditions(
            "<defs>\(gradients)</defs>\(rows)",
            background: ["solid": "srgb:0.2,0.4,0.6,1"], layer: ["glass": false],
            expected: [0x2dda72dc3d196a38, 0xff6221add0cccccc, 0x155428d6743cc723])
    }

    @Test("Shadows preserve partial coverage where two primitives meet")
    func shadowRenditions() throws {
        let blue = ["solid": Self.p3Blue]
        try Self.checkRenditions(
            ##"""
            <rect x="212" y="212" width="300" height="600" fill="#ffffff"/>
            <rect x="512" y="212" width="300" height="600" fill="#000000" fill-opacity="0.02"/>
            """##,
            background: blue, layer: [:], shadow: true,
            expected: [0x79963632e57b09d9, 0x968b78e843098e52, 0x9d6685d714ef7a50])
        try Self.checkRenditions(
            ##"""
            <rect x="212" y="212" width="540" height="600" fill="#ffffff"/>
            <rect x="752" y="212" width="60" height="600" fill="#000000"/>
            """##,
            background: blue, layer: [:], shadow: true,
            expected: [0xd5ecb65095f1d1e8, 0x9ad38f6e333ef520, 0xed3607f86ea25523])
    }

    @Test("A custom white background lowers both glass highlights")
    func brightGlassRenditions() throws {
        try Self.checkRenditions(
            #"""
            <rect x="212" y="212" width="300" height="600" fill="white"/>
            <rect x="512" y="212" width="300" height="600" fill="black"/>
            """#,
            background: ["solid": "display-p3:1,1,1,1"], layer: [:], shadow: true,
            expected: [0xf6a6863303392563, 0x740111d67cb18bb0, 0x16865b149c0b4ab6])
    }

    @Test("The shadow of a gradient stroke accounts for the inner miter")
    func miterRenditions() throws {
        try Self.checkRenditions(
            ##"""
            <defs><linearGradient id="g" x1="212" y1="0" x2="812" y2="0" gradientUnits="userSpaceOnUse">
              <stop offset="0" stop-color="#ffffff"/><stop offset="1" stop-color="#c0c0c0"/>
            </linearGradient></defs>
            <rect x="212" y="212" width="600" height="600" fill="#ffffff" stroke="url(#g)" stroke-width="8"/>
            """##,
            background: ["solid": Self.p3Blue], layer: [:], shadow: true,
            expected: [0xee5fdebb4cbb4bbd, 0xb45eca489c1e978f, 0xafb6b1d6702c3a8d])
    }

    @Test("Glass circles use the projected mask on the padded surface")
    func clippedGlassRenditions() throws {
        let black = ["solid": "display-p3:0,0,0,1"]
        try Self.checkRenditions(
            ##"<circle cx="512" cy="512" r="300" fill="#808080"/>"##,
            background: black, layer: [:],
            expected: [0xca2522b048866a04, 0x6ab264600f38f3cf, 0x411d9422786b3993])
        try Self.checkRenditions(
            ##"<circle cx="512" cy="512" r="304" fill="#808080"/>"##,
            background: black, layer: [:],
            expected: [0xb0401deed092c6d2, 0x3e1818ba7272bf4e, 0x463d9cda234cacef])
    }

    @Test("Material blur samples the inner texture bounds in each appearance")
    func materialBlurRenditions() throws {
        try Self.checkRenditions(
            ##"<circle cx="512" cy="512" r="300" fill="#ffffff"/>"##,
            background: ["solid": Self.p3Blue], layer: [:], shadow: true,
            groupOptions: [
                "blur-material-specializations": [["value": 0.3], ["appearance": "dark", "value": 0.6]],
            ],
            expected: [0x3e92a63347dfe01b, 0x067466b9e3183395, 0x163aff693d05d62e])
    }

    @Test("Antialiased fill and stroke ramps preserve half-precision rounding")
    func primitiveRampRenditions() throws {
        try Self.checkRenditions(
            ##"<circle cx="512" cy="512" r="305" fill="#808080"/>"##,
            background: ["solid": "display-p3:0,0,0,1"], layer: [:],
            expected: [0xc7998cdcc2f8993d, 0xcfe0922534388dc0, 0x2caba9b5b5e36ff3])
        try Self.checkRenditions(
            ##"<circle cx="512" cy="512" r="300" fill="none" stroke="#dadada" stroke-width="4"/>"##,
            background: ["solid": Self.p3Blue], layer: [:], shadow: true,
            expected: [0x1e5d07a181776f3b, 0x04af44253a8b17cf, 0xe8c8b896df0df8bb])
    }

    @Test("A polyline is painted through the fractional bounds of its mask")
    func polylineRenditions() throws {
        try Self.checkRenditions(
            ##"<polyline points="212,212 812,512 212,812" stroke="#ffffff" stroke-width="40"/>"##,
            background: ["solid": Self.p3Blue], layer: [:], shadow: true,
            expected: [0x0569016139b852dc, 0x92bb798ef27e2da7, 0x685a8c6a727b8290])
    }

    @Test("A wide circular stroke preserves the inner contour and its shadow")
    func circularStrokeRenditions() throws {
        try Self.checkRenditions(
            ##"<circle cx="512" cy="512" r="300" fill="none" stroke="#dadada" stroke-width="40"/>"##,
            background: ["solid": Self.p3Blue], layer: [:], shadow: true,
            expected: [0xa9c47c7a280c84c6, 0x764cdca74cd7825d, 0x3dbfac706af3c7d2])
    }

    @Test("The full glass square matches all three actool appearances")
    func glassRenditions() throws {
        try Self.checkRenditions(
            ##"<rect x="212" y="212" width="600" height="600" fill="#808080"/>"##,
            background: ["solid": "display-p3:0,0,0,1"], layer: [:],
            expected: [0x30f5e9606a47f491, 0xb9ec9718beb54fd4, 0x88f2fadd666b73bd])
    }

    @Test("A layer gradient matches every pixel of the Display P3 and tinted renditions")
    func gradientRenditions() throws {
        try Self.checkRenditions(
            #"<rect x="212" y="212" width="600" height="600" fill="white"/>"#,
            background: ["solid": "display-p3:1,1,1,1"],
            layer: ["glass": false, "fill": ["linear-gradient": [Self.p3Red, Self.p3Green]]],
            expected: [0x02024609cd23f607, 0x761804ebedef837c, 0x65bbf0c7fbb236b2])
    }

    @Test("Group blends use source coverage before compositing onto the background", arguments: [
        ("overlay", [65, 92, 123]), ("soft-light", [63, 96, 135]), ("hard-light", [112, 92, 108]),
        ("plus-darker", [25, 25, 52]), ("plus-lighter", [153, 153, 179]),
    ])
    func groupBlend(mode: String, expected: [Int]) throws {
        let pixel = try Self.render(fill: ["solid": "srgb:0.2,0.4,0.6,1"], layer: [:],
                                    group: ["blend-mode": mode], image: Self.square((204, 102, 51), alpha: 128))
        #expect(Self.near(pixel(512, 640), expected), "\(pixel(512, 640))")
    }

    @Test("Layer blending respects a translucent backdrop inside the group", arguments: [
        ("multiply", [74, 68, 65]), ("overlay", [97, 91, 100]), ("hard-light", [149, 91, 83]),
        ("plus-darker", [64, 26, 26]), ("plus-lighter", [191, 153, 153]),
    ])
    func layerBlend(mode: String, expected: [Int]) throws {
        let group: [String: Any] = [
            "layers": [["image-name": "top.svg", "glass": false, "blend-mode": mode],
                       ["image-name": "bottom.svg", "glass": false]],
            "shadow": ["kind": "none", "opacity": 0], "translucency": ["enabled": false],
        ]
        let model = try C.parseModel(["fill": ["solid": "srgb:0.2,0.4,0.6,1"], "groups": [group]])
        let images = ["top.svg": Self.square((204, 102, 51), alpha: 191),
                      "bottom.svg": Self.square((51, 102, 153), alpha: 191)]
        let bgra = C.render(model: model, images: images, appearance: nil)
        let i = (384 * 1024 + 512) * 4
        let actual = [Int(bgra[i + 2]), Int(bgra[i + 1]), Int(bgra[i])]
        #expect(Self.near(actual, expected), "\(actual)")
    }

    @Test("The two middle grays in one half-precision transfer bin render identically")
    func midGrayTransfer() throws {
        let lower = try Self.render(fill: ["solid": "srgb:0.5,0.5,0.5,1"])
        let upper = try Self.render(fill: ["solid": "srgb:0.502,0.502,0.502,1"])
        #expect(lower(512, 512) == [128, 128, 129])
        #expect((480..<544).map { lower($0, 512) } == (480..<544).map { upper($0, 512) })
    }

    @Test("The background is dithered per channel, including black in the tinted appearance")
    func backgroundDither() throws {
        let fill = ["solid": "srgb:0.04706,0.04706,0.04706,1"]
        let light = try Self.render(fill: fill)
        let tinted = try Self.render(fill: fill, appearance: .tinted)
        // The middle row of gray-12, a separate input from the two calibration colors.
        #expect((512..<520).map { light($0, 512) } == [
            [12, 12, 13], [12, 12, 12], [12, 12, 12], [12, 12, 12],
            [13, 13, 12], [13, 13, 13], [11, 11, 12], [13, 12, 13],
        ])
        #expect((512..<520).map { tinted($0, 512) } == [
            [0, 0, 1], [0, 0, 0], [0, 0, 0], [0, 0, 0],
            [1, 1, 0], [1, 1, 1], [0, 0, 0], [1, 0, 1],
        ])
    }

    @Test("An opaque neutral layer keeps only the common 127-pixel rounding pattern")
    func foregroundDither() throws {
        let pixel = try Self.render(fill: ["solid": Self.p3Blue],
                                    layer: ["fill": ["solid": "display-p3:0.3,0.3,0.3,1"]])
        for (x, y) in [(512, 512), (639, 512), (512, 639)] {
            #expect((x..<(x + 4)).map { pixel($0, y) } == [
                [77, 77, 77], [76, 76, 76], [76, 76, 76], [77, 77, 77],
            ])
        }
    }

    @Test("A gradient background mixes its stops in extended sRGB, Display P3 ones unclipped", arguments: [
        ([p3Red, p3Green], [74, 101, 0]),
        (["srgb:1.00000,0.00000,0.00000,1.00000", "srgb:0.00000,0.00000,1.00000,1.00000"], [127, 0, 128]),
    ])
    func gradientBackground(stops: [String], apple: [Int]) throws {
        let pixel = try Self.render(fill: ["linear-gradient": stops])
        #expect(Self.near(pixel(512, 512), apple), "\(pixel(512, 512))")
    }

    @Test("A half-transparent layer blends in extended sRGB", arguments: [
        (p3Red, p3Green, [74, 101, 0]),
        (p3Blue, p3Yellow, [127, 127, 89]),
        ("srgb:1.00000,0.00000,0.00000,1.00000", "srgb:0.00000,1.00000,0.00000,1.00000", [126, 128, 0]),
    ])
    func halfTransparentLayer(color: String, background: String, apple: [Int]) throws {
        let pixel = try Self.render(fill: ["solid": background], layer: ["fill": ["solid": color], "opacity": 0.5])
        #expect(Self.near(pixel(512, 512), apple), "\(pixel(512, 512))")
    }

    @Test("Tinted grays an image in sRGB and a fill in Display P3", arguments: [
        (nil, [54, 54, 54]),
        (p3Red, [54, 54, 54]),
        (p3Green, [183, 183, 183]),
        ("display-p3:0.20000,0.60000,0.60000,1.00000", [131, 131, 131]),
    ] as [(String?, [Int])])
    func tinted(color: String?, apple: [Int]) throws {
        let layer: [String: Any] = color.map { ["fill": ["solid": $0]] } ?? [:]
        let pixel = try Self.render(fill: ["solid": "display-p3:0.00000,0.00000,0.00000,1.00000"], layer: layer,
                                    image: Self.square((255, 0, 0)), appearance: .tinted)
        #expect(Self.near(pixel(512, 512), apple), "\(pixel(512, 512))")
    }

    @Test("Tinted converts an sRGB fill to Display P3 before applying layer opacity")
    func tintedSRGBFill() throws {
        let pixel = try Self.render(fill: ["solid": "srgb:0,1,0,1"],
                                    layer: ["fill": ["solid": "srgb:1,0,0,1"], "opacity": 0.5], appearance: .tinted)
        #expect(Self.near(pixel(512, 512), [44, 44, 44]), "\(pixel(512, 512))")
    }

    @Test("An automatic-gradient background is RenderBox's: lighter at the top, or darker at the bottom for a light color",
          arguments: [
        ("display-p3:0.30000,0.30000,0.30000,1.00000", [[118, 118, 118], [98, 98, 98], [76, 77, 76], [76, 77, 76]]),
        ("display-p3:0.00000,0.00000,0.00000,1.00000", [[47, 47, 47], [25, 25, 24], [0, 0, 0], [0, 0, 0]]),
        ("srgb:0.12549,0.25098,0.37647,1.00000", [[70, 100, 130], [52, 83, 114], [32, 64, 96], [32, 64, 95]]),
        ("display-p3:0.50000,0.25000,0.10000,1.00000", [[175, 103, 63], [157, 82, 37], [138, 59, 9], [138, 59, 8]]),
        ("display-p3:0.80000,0.80000,0.80000,1.00000", [[204, 205, 204], [202, 202, 202], [192, 192, 192], [184, 184, 183]]),
        ("display-p3:1.00000,1.00000,1.00000,1.00000", [[255, 255, 255], [253, 253, 253], [240, 240, 240], [230, 230, 229]]),
        ("display-p3:0.60000,0.80000,1.00000,1.00000", [[139, 206, 255], [136, 204, 255], [122, 195, 251], [113, 188, 244]]),
    ])
    func automaticGradientBackground(color: String, apple: [[Int]]) throws {
        let pixel = try Self.render(fill: ["automatic-gradient": color])
        for (y, expected) in zip([150, 400, 700, 900], apple) {
            #expect(Self.near(pixel(512, y), expected), "row \(y): \(pixel(512, y))")
        }
    }

    @Test("A layer's gradient spans its drawn shape, not the image around it", arguments: [
        ([p3Red, p3Green], [[255, 0, 0], [183, 16, 0], [65, 108, 0], [0, 196, 0], [0, 253, 0]]),
        (["display-p3:0.20000,0.20000,0.20000,1.00000", "display-p3:0.80000,0.80000,0.80000,1.00000"],
         [[50, 51, 51], [87, 86, 87], [131, 131, 131], [174, 173, 174], [200, 201, 201]]),
    ])
    func layerGradient(stops: [String], apple: [[Int]]) throws {
        let pixel = try Self.render(fill: ["solid": "display-p3:1.00000,1.00000,1.00000,1.00000"],
                                    layer: ["fill": ["linear-gradient": stops]])
        for (y, expected) in zip([220, 400, 520, 640, 760], apple) {
            #expect(Self.near(pixel(512, y), expected), "row \(y): \(pixel(512, y))")
        }
    }

    @Test("A shadow retains negative extended-sRGB components underneath translucent glass")
    func wideGamutShadow() throws {
        let pixel = try Self.render(
            fill: ["solid": "display-p3:0.9,0.1,0.1,0.5"],
            layer: ["glass": true, "fill": ["solid": "display-p3:1,1,1,0.5"]],
            group: ["shadow": ["kind": "neutral", "opacity": 0.5],
                    "translucency": ["enabled": true, "value": 0.5]],
            image: Self.disc(cy: 512, radius: 300))
        #expect(Self.near(pixel(512, 500), [249, 81, 96]), "\(pixel(512, 500))")
        #expect(Self.near(pixel(512, 730), [249, 44, 62]), "\(pixel(512, 730))")
    }

    @Test("A 20% opaque shape still has a glass highlight and a translucency gradient")
    func translucentGlassShape() throws {
        let pixel = try Self.render(
            fill: ["solid": Self.p3Blue], layer: ["glass": true],
            group: ["shadow": ["kind": "neutral", "opacity": 0.5],
                    "translucency": ["enabled": true, "value": 0.5]],
            image: Self.square(alpha: 51), appearance: .tinted)
        #expect(Self.near(pixel(512, 730), [30, 30, 30]), "\(pixel(512, 730))")
        #expect(Self.near(pixel(218, 490), [119, 119, 119]), "\(pixel(218, 490))")
    }

    @Test("Translucency fades over the glass shape's own rows", arguments: [
        ("disc", 0.8, [300, 400, 444, 588, 732], [247, 215, 197, 127, 59]),
        ("small disc", 0.5, [250, 300, 400], [236, 215, 163]),
        ("square", 0.5, [300, 400, 444, 588, 732], [252, 239, 229, 196, 154]),
    ])
    func translucency(shape: String, value: Double, rows: [Int], apple: [Int]) throws {
        let image = shape == "square" ? Self.square() : shape == "disc" ? Self.disc(cy: 512, radius: 300) : Self.disc(cy: 300, radius: 150)
        let pixel = try Self.render(fill: ["solid": "display-p3:0.00000,0.00000,0.00000,1.00000"], layer: ["glass": true],
                                    group: ["translucency": ["enabled": true, "value": value]], image: image)
        for (y, expected) in zip(rows, apple) {
            #expect(Self.near(pixel(512, y), [expected, expected, expected]), "row \(y): \(pixel(512, y))")
        }
    }

    @Test("Translucency is for glass: a group without glass stays opaque")
    func translucencyWithoutGlass() throws {
        let pixel = try Self.render(fill: ["solid": "display-p3:0.00000,0.00000,0.00000,1.00000"], layer: [:],
                                    group: ["translucency": ["enabled": true, "value": 0.5]], image: Self.disc(cy: 512, radius: 300))
        for y in [300, 512, 732] {
            #expect(Self.near(pixel(512, y), [255, 255, 255]), "row \(y): \(pixel(512, y))")
        }
    }

    @Test("Translucency includes a bitmap's transparent padding even when the dark image is a vector",
          arguments: ["shape.png", "shape.svg"])
    func bitmapBounds(darkImage: String) throws {
        let layer: [String: Any] = ["glass": true, "image-name-specializations": [
            ["value": "shape.png"], ["appearance": "dark", "value": darkImage]]]
        let pixel = try Self.render(fill: ["solid": Self.p3Blue], layer: layer,
                                    group: ["translucency": ["enabled": true, "value": 0.5]],
                                    imageName: "shape.png")
        #expect(Self.near(pixel(512, 400), [229, 229, 255]), "\(pixel(512, 400))")
        #expect(Self.near(pixel(512, 588), [202, 202, 255]), "\(pixel(512, 588))")
    }

    @Test("The thin outer border changes at a solid background's dark threshold", arguments: [
        ("display-p3:0.19,0.19,0.19,1", 160),
        ("display-p3:0.2,0.2,0.2,1", 145),
        ("display-p3:1,1,1,1", 232),
    ])
    func border(background: String, apple: Int) throws {
        let pixel = try Self.render(fill: ["solid": background])
        #expect(Self.near(pixel(512, 0), [apple, apple, apple]), "\(pixel(512, 0))")
    }

    @Test("The rim under the conic highlights blends white over the background", arguments: [
        ("display-p3:0,0,0,1", nil, 20),
        ("display-p3:0.5,0.5,0.5,1", nil, 138),
        ("display-p3:0,0,0,1", Appearance.dark, 59),
    ] as [(String, Appearance?, Int)])
    func rim(background: String, appearance: Appearance?, apple: Int) throws {
        let pixel = try Self.render(fill: ["solid": background], appearance: appearance)
        // The northeast corner is in the stroke and clear of both conic highlights.
        #expect(Self.near(pixel(963, 60), [apple, apple, apple], within: 1), "\(pixel(963, 60))")
    }
}
