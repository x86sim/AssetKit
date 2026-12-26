import Foundation
import Testing
@testable import AssetKit

/// Whether an unfilled SVG layer is light, so that it takes the light
/// background's fill in dark (actool 27.3, Xcode 27C47).
@Suite("SVG layer paints")
struct SVGPaintsTests {
    struct Row: Sendable, CustomTestStringConvertible {
        var name: String
        var body: String
        var root: String
        var light: Bool

        init(_ name: String, _ body: String, root: String = "", light: Bool) {
            self.name = name
            self.body = body
            self.root = root
            self.light = light
        }

        var testDescription: String { name }
    }

    static func svg(_ body: String, root: String = "") -> Data {
        Data(("<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" "
            + "width=\"1024\" height=\"1024\" viewBox=\"0 0 1024 1024\" \(root)>\(body)</svg>").utf8)
    }

    /// Each row is a probe icon compiled by Apple's actool 27.3: this SVG as
    /// the only layer, without a fill, on a blue background. light: the dark
    /// layer has the blue.
    @Test("An unfilled SVG layer is light as for actool 27.3", arguments: rows)
    func probe(_ row: Row) {
        #expect(SVGPaints.isLight(Self.svg(row.body, root: row.root)) == row.light)
    }

    @Test("Colors are read as CoreSVG does, without 8-bit rounding", arguments: [
        ("#d9d9d9", [217.0 / 255, 217.0 / 255, 217.0 / 255, 1]), ("#DDD", [13.0 / 15, 13.0 / 15, 13.0 / 15, 1]),
        ("rgb(85%, 85%, 85%)", [0.85, 0.85, 0.85, 1]), ("rgb(216.7 216.7 216.7)", [216.7 / 255, 216.7 / 255, 216.7 / 255, 1]),
        ("hsl(0, 0%, 85%)", [0.85, 0.85, 0.85, 1]), (" Gainsboro ", [220.0 / 255, 220.0 / 255, 220.0 / 255, 1]),
        ("color(display-p3 1 0.7 0.7)", [1, 0.7, 0.7, 1]), ("rgba(0, 0, 0, 0)", [0, 0, 0, 0]),
        // It stops at the first character that isn't a digit.
        ("#20g040", [0, 0, 32.0 / 255, 1]),
        ("#ffffff00", nil), ("transparent", nil), ("bogus", nil), ("rebeccapurple", nil), ("red !important", nil),
        ("color(display-p3 0.12345678901234 0.12345678901234 0.12345678901234)", nil),
    ] as [(String, [Double]?)])
    func colors(_ text: String, expected: [Double]?) {
        let color = SVGPaints.renderedColor(text)
        #expect(color.map { $0.color.components.dropLast() + [Double($0.alpha)] } == expected)
        #expect(color?.color.colorSpaceID == expected.map { _ in text.contains("p3") ? 3 : 1 })
    }

    /// CoreSVG's tree of these SVGs, read in the iOS 27.2 simulator.
    @Test("A color counts where CoreSVG can read it, and not through a use", arguments: [
        Row("current-color-black", ##"<rect width="9" height="9" fill="currentColor" color="#000000"/>"##, light: true),
        Row("important-black", ##"<rect width="9" height="9" style="fill:#000000 !important"/>"##, light: true),
        Row("use-default-black", ##"<defs><rect id="r" width="9" height="9"/></defs><use href="#r"/>"##, light: true),
        Row("use-in-black", ##"<defs><rect id="r" width="9" height="9"/></defs><g fill="#000000"><use href="#r"/></g>"##, light: true),
        Row("use-black", ##"<defs><rect id="r" width="9" height="9" fill="#ffffff"/></defs><use href="#r" fill="#000000"/>"##, light: false),
        Row("use-g-explicit-black", ##"<defs><g id="g"><rect width="9" height="9" fill="#000000"/></g></defs><use href="#g"/>"##, light: false),
        Row("use-in-definition", ##"<defs><g><rect id="r" width="9" height="9" fill="#000000"/></g></defs><use href="#r"/>"##, light: true),
        Row("css-after-black", ##"<rect class="a" width="9" height="9" fill="none"/><style>.a{stroke:#000000}</style>"##, light: true),
    ])
    func resolved(_ row: Row) {
        #expect(SVGPaints.isLight(Self.svg(row.body)) == row.light)
    }

    /// Fixtures/IconFill/LightShapes.icon (unfilled SVG squares on blue:
    /// gray #d6d6d6, gray #d9d9d9, white over a hidden black square, yellow)
    /// as actool 27.3 compiles it: in dark only #d9d9d9 has a fill, the blue.
    @Test("Light SVG layers in the compiled icon as actool 27.3")
    func lightShapesCompiled() throws {
        let fixtures = Bundle.module.url(forResource: "IconFill", withExtension: nil, subdirectory: "Fixtures")!
        let result = try IconComposerCompiler.compile(input: .init(
            name: "AppIcon", directory: fixtures.appendingPathComponent("LightShapes.icon"), idioms: ["iphone"]))
        var colors: [String: ColorBody] = [:]
        var fills: [String: String?] = [:]
        for rendition in result.renditions {
            switch rendition.body {
            case .color(let body): colors[rendition.name] = body
            case .iconGroup(let body) where rendition.appearance == .dark:
                fills[rendition.name] = try #require(body.layers.first).fillName
            default: break
            }
        }
        #expect(fills.count == 4)
        #expect(fills["AppIcon/Gray"] == .some(nil))
        #expect(fills["AppIcon/Hidden"] == .some(nil))
        #expect(fills["AppIcon/Yellow"] == .some(nil))
        let light = try #require(fills["AppIcon/Light"] ?? nil)
        #expect(colors[light]?.components == [0, 0, 1, 1])
    }

    @Test("The flat icon draws the same SVG paints as actool 27.3", arguments: [
        (##"<style>.a {fill:black !important}</style><rect class="a" fill="white" width="16" height="16"/>"##, [255, 255, 255]),
        (##"<style>rect.a {fill:white}</style><rect class="a" width="16" height="16"/>"##, [0, 0, 0]),
        (##"<style>.a{fill:black}.b{fill:white}</style><rect class="b a" width="16" height="16"/>"##, [0, 0, 0]),
        (##"<style>.p{stop-color:white}</style><defs><linearGradient id="g"><stop offset="0" class="p"/></linearGradient></defs><rect width="16" height="16" fill="url(#g)"/>"##, [0, 0, 0]),
        (##"<circle cx="8" cy="8" r="6" fill="color(srgb 0.7 0.4 0.2)"/>"##, [179, 102, 51]),
        (##"<circle cx="8" cy="8" r="6" fill="color(display-p3 0.7 0.4 0.2)"/>"##, [191, 97, 36]),
        (##"<rect width="16" height="16" fill="white"/><rect width="16" height="16" display="none"/>"##, [0, 0, 0]),
        (##"<rect width="16" height="16" fill="white"/><a href="#"><rect width="16" height="16"/></a>"##, [255, 255, 255]),
        (##"<rect width="16" height="16" fill="white"/><rect width="16" height="16" fill="transparent"/>"##, [0, 0, 0]),
        (##"<rect width="16" height="16" fill="#ffff"/>"##, [0, 0, 0]),
        (##"<rect width="16" height="16" fill="#ffffff00"/>"##, [0, 0, 0]),
        (##"<rect width="16" height="16" fill="color(srgb 1 0 0 / 0.5)"/>"##, [0, 0, 0]),
        (##"<rect width="16" height="16" fill="hsl(120,100%,50%)"/>"##, [0, 255, 210]),
        (##"<rect width="16" height="16" fill="hsl(120deg 100% 85%)"/>"##, [179, 255, 242]),
        (##"<rect width="16" height="16" fill="hsl(300,100%,50%)"/>"##, [255, 0, 0]),
        (##"<symbol id="s"><rect width="16" height="16" fill="red"/></symbol>"##, [255, 0, 0]),
        (##"<rect width="16" height="16" fill="white"/><defs><svg id="s"><rect width="16" height="16"/></svg></defs><use href="#s"/>"##, [255, 255, 255]),
    ])
    func flatPaint(body: String, apple: [Int]) throws {
        let data = Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16">\#(body)</svg>"#.utf8)
        let image = try IconComposerCompiler.loadSVG(data)
        let p = image.pixels[8 * 16 + 8]
        let actual = [Int(p.r), Int(p.g), Int(p.b)]
        #expect(p.a == 255)
        #expect(zip(actual, apple).allSatisfy { abs($0 - $1) <= 1 }, "\(actual)")
    }

    @Test("Fading to a transparent stop keeps the opaque stop's color")
    func transparentStop() throws {
        let data = Data(##"""
        <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16">
            <defs><linearGradient id="g">
                <stop offset="0" stop-color="white"/><stop offset="1" stop-color="black" stop-opacity="0"/>
            </linearGradient></defs>
            <rect width="16" height="16" fill="url(#g)"/>
        </svg>
        """##.utf8)
        let image = try IconComposerCompiler.loadSVG(data)
        let p = image.pixels[8 * 16 + 8]
        #expect(!image.lightShape)
        #expect(p.r == 255 && p.g == 255 && p.b == 255)
        #expect((110...130).contains(p.a))
    }

    @Test("A partially transparent gradient interpolates premultiplied stops in both directions", arguments: [
        ("1", "0.5", [140, 153, 166]), ("0.5", "1", [76, 89, 102]), ("0.1", "1", [35, 58, 82]),
    ])
    func partialStops(start: String, end: String, expected: [Int]) throws {
        typealias C = IconComposerCompiler
        let svg = Self.svg(##"""
        <defs><linearGradient id="g">
            <stop offset="0" stop-color="white" stop-opacity="\##(start)"/>
            <stop offset="100%" stop-color="black" style="stop-opacity:\##(end)"/>
        </linearGradient></defs>
        <rect width="1024" height="1024" fill="url(#g)"/>
        """##)
        let pixel = try FlatIconTests.render(fill: ["solid": "srgb:0.2,0.4,0.6,1"], layer: [:], image: C.loadSVG(svg))
        #expect(FlatIconTests.near(pixel(512, 512), expected), "\(pixel(512, 512))")
    }

    @Test("The two sides of a translucent middle stop interpolate independently")
    func threeStops() throws {
        let svg = Self.svg(##"""
        <defs><linearGradient id="g">
            <stop offset="0" stop-color="#ff0000" stop-opacity="0.5"/>
            <stop offset="50%" stop-color="#00ff00" stop-opacity="0.1"/>
            <stop offset="1" stop-color="#0000ff"/>
        </linearGradient></defs>
        <rect width="1024" height="1024" fill="url(#g)"/>
        """##)
        let pixel = try FlatIconTests.render(fill: ["solid": "srgb:0.2,0.4,0.6,1"], layer: [:],
                                             image: IconComposerCompiler.loadSVG(svg))
        for (x, expected) in [(256, [99, 93, 108]), (512, [45, 116, 139]), (768, [25, 84, 197])] {
            #expect(FlatIconTests.near(pixel(x, 32), expected), "\(pixel(x, 32))")
        }
    }

    @Test("Tinted uses the luminance of the SVG gradient stops before the fade")
    func tintedGradient() throws {
        typealias C = IconComposerCompiler
        let svg = Self.svg(##"""
        <defs><linearGradient id="g">
            <stop offset="0" stop-color="#ff0000"/><stop offset="1" stop-color="#00ff00" stop-opacity="0"/>
        </linearGradient></defs>
        <rect width="1024" height="1024" fill="url(#g)"/>
        """##)
        let group: [String: Any] = ["layers": [["image-name": "shape.svg", "glass": false]],
                                    "shadow": ["kind": "none", "opacity": 0], "translucency": ["enabled": false]]
        let model = try C.parseModel(["fill": ["solid": "srgb:0.2,0.4,0.6,1"], "groups": [group]])
        let image = try C.loadSVG(svg)
        let bgra = C.render(model: model, images: ["shape.svg": image], appearance: .tinted)
        for (x, expected) in [(256, 98), (512, 65), (768, 33)] {
            let i = (512 * 1024 + x) * 4
            #expect(abs(Int(bgra[i]) - expected) <= 1, "column \(x): \(bgra[i])")
        }
    }

    @Test("An automatic dark fill paints a white outline's interior only in dark")
    func outline() throws {
        let data = Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><circle cx="8" cy="8" r="6" fill="none" stroke="white"/></svg>"#.utf8)
        let image = try IconComposerCompiler.loadSVG(data)
        #expect(image.lightShape)
        #expect(image.pixels[8 * 16 + 8].a == 0)
        #expect(try #require(image.shape).bitmap(origin: .zero, side: 16).a[8 * 16 + 8] == 1)
    }

    @Test("An SVG that doesn't parse is not light")
    func broken() {
        #expect(!SVGPaints.isLight(Data("<svg><rect fill=\"#ffffff\"></svg>".utf8)))
        #expect(!SVGPaints.isLight(Data("<svg></svg></svg>".utf8)))
    }

    static let rows: [Row] = [
        Row("shape-b3b3b3", ##"<circle cx="512" cy="512" r="300" fill="#b3b3b3"/>"##, light: false),
        Row("shape-cccccc", ##"<circle cx="512" cy="512" r="300" fill="#cccccc"/>"##, light: false),
        Row("shape-cce6ff", ##"<circle cx="512" cy="512" r="300" fill="#cce6ff"/>"##, light: true),
        Row("shape-d9d9d9", ##"<circle cx="512" cy="512" r="300" fill="#d9d9d9"/>"##, light: true),
        Row("shape-e0e0e0", ##"<circle cx="512" cy="512" r="300" fill="#e0e0e0"/>"##, light: true),
        Row("shape-e6e6e6", ##"<circle cx="512" cy="512" r="300" fill="#e6e6e6"/>"##, light: true),
        Row("shape-f2f2f2", ##"<circle cx="512" cy="512" r="300" fill="#f2f2f2"/>"##, light: true),
        Row("shape-ffcccc", ##"<circle cx="512" cy="512" r="300" fill="#ffcccc"/>"##, light: true),
        Row("shape-ffe6e6", ##"<circle cx="512" cy="512" r="300" fill="#ffe6e6"/>"##, light: true),
        Row("shape-ffff00", ##"<circle cx="512" cy="512" r="300" fill="#ffff00"/>"##, light: false),
        Row("spec-none-bare-fill", ##"<circle cx="512" cy="512" r="300" fill="#ffffff"/>"##, light: true),
        Row("shape-d0d0d0", ##"<circle cx="512" cy="512" r="300" fill="#d0d0d0"/>"##, light: false),
        Row("shape-d4d4d4", ##"<circle cx="512" cy="512" r="300" fill="#d4d4d4"/>"##, light: false),
        Row("shape-d6d6d6", ##"<circle cx="512" cy="512" r="300" fill="#d6d6d6"/>"##, light: false),
        Row("shape-d8d8d8", ##"<circle cx="512" cy="512" r="300" fill="#d8d8d8"/>"##, light: false),
        Row("shape-d9d9d9", ##"<circle cx="512" cy="512" r="300" fill="#d9d9d9"/>"##, light: true),
        Row("shape-dadada", ##"<circle cx="512" cy="512" r="300" fill="#dadada"/>"##, light: true),
        Row("alpha-d9-0500", ##"<rect x="212" y="212" width="600" height="600" fill="#d9d9d9" fill-opacity="0.5"/>"##, light: true),
        Row("alpha-mix-black-002", ##"<rect x="212" y="212" width="300" height="600" fill="#ffffff"/><rect x="512" y="212" width="300" height="600" fill="#000000" fill-opacity="0.02"/>"##, light: false),
        Row("alpha-mix-black-01", ##"<rect x="212" y="212" width="300" height="600" fill="#ffffff"/><rect x="512" y="212" width="300" height="600" fill="#000000" fill-opacity="0.1"/>"##, light: false),
        Row("alpha-mix-black-015", ##"<rect x="212" y="212" width="300" height="600" fill="#ffffff"/><rect x="512" y="212" width="300" height="600" fill="#000000" fill-opacity="0.15"/>"##, light: false),
        Row("alpha-mix-black-02", ##"<rect x="212" y="212" width="300" height="600" fill="#ffffff"/><rect x="512" y="212" width="300" height="600" fill="#000000" fill-opacity="0.2"/>"##, light: false),
        Row("alpha-white-0200", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff" fill-opacity="0.2"/>"##, light: true),
        Row("alpha-white-0500", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff" fill-opacity="0.5"/>"##, light: true),
        Row("alpha-white-group-0500", ##"<g opacity="0.5"><rect x="212" y="212" width="600" height="600" fill="#ffffff"/></g>"##, light: true),
        Row("grad-black-02-white", ##"<defs><linearGradient id="g" x1="212" y1="0" x2="812" y2="0" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#000000"/><stop offset="0.2" stop-color="#ffffff"/><stop offset="1" stop-color="#ffffff"/></linearGradient></defs><rect x="212" y="212" width="600" height="600" fill="url(#g)"/>"##, light: false),
        Row("grad-c0-white", ##"<defs><linearGradient id="g" x1="212" y1="0" x2="812" y2="0" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#c0c0c0"/><stop offset="1" stop-color="#ffffff"/></linearGradient></defs><rect x="212" y="212" width="600" height="600" fill="url(#g)"/>"##, light: false),
        Row("grad-e0-f0", ##"<defs><linearGradient id="g" x1="212" y1="0" x2="812" y2="0" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#e0e0e0"/><stop offset="1" stop-color="#f0f0f0"/></linearGradient></defs><rect x="212" y="212" width="600" height="600" fill="url(#g)"/>"##, light: true),
        Row("grad-white-08-black", ##"<defs><linearGradient id="g" x1="212" y1="0" x2="812" y2="0" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#ffffff"/><stop offset="0.8" stop-color="#ffffff"/><stop offset="1" stop-color="#000000"/></linearGradient></defs><rect x="212" y="212" width="600" height="600" fill="url(#g)"/>"##, light: false),
        Row("grad-white-b0", ##"<defs><linearGradient id="g" x1="212" y1="0" x2="812" y2="0" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#ffffff"/><stop offset="1" stop-color="#b0b0b0"/></linearGradient></defs><rect x="212" y="212" width="600" height="600" fill="url(#g)"/>"##, light: false),
        Row("grad-white-black", ##"<defs><linearGradient id="g" x1="212" y1="0" x2="812" y2="0" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#ffffff"/><stop offset="1" stop-color="#000000"/></linearGradient></defs><rect x="212" y="212" width="600" height="600" fill="url(#g)"/>"##, light: false),
        Row("grad-white-c0", ##"<defs><linearGradient id="g" x1="212" y1="0" x2="812" y2="0" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#ffffff"/><stop offset="1" stop-color="#c0c0c0"/></linearGradient></defs><rect x="212" y="212" width="600" height="600" fill="url(#g)"/>"##, light: false),
        Row("over-black-under-white", ##"<rect x="212" y="212" width="600" height="600" fill="#000000"/><rect x="212" y="212" width="600" height="600" fill="#ffffff"/>"##, light: false),
        Row("over-white-under-black", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><rect x="212" y="212" width="600" height="600" fill="#000000"/>"##, light: false),
        Row("ring-dadada-4", ##"<circle cx="512" cy="512" r="300" fill="none" stroke="#dadada" stroke-width="4"/>"##, light: true),
        Row("ring-dadada-40", ##"<circle cx="512" cy="512" r="300" fill="none" stroke="#dadada" stroke-width="40"/>"##, light: true),
        Row("ring-white-4", ##"<circle cx="512" cy="512" r="300" fill="none" stroke="#ffffff" stroke-width="4"/>"##, light: true),
        Row("small-d9d9d9", ##"<circle cx="512" cy="512" r="12" fill="#d9d9d9"/>"##, light: true),
        Row("small-dadada", ##"<circle cx="512" cy="512" r="12" fill="#dadada"/>"##, light: true),
        Row("split-black-white-010", ##"<rect x="212" y="212" width="60" height="600" fill="#000000"/><rect x="272" y="212" width="540" height="600" fill="#ffffff"/>"##, light: false),
        Row("split-white-b0-050", ##"<rect x="212" y="212" width="300" height="600" fill="#ffffff"/><rect x="512" y="212" width="300" height="600" fill="#b0b0b0"/>"##, light: false),
        Row("split-white-b0-060", ##"<rect x="212" y="212" width="360" height="600" fill="#ffffff"/><rect x="572" y="212" width="240" height="600" fill="#b0b0b0"/>"##, light: false),
        Row("split-white-black-050", ##"<rect x="212" y="212" width="300" height="600" fill="#ffffff"/><rect x="512" y="212" width="300" height="600" fill="#000000"/>"##, light: false),
        Row("split-white-black-080", ##"<rect x="212" y="212" width="480" height="600" fill="#ffffff"/><rect x="692" y="212" width="120" height="600" fill="#000000"/>"##, light: false),
        Row("split-white-black-090", ##"<rect x="212" y="212" width="540" height="600" fill="#ffffff"/><rect x="752" y="212" width="60" height="600" fill="#000000"/>"##, light: false),
        Row("split-white-black-095", ##"<rect x="212" y="212" width="570" height="600" fill="#ffffff"/><rect x="782" y="212" width="30" height="600" fill="#000000"/>"##, light: false),
        Row("split-white-black-097", ##"<rect x="212" y="212" width="582" height="600" fill="#ffffff"/><rect x="794" y="212" width="18" height="600" fill="#000000"/>"##, light: false),
        Row("split-white-d0-050", ##"<rect x="212" y="212" width="300" height="600" fill="#ffffff"/><rect x="512" y="212" width="300" height="600" fill="#d0d0d0"/>"##, light: false),
        Row("split-yellow-cyan-050", ##"<rect x="212" y="212" width="300" height="600" fill="#ffff8c"/><rect x="512" y="212" width="300" height="600" fill="#8cffff"/>"##, light: false),
        Row("sq-9cffff", ##"<rect x="212" y="212" width="600" height="600" fill="#9cffff"/>"##, light: false),
        Row("sq-9effff", ##"<rect x="212" y="212" width="600" height="600" fill="#9effff"/>"##, light: true),
        Row("sq-a2ffff", ##"<rect x="212" y="212" width="600" height="600" fill="#a2ffff"/>"##, light: true),
        Row("sq-acffac", ##"<rect x="212" y="212" width="600" height="600" fill="#acffac"/>"##, light: false),
        Row("sq-aeffae", ##"<rect x="212" y="212" width="600" height="600" fill="#aeffae"/>"##, light: true),
        Row("sq-b2ffb2", ##"<rect x="212" y="212" width="600" height="600" fill="#b2ffb2"/>"##, light: true),
        Row("sq-b6b6ff", ##"<rect x="212" y="212" width="600" height="600" fill="#b6b6ff"/>"##, light: false),
        Row("sq-b8b8ff", ##"<rect x="212" y="212" width="600" height="600" fill="#b8b8ff"/>"##, light: true),
        Row("sq-bcbcff", ##"<rect x="212" y="212" width="600" height="600" fill="#bcbcff"/>"##, light: true),
        Row("sq-d8d8d8", ##"<rect x="212" y="212" width="600" height="600" fill="#d8d8d8"/>"##, light: false),
        Row("sq-d9d9d9", ##"<rect x="212" y="212" width="600" height="600" fill="#d9d9d9"/>"##, light: true),
        Row("sq-default-fill", ##"<rect x="212" y="212" width="600" height="600" />"##, light: false),
        Row("sq-ffb4b4", ##"<rect x="212" y="212" width="600" height="600" fill="#ffb4b4"/>"##, light: false),
        Row("sq-ffb8b8", ##"<rect x="212" y="212" width="600" height="600" fill="#ffb8b8"/>"##, light: false),
        Row("sq-ffbaba", ##"<rect x="212" y="212" width="600" height="600" fill="#ffbaba"/>"##, light: false),
        Row("sq-ffbcbc", ##"<rect x="212" y="212" width="600" height="600" fill="#ffbcbc"/>"##, light: true),
        Row("sq-ffc0c0", ##"<rect x="212" y="212" width="600" height="600" fill="#ffc0c0"/>"##, light: true),
        Row("sq-ffffa4", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffa4"/>"##, light: false),
        Row("sq-ffffa8", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffa8"/>"##, light: false),
        Row("sq-ffffaa", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffaa"/>"##, light: true),
        Row("sq-ffffb2", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffb2"/>"##, light: true),
        Row("sq-white-named", ##"<rect x="212" y="212" width="600" height="600" fill="white"/>"##, light: true),
        Row("sq-white-style", ##"<rect x="212" y="212" width="600" height="600" style="fill:#ffffff"/>"##, light: true),
        Row("color-hsl-085", ##"<rect x="212" y="212" width="600" height="600" fill="hsl(0,0%,85%)"/>"##, light: true),
        Row("color-named-gainsboro", ##"<rect x="212" y="212" width="600" height="600" fill="gainsboro"/>"##, light: true),
        Row("color-named-lightgray", ##"<rect x="212" y="212" width="600" height="600" fill="lightgray"/>"##, light: false),
        Row("color-p3-0849", ##"<rect x="212" y="212" width="600" height="600" fill="color(display-p3 0.849 0.849 0.849)"/>"##, light: false),
        Row("color-p3-0850", ##"<rect x="212" y="212" width="600" height="600" fill="color(display-p3 0.85 0.85 0.85)"/>"##, light: true),
        Row("color-rgb-2167", ##"<rect x="212" y="212" width="600" height="600" fill="rgb(216.7,216.7,216.7)"/>"##, light: false),
        Row("color-rgb-pct-0849", ##"<rect x="212" y="212" width="600" height="600" fill="rgb(84.9%,84.9%,84.9%)"/>"##, light: false),
        Row("color-rgb-pct-0850", ##"<rect x="212" y="212" width="600" height="600" fill="rgb(85%,85%,85%)"/>"##, light: true),
        Row("color-rgb-pct-0851", ##"<rect x="212" y="212" width="600" height="600" fill="rgb(85.1%,85.1%,85.1%)"/>"##, light: true),
        Row("color-short-ddd", ##"<rect x="212" y="212" width="600" height="600" fill="#ddd"/>"##, light: true),
        Row("svg-black-clipped", ##"<defs><clipPath id="c"><rect x="0" y="0" width="1" height="1"/></clipPath></defs><rect x="212" y="212" width="600" height="600" fill="#ffffff"/><rect x="312" y="312" width="400" height="400" fill="#000000" clip-path="url(#c)"/>"##, light: false),
        Row("svg-black-display-none", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><rect x="312" y="312" width="400" height="400" fill="#000000" display="none"/>"##, light: false),
        Row("svg-black-empty-path", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><path d="M 400 400" fill="#000000"/>"##, light: false),
        Row("svg-black-fill-opacity-0", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><rect x="312" y="312" width="400" height="400" fill="#000000" fill-opacity="0"/>"##, light: false),
        Row("svg-black-gradient-unused", ##"<defs><linearGradient id="u"><stop offset="0" stop-color="#000000"/><stop offset="1" stop-color="#000000"/></linearGradient></defs><rect x="212" y="212" width="600" height="600" fill="#ffffff"/>"##, light: true),
        Row("svg-black-in-defs", ##"<defs><rect id="r" x="312" y="312" width="400" height="400" fill="#000000"/></defs><rect x="212" y="212" width="600" height="600" fill="#ffffff"/>"##, light: true),
        Row("svg-black-masked", ##"<defs><mask id="m"><rect x="0" y="0" width="1024" height="1024" fill="#000000"/></mask></defs><rect x="212" y="212" width="600" height="600" fill="#ffffff"/><rect x="312" y="312" width="400" height="400" fill="#000000" mask="url(#m)"/>"##, light: false),
        Row("svg-black-opacity-0", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><rect x="312" y="312" width="400" height="400" fill="#000000" opacity="0"/>"##, light: false),
        Row("svg-black-outside", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><rect x="2000" y="2000" width="100" height="100" fill="#000000"/>"##, light: false),
        Row("svg-black-over-white-tiny", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><rect x="511" y="511" width="2" height="2" fill="#000000"/>"##, light: false),
        Row("svg-black-stop-hidden", ##"<defs><linearGradient id="g" x1="212" y1="0" x2="812" y2="0" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#000000"/><stop offset="0" stop-color="#ffffff"/><stop offset="1" stop-color="#ffffff"/></linearGradient></defs><rect x="212" y="212" width="600" height="600" fill="url(#g)"/>"##, light: false),
        Row("svg-black-stop-opacity-0", ##"<defs><linearGradient id="g" x1="212" y1="0" x2="812" y2="0" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#ffffff"/><stop offset="1" stop-color="#000000" stop-opacity="0"/></linearGradient></defs><rect x="212" y="212" width="600" height="600" fill="url(#g)"/>"##, light: false),
        Row("svg-black-stroke-none", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff" stroke="none"/>"##, light: true),
        Row("svg-black-stroke-width-0", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff" stroke="#000000" stroke-width="0"/>"##, light: false),
        Row("svg-black-stroke", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff" stroke="#000000" stroke-width="4"/>"##, light: false),
        Row("svg-black-under-white", ##"<rect x="312" y="312" width="400" height="400" fill="#000000"/><rect x="212" y="212" width="600" height="600" fill="#ffffff"/>"##, light: false),
        Row("svg-black-visibility-hidden", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><rect x="312" y="312" width="400" height="400" fill="#000000" visibility="hidden"/>"##, light: false),
        Row("svg-black-zero-size", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><rect x="312" y="312" width="0" height="0" fill="#000000"/>"##, light: false),
        Row("svg-current-color-white", ##"<rect x="212" y="212" width="600" height="600" fill="currentColor" color="#ffffff"/>"##, light: true),
        Row("svg-group-white-child-black", ##"<g fill="#ffffff"><rect x="212" y="212" width="600" height="600"/></g><g fill="#000000"></g>"##, light: true),
        Row("svg-radial-white-e0", ##"<defs><radialGradient id="g" cx="512" cy="512" r="300" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#ffffff"/><stop offset="1" stop-color="#e0e0e0"/></radialGradient></defs><rect x="212" y="212" width="600" height="600" fill="url(#g)"/>"##, light: true),
        Row("svg-rgba-black-0", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><rect x="312" y="312" width="400" height="400" fill="rgba(0,0,0,0)"/>"##, light: false),
        Row("svg-stroke-gradient-white-c0", ##"<defs><linearGradient id="g" x1="212" y1="0" x2="812" y2="0" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#ffffff"/><stop offset="1" stop-color="#c0c0c0"/></linearGradient></defs><rect x="212" y="212" width="600" height="600" fill="#ffffff" stroke="url(#g)" stroke-width="8"/>"##, light: false),
        Row("svg-white-on-black-group-fill", ##"<g fill="#000000"><rect x="212" y="212" width="600" height="600" fill="#ffffff"/></g>"##, light: true),
        Row("svg-clip-content-black", ##"<defs><clipPath id="c"><rect x="212" y="212" width="600" height="600" fill="#000000"/></clipPath></defs><rect x="212" y="212" width="600" height="600" fill="#ffffff" clip-path="url(#c)"/>"##, light: true),
        Row("svg-current-color-default", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><rect x="312" y="312" width="400" height="400" fill="currentColor"/>"##, light: true),
        Row("svg-current-color-group", ##"<g color="#ffffff"><rect x="212" y="212" width="600" height="600" fill="currentColor"/></g>"##, light: true),
        Row("svg-empty", ##""##, light: true),
        Row("svg-fill-inherit", ##"<g fill="#ffffff"><rect x="212" y="212" width="600" height="600" fill="inherit"/></g>"##, light: true),
        Row("svg-gradient-href-black", ##"<defs><linearGradient id="a"><stop offset="0" stop-color="#000000"/><stop offset="1" stop-color="#000000"/></linearGradient><linearGradient id="b" href="#a"/></defs><rect x="212" y="212" width="600" height="600" fill="url(#b)"/>"##, light: false),
        Row("svg-gradient-href-own-white", ##"<defs><linearGradient id="a"><stop offset="0" stop-color="#000000"/><stop offset="1" stop-color="#000000"/></linearGradient><linearGradient id="b" href="#a"><stop offset="0" stop-color="#ffffff"/><stop offset="1" stop-color="#ffffff"/></linearGradient></defs><rect x="212" y="212" width="600" height="600" fill="url(#b)"/>"##, light: false),
        Row("svg-gradient-no-stops", ##"<defs><linearGradient id="g"/></defs><rect x="212" y="212" width="600" height="600" fill="#ffffff"/><rect x="312" y="312" width="400" height="400" fill="url(#g)"/>"##, light: true),
        Row("svg-gradient-stop-default", ##"<defs><linearGradient id="g"><stop offset="0"/><stop offset="1" stop-color="#ffffff"/></linearGradient></defs><rect x="212" y="212" width="600" height="600" fill="url(#g)"/>"##, light: false),
        Row("svg-gradient-stop-style", ##"<defs><linearGradient id="g"><stop offset="0" style="stop-color:#ffffff"/><stop offset="1" style="stop-color:#ffffff"/></linearGradient></defs><rect x="212" y="212" width="600" height="600" fill="url(#g)"/>"##, light: true),
        Row("svg-group-display-none-black", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><g display="none"><rect x="312" y="312" width="400" height="400" fill="#000000"/></g>"##, light: false),
        Row("svg-group-stroke-black", ##"<g stroke="#000000"><rect x="212" y="212" width="600" height="600" fill="#ffffff"/></g>"##, light: false),
        Row("svg-hex8-white-0", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff00"/>"##, light: true),
        Row("svg-hsl-green-085", ##"<rect x="212" y="212" width="600" height="600" fill="hsl(120,100%,85%)"/>"##, light: true),
        Row("svg-image-black", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><image x="312" y="312" width="400" height="400" href="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEElEQVR4nGNgYGD4D8UQBgAd9AP9yOH2qAAAAABJRU5ErkJggg=="/>"##, light: true),
        Row("svg-line-white-stroke", ##"<line x1="212" y1="512" x2="812" y2="512" stroke="#ffffff" stroke-width="40"/>"##, light: false),
        Row("svg-mask-content-black", ##"<defs><mask id="m"><rect width="1024" height="1024" fill="#000000"/></mask></defs><rect x="212" y="212" width="600" height="600" fill="#ffffff" mask="url(#m)"/>"##, light: true),
        Row("svg-only-fill-none", ##"<rect x="212" y="212" width="600" height="600" fill="none"/>"##, light: true),
        Row("svg-p3-tint-084", ##"<rect x="212" y="212" width="600" height="600" fill="color(display-p3 1 0.68 0.68)"/>"##, light: false),
        Row("svg-p3-tint-085", ##"<rect x="212" y="212" width="600" height="600" fill="color(display-p3 1 0.7 0.7)"/>"##, light: true),
        Row("svg-pattern-black", ##"<defs><pattern id="p" width="10" height="10" patternUnits="userSpaceOnUse"><rect width="5" height="5" fill="#000000"/></pattern></defs><rect x="212" y="212" width="600" height="600" fill="#ffffff"/><rect x="312" y="312" width="400" height="400" fill="url(#p)"/>"##, light: true),
        Row("svg-polyline-white-stroke", ##"<polyline points="212,212 812,512 212,812" stroke="#ffffff" stroke-width="40"/>"##, light: false),
        Row("svg-rgb-spaces", ##"<rect x="212" y="212" width="600" height="600" fill="rgb(255 255 255)"/>"##, light: true),
        Row("svg-root-fill-white", ##"<rect x="212" y="212" width="600" height="600" />"##, root: ##"fill="#ffffff""##, light: true),
        Row("svg-style-attr-over-attr", ##"<rect x="212" y="212" width="600" height="600" fill="#000000" style="fill:#ffffff"/>"##, light: true),
        Row("svg-style-cdata-white", ##"<style><![CDATA[ .a { fill: #ffffff; } ]]></style><rect x="212" y="212" width="600" height="600" class="a"/>"##, light: true),
        Row("svg-style-class-black-over-attr", ##"<style>.a{fill:#000000}</style><rect x="212" y="212" width="600" height="600" class="a" fill="#ffffff"/>"##, light: true),
        Row("svg-style-class-black-unused", ##"<style>.b{fill:#000000}</style><rect x="212" y="212" width="600" height="600" fill="#ffffff"/>"##, light: true),
        Row("svg-style-class-white", ##"<style>.a{fill:#ffffff}</style><rect x="212" y="212" width="600" height="600" class="a"/>"##, light: true),
        Row("svg-style-id-white", ##"<style>#r{fill:#ffffff}</style><rect x="212" y="212" width="600" height="600" id="r"/>"##, light: true),
        Row("svg-style-tag-white", ##"<style>rect{fill:#ffffff}</style><rect x="212" y="212" width="600" height="600" />"##, light: true),
        Row("svg-symbol-black-unused", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><symbol id="s"><rect width="10" height="10" fill="#000000"/></symbol>"##, light: false),
        Row("svg-symbol-black-used", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><symbol id="s"><rect width="10" height="10" fill="#000000"/></symbol><use href="#s"/>"##, light: false),
        Row("svg-text-black", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><text x="312" y="600" font-size="200" fill="#000000">A</text>"##, light: false),
        Row("svg-text-white", ##"<text x="212" y="600" font-size="400" fill="#ffffff">A</text>"##, light: true),
        Row("svg-transparent", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><rect x="312" y="312" width="400" height="400" fill="transparent"/>"##, light: true),
        Row("svg-upper-hex", ##"<rect x="212" y="212" width="600" height="600" fill="#FFFFFF"/>"##, light: true),
        Row("svg-upper-named", ##"<rect x="212" y="212" width="600" height="600" fill="WHITE"/>"##, light: true),
        Row("svg-url-missing-fallback-white", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><rect x="312" y="312" width="400" height="400" fill="url(#missing) #ffffff"/>"##, light: true),
        Row("svg-url-missing", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><rect x="312" y="312" width="400" height="400" fill="url(#missing)"/>"##, light: true),
        Row("svg-use-black", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><defs><rect id="d" x="312" y="312" width="400" height="400" fill="#000000"/></defs><use href="#d"/>"##, light: false),
        Row("svg-use-inherits-white", ##"<defs><rect id="d" x="212" y="212" width="600" height="600"/></defs><use href="#d" fill="#ffffff"/>"##, light: true),
        Row("svg-use-white-only", ##"<defs><rect id="w" x="212" y="212" width="600" height="600" fill="#ffffff"/></defs><use href="#w"/>"##, light: true),
        Row("svg-use-xlink-black", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><defs><rect id="d" x="312" y="312" width="400" height="400" fill="#000000"/></defs><use xlink:href="#d"/>"##, light: false),
        Row("color-rebeccapurple", ##"<rect x="212" y="212" width="600" height="600" fill="rebeccapurple"/>"##, light: true),
        Row("color-root-current-white", ##"<rect x="212" y="212" width="600" height="600" fill="currentColor"/>"##, root: ##"color="#ffffff""##, light: true),
        Row("color-srgb-white", ##"<rect x="212" y="212" width="600" height="600" fill="color(srgb 1 1 1)"/>"##, light: true),
        Row("color-unknown", ##"<rect x="212" y="212" width="600" height="600" fill="notacolor"/>"##, light: true),
        Row("css-attribute-white", ##"<style>[id=r]{fill:#ffffff}</style><rect x="212" y="212" width="600" height="600" id="r"/>"##, light: false),
        Row("css-child-black", ##"<style>.a{fill:#ffffff} g>.a{fill:#000000}</style><g><rect x="212" y="212" width="600" height="600" class="a"/></g>"##, light: true),
        Row("css-class-over-tag-later", ##"<style>.a{fill:#000000} rect{fill:#ffffff}</style><rect x="212" y="212" width="600" height="600" class="a"/>"##, light: true),
        Row("css-descendant-black", ##"<style>.a{fill:#ffffff} g .a{fill:#000000}</style><g><rect x="212" y="212" width="600" height="600" class="a"/></g>"##, light: false),
        Row("css-group-class-white", ##"<style>.a{fill:#ffffff}</style><g class="a"><rect x="212" y="212" width="600" height="600" /></g>"##, light: true),
        Row("css-id-over-class", ##"<style>#r{fill:#ffffff} .a{fill:#000000}</style><rect x="212" y="212" width="600" height="600" class="a" id="r"/>"##, light: true),
        Row("css-important-black", ##"<style>.a{fill:#000000 !important}</style><rect x="212" y="212" width="600" height="600" class="a" fill="#ffffff"/>"##, light: true),
        Row("css-in-defs-white", ##"<defs><style>.cls-1{fill:#fff;}</style></defs><rect x="212" y="212" width="600" height="600" class="cls-1"/>"##, light: true),
        Row("css-order-later-black", ##"<style>.a{fill:#ffffff} .a{fill:#000000}</style><rect x="212" y="212" width="600" height="600" class="a"/>"##, light: false),
        Row("css-order-later-white", ##"<style>.a{fill:#000000} .a{fill:#ffffff}</style><rect x="212" y="212" width="600" height="600" class="a"/>"##, light: true),
        Row("css-pseudo-white", ##"<style>rect:first-child{fill:#ffffff}</style><rect x="212" y="212" width="600" height="600" />"##, light: false),
        Row("css-tag-before-class", ##"<style>rect{fill:#000000} .a{fill:#ffffff}</style><rect x="212" y="212" width="600" height="600" class="a"/>"##, light: false),
        Row("css-two-classes-white", ##"<style>.a.b{fill:#ffffff}</style><rect x="212" y="212" width="600" height="600" class="a b"/>"##, light: false),
        Row("css-universal-white", ##"<style>*{fill:#ffffff}</style><rect x="212" y="212" width="600" height="600" />"##, light: false),
        Row("svg-anchor-black", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><a href="#"><rect x="312" y="312" width="400" height="400"/></a>"##, light: true),
        Row("svg-clip-outside-defs-black", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><clipPath id="c"><rect width="5" height="5" fill="#000000"/></clipPath>"##, light: true),
        Row("svg-href-own-black-ref-white", ##"<defs><linearGradient id="a"><stop offset="0" stop-color="#ffffff"/><stop offset="1" stop-color="#ffffff"/></linearGradient><linearGradient id="b" href="#a"><stop offset="0" stop-color="#000000"/><stop offset="1" stop-color="#000000"/></linearGradient></defs><rect x="212" y="212" width="600" height="600" fill="url(#b)"/>"##, light: false),
        Row("svg-marker-black", ##"<defs><marker id="m"><path d="M0 0L5 5" fill="#000000"/></marker></defs><path d="M212 212L812 812" stroke="#ffffff" stroke-width="40" fill="none" marker-end="url(#m)"/>"##, light: true),
        Row("svg-mask-outside-defs-black", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><mask id="m"><rect width="5" height="5" fill="#000000"/></mask>"##, light: true),
        Row("svg-nested-svg-black", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><svg x="0" y="0" width="10" height="10"><rect width="5" height="5"/></svg>"##, light: false),
        Row("svg-pattern-outside-defs-black", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><pattern id="p" width="10" height="10"><rect width="5" height="5" fill="#000000"/></pattern>"##, light: true),
        Row("svg-stroke-only-white", ##"<circle cx="512" cy="512" r="300" fill="none" stroke="#ffffff" stroke-width="40"/>"##, light: true),
        Row("svg-text-black-tspan-white", ##"<text x="212" y="600" font-size="400" fill="#000000"><tspan fill="#ffffff">A</tspan></text>"##, light: false),
        Row("svg-xlink-href-black", ##"<defs><linearGradient id="a"><stop offset="0" stop-color="#000000"/></linearGradient><linearGradient id="b" xlink:href="#a"/></defs><rect x="212" y="212" width="600" height="600" fill="url(#b)"/>"##, light: false),
        Row("css-class-before-id", ##"<style>.a{fill:#ffffff} #r{fill:#000000}</style><rect x="212" y="212" width="600" height="600" class="a" id="r"/>"##, light: false),
        Row("css-classes-attr-order", ##"<style>.a{fill:#ffffff} .b{fill:#000000}</style><rect x="212" y="212" width="600" height="600" class="b a"/>"##, light: true),
        Row("css-classes-rule-order", ##"<style>.b{fill:#000000} .a{fill:#ffffff}</style><rect x="212" y="212" width="600" height="600" class="a b"/>"##, light: false),
        Row("css-descendant-tag", ##"<style>g rect{fill:#ffffff}</style><g><rect x="212" y="212" width="600" height="600" /></g>"##, light: true),
        Row("css-descendant-unmatched", ##"<style>.a{fill:#ffffff} h .a{fill:#000000}</style><rect x="212" y="212" width="600" height="600" class="a"/>"##, light: false),
        Row("css-id-before-tag", ##"<style>#r{fill:#000000} rect{fill:#ffffff}</style><rect x="212" y="212" width="600" height="600" id="r"/>"##, light: true),
        Row("css-list", ##"<style>.b, .a{fill:#ffffff}</style><rect x="212" y="212" width="600" height="600" class="a"/>"##, light: true),
        Row("css-stop-class-black", ##"<style>.k{stop-color:#000000}</style><defs><linearGradient id="g"><stop offset="0" stop-color="#ffffff" class="k"/></linearGradient></defs><rect x="212" y="212" width="600" height="600" fill="url(#g)"/>"##, light: true),
        Row("css-stroke-class-black", ##"<style>.s{stroke:#000000}</style><rect x="212" y="212" width="600" height="600" fill="#ffffff" class="s"/>"##, light: false),
        Row("css-tag-before-id", ##"<style>rect{fill:#000000} #r{fill:#ffffff}</style><rect x="212" y="212" width="600" height="600" id="r"/>"##, light: false),
        Row("css-tag-class", ##"<style>rect.a{fill:#ffffff}</style><rect x="212" y="212" width="600" height="600" class="a"/>"##, light: false),
        Row("css-two-sheets-later-black", ##"<style>.a{fill:#ffffff}</style><style>.a{fill:#000000}</style><rect x="212" y="212" width="600" height="600" class="a"/>"##, light: false),
        Row("svg-g-display-none-in-a", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><a><g><rect width="5" height="5"/></g></a>"##, light: true),
        Row("svg-switch-black", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><switch><rect x="312" y="312" width="400" height="400"/></switch>"##, light: true),
        Row("svg-symbol-in-defs-black", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><defs><symbol id="s"><rect width="5" height="5"/></symbol></defs>"##, light: true),
        Row("svg-tspan-black", ##"<text x="212" y="600" font-size="400" fill="#ffffff"><tspan fill="#000000">A</tspan></text>"##, light: true),
        Row("svg-use-in-a", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><defs><rect id="d" width="5" height="5"/></defs><a><use href="#d"/></a>"##, light: true),
        Row("svg-use-of-symbol-in-defs", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><defs><symbol id="s"><rect width="5" height="5"/></symbol></defs><use href="#s"/>"##, light: true),
        Row("svg-child-spaced-black", ##"<style>.a{fill:#ffffff} g > .a{fill:#000000}</style><g><rect x="212" y="212" width="600" height="600" class="a"/></g>"##, light: false),
        Row("svg-use-g-black", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><defs><g id="g"><rect width="5" height="5"/></g></defs><use href="#g"/>"##, light: true),
        Row("svg-use-svg-black", ##"<rect x="212" y="212" width="600" height="600" fill="#ffffff"/><defs><svg id="s"><rect width="5" height="5"/></svg></defs><use href="#s"/>"##, light: true),
    ]
}
