import Foundation
import Testing
@testable import AssetKit

/// Which SVGs are drawn as actool 27.3 does and which librsvg gets, and the
/// rules of CoreSVG, CoreGraphics and RenderBox that differ from the standard.
@Suite("Icon Composer SVG drawing")
struct SVGDrawingTests {
    private typealias C = IconComposerCompiler
    private typealias Drawing = SVGPaints.Drawing

    struct Row: Sendable, CustomTestStringConvertible {
        let name, body, other: String
        init(_ name: String, _ body: String, _ other: String = "") { (self.name, self.body, self.other) = (name, body, other) }
        var testDescription: String { name }
    }

    private static func svg(_ body: String, root: String = #"width="64" height="64" viewBox="0 0 64 64""#) -> Data {
        Data(#"<svg xmlns="http://www.w3.org/2000/svg" \#(root)>\#(body)</svg>"#.utf8)
    }

    /// 64 by 64 pixels, one per unit.
    private static func draw(_ body: String) throws -> GlassRender.Image {
        try #require(SVGPaints.layer(svg(body)).drawing, "drawn by librsvg").bitmap(origin: .zero, side: 64)
    }

    private static func shapes(_ body: String) throws -> [Drawing.Shape] {
        try #require(SVGPaints.layer(svg(body)).drawing, "drawn by librsvg").elements.compactMap {
            if case .shape(let shape) = $0 { shape } else { nil }
        }
    }

    private static func difference(_ a: GlassRender.Image, _ b: GlassRender.Image) -> Float {
        [(a.r, b.r), (a.g, b.g), (a.b, b.b), (a.a, b.a)].reduce(0) { zip($1.0, $1.1).reduce($0) { max($0, abs($1.0 - $1.1)) } }
    }

    // MARK: - Which renderer

    @Test("What CoreSVG draws and this doesn't goes to librsvg", arguments: [
        Row("transform", #"<rect width="9" height="9" transform="rotate(9)"/>"#),
        Row("transform on a group", #"<g transform="scale(2)"><rect width="9" height="9"/></g>"#),
        Row("filter", ##"""
            <filter id="f"><feGaussianBlur stdDeviation="2"/></filter><rect width="9" height="9" filter="url(#f)"/>
            """##),
        Row("even-odd rule", #"<path fill-rule="evenodd" d="M8 8H56V56H8ZM16 16H48V48H16Z"/>"#),
        Row("even-odd rule on a group", #"<g fill-rule="evenodd"><path d="M8 8H56V56H8ZM16 16H48V48H16Z"/></g>"#),
        Row("even-odd rule in a sheet", #"<style>path{fill-rule:evenodd}</style><path d="M8 8H56V56H8ZM9 9H48V48H9Z"/>"#),
        Row("dashes", ##"<path d="M8 32H56" stroke="#fff" stroke-dasharray="4 2"/>"##),
        Row("dashes on a group", ##"<g stroke-dasharray="4 2"><circle cx="32" cy="32" r="9" stroke="#fff"/></g>"##),
        Row("stroke along a curve", ##"<path d="M8 32C8 8 56 8 56 32" stroke="#fff"/>"##),
        Row("stroke along two subpaths", ##"<path d="M8 8H56M8 56H56" stroke="#fff"/>"##),
        Row("rounded corners", #"<rect width="9" height="9" rx="2"/>"#),
        Row("clip path", ##"<clipPath id="c"><rect width="9" height="9"/></clipPath><circle r="9" clip-path="url(#c)"/>"##),
        Row("gradient transform", ##"""
            <linearGradient id="g" gradientTransform="scale(2)"><stop/></linearGradient><rect width="9" height="9" fill="url(#g)"/>
            """##),
        Row("gradient with a focus", ##"""
            <radialGradient id="g" fx="0.2"><stop/></radialGradient><rect width="9" height="9" fill="url(#g)"/>
            """##),
        Row("gradient around a round corner", ##"""
            <linearGradient id="g"><stop/></linearGradient><path d="M8 8H56V56" stroke="url(#g)" stroke-linejoin="round"/>
            """##),
        Row("centered text", #"<text x="32" y="32" text-anchor="middle">A</text>"#),
        Row("text with an outline", ##"<text x="32" y="32" stroke="#fff">A</text>"##),
    ])
    func fallback(_ row: Row) {
        #expect(SVGPaints.layer(Self.svg(row.body)).drawing == nil)
    }

    // Apple's renderer in the iOS 27.2 simulator draws the same with and without
    // these. Markers, paint-order and mix-blend-mode aren't even in CoreSVG's
    // list of names.
    @Test("What CoreSVG doesn't read has no effect", arguments: [
        Row("markers", ##"""
            <defs><marker id="m" markerWidth="4" markerHeight="4"><circle cx="2" cy="2" r="2"/></marker></defs>
            <polyline points="8,40 32,20 56,40" fill="none" stroke="#fff" stroke-width="6" marker-start="url(#m)"
              marker-mid="url(#m)" marker-end="url(#m)"/>
            """##, ##"<polyline points="8,40 32,20 56,40" fill="none" stroke="#fff" stroke-width="6"/>"##),
        Row("markers on a group", ##"""
            <marker id="m" markerWidth="4" markerHeight="4"><circle cx="2" cy="2" r="2"/></marker>
            <g style="marker-end:url(#m)"><path d="M8 32H56" stroke="#fff"/></g>
            """##, ##"<path d="M8 32H56" stroke="#fff"/>"##),
        Row("paint order", ##"<circle cx="32" cy="32" r="16" fill="#222" stroke="#fff" stroke-width="8" paint-order="stroke"/>"##,
            ##"<circle cx="32" cy="32" r="16" fill="#222" stroke="#fff" stroke-width="8"/>"##),
        Row("blend mode", ##"""
            <rect width="40" height="40" fill="#f80"/>
            <rect x="20" width="40" height="40" fill="#08f" style="mix-blend-mode:multiply;isolation:isolate"/>
            """##, ##"<rect width="40" height="40" fill="#f80"/><rect x="20" width="40" height="40" fill="#08f"/>"##),
        Row("visibility", ##"""
            <g display="none"><rect width="40" height="40" fill="#f80"/></g>
            <rect x="20" width="40" height="40" visibility="hidden"/>
            """##, ##"<rect width="40" height="40" fill="#f80"/><rect x="20" width="40" height="40"/>"##),
        Row("links and unknown elements", #"""
            <title>A</title><a><rect width="40" height="40"/></a><switch><rect width="40" height="40"/></switch>
            <rect x="20" width="40" height="40"/>
            """#, #"<rect x="20" width="40" height="40"/>"#),
        Row("units", #"<rect x="20px" y="10%" width="40em" height="30pt"/>"#, #"<rect x="20" y="10" width="40" height="30"/>"#),
        Row("dashes without a length", ##"<path d="M8 32H56" stroke="#fff" stroke-dasharray="0"/>"##,
            ##"<path d="M8 32H56" stroke="#fff"/>"##),
        Row("filter on a group", ##"""
            <filter id="f"><feGaussianBlur stdDeviation="2"/></filter><g filter="url(#f)"><rect width="40" height="40"/></g>
            """##, #"<rect width="40" height="40"/>"#),
        Row("spread method", ##"""
            <linearGradient id="g" x2="0.2" spreadMethod="repeat"><stop/><stop offset="1" stop-color="#fff"/></linearGradient>
            <rect width="40" height="40" fill="url(#g)"/>
            """##, ##"""
            <linearGradient id="g" x2="0.2"><stop/><stop offset="1" stop-color="#fff"/></linearGradient>
            <rect width="40" height="40" fill="url(#g)"/>
            """##),
    ])
    func ignored(_ row: Row) throws {
        #expect(try Self.difference(Self.draw(row.body), Self.draw(row.other)) == 0)
        #expect(try Self.isSameForLibrsvg(row))
    }

    /// Whether librsvg draws both the same if something else needs it.
    private static func isSameForLibrsvg(_ row: Row) throws -> Bool {
        let images = try [row.body, row.other].map { try C.loadSVG(svg($0 + #"<path d="M60 60H64V64Z" transform="scale(1)"/>"#)) }
        try #require(images.allSatisfy { $0.drawing == nil })
        return zip(images[0].pixels, images[1].pixels).allSatisfy { $0.r == $1.r && $0.g == $1.g && $0.b == $1.b && $0.a == $1.a }
    }

    @Test("Opacities and lengths are CoreSVG's in librsvg, too", arguments: [
        Row("nested opacity", ##"<g opacity="0.5"><rect width="40" height="40" fill="#f80" opacity="0.5"/></g>"##,
            ##"<g opacity="0.5"><rect width="40" height="40" fill="#f80" fill-opacity="0.25"/></g>"##),
        Row("nested fill opacity", ##"<g fill-opacity="0.5"><rect width="40" height="40" fill="#f80" fill-opacity="0.5"/></g>"##,
            ##"<rect width="40" height="40" fill="#f80" fill-opacity="0.25"/>"##),
        Row("opacity where the fill was set", ##"<g fill="#f80"><rect width="40" height="40" fill-opacity="0.5"/></g>"##,
            ##"<rect width="40" height="40" fill="#f80"/>"##),
        Row("opacity in percent", ##"<rect width="40" height="40" opacity="50%"/>"##, ##"<rect width="40" height="40"/>"##),
        Row("inches and centimeters", #"<rect x="0.1in" y="1 mm" width="1cm" height="0.5 IN"/>"#,
            #"<rect x="7.2" y="2.834646" width="28.346457" height="36"/>"#),
        Row("line in a style", ##"<path d="M8 32H56" stroke="#fff" style="stroke-width:2em"/>"##,
            ##"<path d="M8 32H56" stroke="#fff" stroke-width="2"/>"##),
    ])
    func normalized(_ row: Row) throws {
        #expect(try Self.difference(Self.draw(row.body), Self.draw(row.other)) < 0.001)
        #expect(try Self.isSameForLibrsvg(row))
    }

    @Test("librsvg draws a small SVG at the size of its layer")
    func enlarged() throws {
        let data = Self.svg(#"<path d="M8 8H56V56H8Z" transform="scale(1)"/>"#)
        let image = try C.loadSVG(data, scale: 10)
        #expect(image.width == 64)
        for (scale, side) in [(10, 640), (1e30, 2048), (1e-30, 1)] as [(Double, Int)] {
            let raster = try #require(C.loadSVG(data, scale: scale).raster)
            #expect(raster == (side, side))
        }
        let model = try C.parseModel(["fill": ["solid": FlatIconTests.p3Yellow], "groups": [[
            "layers": [["image-name": "a.svg", "glass": false, "position": ["scale": 10, "translation-in-points": [0, 0]]]],
            "shadow": ["kind": "none", "opacity": 0], "translucency": ["enabled": false],
        ]]])
        let bgra = C.render(model: model, images: ["a.svg": image], appearance: nil)
        let row = 500 * 1024 * 4, red = [271, 272].map { bgra[row + $0 * 4 + 2] }
        #expect(red == [255, 0])
    }

    @Test("Styles, uses and gradients follow CoreSVG", arguments: [
        Row("attribute over a sheet", ##"<style>.a{fill:#f00}</style><rect class="a" width="40" height="40" fill="#fff"/>"##,
            ##"<rect width="40" height="40" fill="#fff"/>"##),
        Row("unreadable paint", ##"<g fill="#f80"><rect width="40" height="40" fill="rebeccapurple"/></g>"##,
            ##"<rect width="40" height="40" fill="#f80"/>"##),
        Row("inherited currentColor", ##"""
            <g color="#f80"><rect width="40" height="40" fill="currentColor" fill-opacity="0.5"/></g>
            """##, ##"<rect width="40" height="40" fill="#f80" fill-opacity="0.5"/>"##),
        Row("currentColor beside its color", ##"""
            <rect width="40" height="40" color="#f80" fill="currentColor" fill-opacity="0.5"/>
            """##, ##"<rect width="40" height="40" fill="#f80"/>"##),
        Row("opacity where the fill was set", ##"""
            <g fill="#f80" fill-opacity="0.5"><rect width="40" height="40" fill-opacity="0.5"/></g>
            """##, ##"<rect width="40" height="40" fill="#f80" fill-opacity="0.5"/>"##),
        Row("nested opacity", ##"<g opacity="0.5"><rect width="40" height="40" fill="#f80" opacity="0.5"/></g>"##,
            ##"<g opacity="0.5"><rect width="40" height="40" fill="#f80" fill-opacity="0.25"/></g>"##),
        Row("use over its target", ##"<defs><rect id="a" width="40" height="40" fill="#f00"/></defs><use href="#a" fill="#f80"/>"##,
            ##"<rect width="40" height="40" fill="#f80"/>"##),
        Row("use of an earlier use", ##"""
            <rect id="a" width="40" height="40"/><use id="b" href="#a" fill="#f80"/><use href="#b" fill="#fff"/>
            """##, ##"<rect width="40" height="40"/><rect width="40" height="40" fill="#f80"/>"##),
        Row("definition used by its exact id, the last one", ##"""
            <rect id="A" width="60" height="60" fill="#fff"/><defs><rect id="a" width="20" height="20"/><rect id="a" width="40" height="40"/></defs>
            <use href="#a"/>
            """##, ##"<rect width="60" height="60" fill="#fff"/><rect width="40" height="40"/>"##),
        Row("element used by its id in any case, the first one", ##"""
            <g><rect id="a" width="20" height="20"/></g><rect id="A" width="40" height="40"/><use href="#a" fill="#f80"/>
            """##, ##"<rect width="40" height="40" fill="#f80"/>"##),
        Row("use of an element inside a definition", ##"""
            <defs><g><rect id="a" width="60" height="60"/></g></defs><use href="#a"/><rect width="40" height="40"/>
            """##, ##"<rect width="40" height="40"/>"##),
        Row("sheet after an element", ##"<rect class="a" width="40" height="40"/><style>.a{fill:#fff}</style>"##,
            ##"<rect width="40" height="40"/>"##),
        Row("sheet for a use", ##"""
            <defs><rect id="a" width="40" height="40" fill="#f00"/></defs><use href="#a"/><style>rect{fill:#f80}</style>
            """##, ##"<rect width="40" height="40" fill="#f80"/>"##),
        Row("each part of a selector", ##"<style>g .a{fill:#f80}</style><g><rect width="40" height="40"/></g>"##,
            ##"<rect width="40" height="40" fill="#f80"/>"##),
        Row("empty declaration", ##"<style>rect{fill:#f80;;stroke:#fff}</style><rect width="40" height="40"/>"##,
            ##"<rect width="40" height="40" fill="#f80"/>"##),
        Row("variables", ##"""
            <style>:root{--a:#f80}</style><rect width="40" height="40" fill="var(--b, #fff)"/><rect width="20" height="20" fill="var(--a)"/>
            """##, ##"<rect width="40" height="40" fill="#fff"/><rect width="20" height="20" fill="#f80"/>"##),
        Row("attributes of <defs>", ##"""
            <defs fill="#fff"><mask id="m"><rect width="40" height="40"/></mask></defs><rect width="60" height="60" mask="url(#m)"/>
            """##, ##"<rect width="9" height="9" fill="#fff" opacity="0"/>"##),
        Row("mask on a group", ##"""
            <mask id="m" maskUnits="userSpaceOnUse" x="0" y="0" width="64" height="64"><rect width="40" height="64" fill="#888"/></mask>
            <g mask="url(#m)"><rect width="50" height="50" fill="#f80"/><rect x="20" y="20" width="40" height="40"/></g>
            """##, ##"""
            <mask id="m" maskUnits="userSpaceOnUse" x="0" y="0" width="64" height="64"><rect width="40" height="64" fill="#888"/></mask>
            <rect width="50" height="50" fill="#f80" mask="url(#m)"/><rect x="20" y="20" width="40" height="40" mask="url(#m)"/>
            """##),
        Row("definition in a group", ##"""
            <g fill="#fff"><defs><mask id="m"><rect width="20" height="40"/></mask></defs></g>
            <rect width="40" height="40" mask="url(#m)"/>
            """##, ##"""
            <mask id="m"><rect width="20" height="40" fill="#fff"/></mask><rect width="40" height="40" mask="url(#m)"/>
            """##),
        Row("stop beyond the end", ##"""
            <linearGradient id="g"><stop/><stop offset="1.5" stop-color="#fff"/></linearGradient>
            <rect width="40" height="40" fill="#f80"/><rect width="60" height="60" fill="url(#g)"/>
            """##, ##"<rect width="40" height="40" fill="#f80"/>"##),
        Row("stop at zero after another", ##"""
            <linearGradient id="g"><stop offset="0.5"/><stop stop-color="#fff"/><stop offset="1" stop-color="#f80"/></linearGradient>
            <rect width="40" height="40" fill="url(#g)"/>
            """##, ##"""
            <linearGradient id="g"><stop offset="0.5"/><stop offset="0.5" stop-color="#fff"/><stop offset="1" stop-color="#f80"/></linearGradient>
            <rect width="40" height="40" fill="url(#g)"/>
            """##),
        Row("stops of a gradient that has its own", ##"""
            <linearGradient id="a" x2="0" y2="1"><stop offset="0.5" stop-color="#fff"/></linearGradient>
            <linearGradient id="g" href="#a"><stop/><stop offset="1" stop-color="#f80"/></linearGradient>
            <rect width="40" height="40" fill="url(#g)"/>
            """##, ##"""
            <linearGradient id="g" x2="0" y2="1"><stop/><stop offset="0.5" stop-color="#fff"/><stop offset="1" stop-color="#f80"/></linearGradient>
            <rect width="40" height="40" fill="url(#g)"/>
            """##),
        // The middle one hasn't got the stops yet when the last one needs them.
        Row("chain of gradients", ##"""
            <linearGradient id="a"><stop/></linearGradient><linearGradient id="b" href="#a"/><linearGradient id="g" href="#b"/>
            <rect width="40" height="40" fill="url(#g)"/><rect width="20" height="20" fill="url(#b)"/>
            """##, ##"<linearGradient id="g"><stop/></linearGradient><rect width="20" height="20" fill="url(#g)"/>"##),
        Row("percent in user space", ##"""
            <linearGradient id="g" gradientUnits="userSpaceOnUse" x1="800%" x2="3200%">
            <stop/><stop offset="1" stop-color="#fff"/></linearGradient><rect width="40" height="40" fill="url(#g)"/>
            """##, ##"""
            <linearGradient id="g" gradientUnits="userSpaceOnUse" x1="8" x2="32">
            <stop/><stop offset="1" stop-color="#fff"/></linearGradient><rect width="40" height="40" fill="url(#g)"/>
            """##),
        // The box counts control points, and for a stroke its own outline.
        Row("gradient in a curve", ##"""
            <linearGradient id="g" x2="0" y2="1"><stop/><stop offset="1" stop-color="#fff"/></linearGradient>
            <path d="M8 32C8 0 56 0 56 32Z" fill="url(#g)"/>
            """##, ##"""
            <linearGradient id="g" gradientUnits="userSpaceOnUse" x1="8" x2="8" y2="32">
            <stop/><stop offset="1" stop-color="#fff"/></linearGradient><path d="M8 32C8 0 56 0 56 32Z" fill="url(#g)"/>
            """##),
        Row("gradient along a line", ##"""
            <linearGradient id="g" x2="0" y2="1"><stop/><stop offset="1" stop-color="#fff"/></linearGradient>
            <path d="M8 32H56" stroke="url(#g)" stroke-width="16"/>
            """##, ##"""
            <linearGradient id="g" gradientUnits="userSpaceOnUse" x1="8" y1="24" x2="8" y2="40">
            <stop/><stop offset="1" stop-color="#fff"/></linearGradient><path d="M8 24H56V40H8Z" fill="url(#g)"/>
            """##),
    ])
    func rules(_ row: Row) throws {
        #expect(try Self.difference(Self.draw(row.body), Self.draw(row.other)) < 0.001)
    }

    @Test("The size of a document comes from its root", arguments: [
        (#"width="48" height="32" viewBox="0 0 96 64""#, SIMD2(48, 32)),
        (#"viewBox="0 0 24 12" stroke-width="2""#, SIMD2(24, 12)),
        (#"viewBox="0 0 24 12" width="0.5" height="20""#, SIMD2(24, 20)),
        (#"viewBox="0 0 24 12" width="48""#, SIMD2(48, 12)),
        (#"viewBox="0 0 24 12" width="50%" height="0.5in""#, SIMD2(12, 36)),
        (#"viewBox="0 0 24 12" style="width:30px;height:auto""#, SIMD2(30, 12)),
        ("", SIMD2(1024, 1024)),
    ] as [(String, SIMD2<Float>)])
    func canvas(_ root: String, size: SIMD2<Float>) {
        #expect(SVGPaints.layer(Self.svg(#"<rect width="7" height="9"/>"#, root: root)).size == size)
    }

    @Test("Glass and fills get their shape from a white copy without the root's attributes", arguments: [
        Row("no fill", #"<rect width="40" height="40" fill="none"/>"#, #"<rect width="40" height="40"/>"#),
        Row("its own opacity", #"<rect width="40" height="40" opacity="0" fill-opacity="0.5"/>"#, #"<rect width="40" height="40"/>"#),
        Row("the opacity of a group", #"<g opacity="0.5"><rect width="40" height="40"/></g>"#, #"<rect width="40" height="40"/>"#),
        Row("a hidden group", #"<g opacity="0"><rect width="40" height="40"/></g>"#, #"<rect width="40" height="40" opacity="0"/>"#),
        Row("the fill opacity of a group", #"<g fill-opacity="0.5"><rect width="40" height="40"/></g>"#,
            #"<rect width="40" height="40" fill="black" fill-opacity="0.5"/>"#),
        Row("a translucent stroke", ##"<circle cx="32" cy="32" r="16" fill="none" stroke="#f80" stroke-opacity="0.1" stroke-width="8"/>"##,
            ##"<circle cx="32" cy="32" r="16" stroke="#fff" stroke-width="8"/>"##),
        Row("the root", #"<circle cx="32" cy="32" r="16"/>"#, #"<circle cx="32" cy="32" r="16"/>"#),
    ])
    func shape(_ row: Row) throws {
        let root = #"width="64" height="64" viewBox="0 0 64 64" stroke="red" stroke-width="8" fill-opacity="0.5" opacity="0.5""#
        let shape = try #require(SVGPaints.layer(Self.svg(row.body, root: root)).shape).bitmap(origin: .zero, side: 64)
        let other = try Self.draw(row.other)
        #expect(zip(shape.a, other.a).allSatisfy { abs($0 - $1) < 0.001 })
    }

    @Test("Glyphs take up a pixel more on every side, whatever the view box",
          .enabled(if: IconText.outline("A", origin: .zero, size: 10, newRoman: false) != nil), arguments: [Float(16), 1024, 4096])
    func glyphs(_ side: Float) throws {
        func frame(_ drawing: Drawing) throws -> SIMD4<Float> {
            guard case .shape(let shape)? = drawing.elements.first else { throw C.IconComposerError.corruptJSON }
            return shape.frame
        }
        let body = #"<text x="\#(side / 4)" y="\#(side / 2)" font-size="\#(side / 4)">A</text>"#
        let drawing = try #require(SVGPaints.layer(Self.svg(body, root: #"width="1024" height="1024" viewBox="0 0 \#(side) \#(side)""#)).drawing)
        let margin = try (frame(drawing) - frame(drawing.fitted(to: (1024, 1024)))) * (1024 / side)
        // They also grow by 0.3 pixels at most, and twice that in height.
        #expect(abs(margin.x - 1.3) < 0.01 && abs(margin.y - 1.6) < 0.01, "\(margin)")
    }

    // MARK: - Glass

    private static func render(_ layers: [(body: String, glass: Bool)], group: [String: Any] = [:]) throws -> (Int, Int) -> [Int] {
        var images: [String: C.LoadedImage] = [:]
        var items: [[String: Any]] = []
        for (i, layer) in layers.enumerated() {
            images["\(i).svg"] = try C.loadSVG(svg(layer.body, root: #"viewBox="0 0 1024 1024""#))
            items.append(["name": "\(i)", "image-name": "\(i).svg", "glass": layer.glass])
        }
        let plain: [String: Any] = ["layers": items, "shadow": ["kind": "none", "opacity": 0], "translucency": ["enabled": false]]
        let model = try C.parseModel(["fill": ["solid": FlatIconTests.p3Blue], "groups": [plain.merging(group) { $1 }]])
        let bgra = C.render(model: model, images: images, appearance: nil)
        return { x, y in let i = (y * 1024 + x) * 4; return [Int(bgra[i + 2]), Int(bgra[i + 1]), Int(bgra[i])] }
    }

    @Test("A layer on another has glass edges of its own, unless the group is lit as one")
    func lighting() throws {
        let layers = [##"<rect x="200" y="200" width="600" height="600" fill="#888"/>"##, ##"<circle cx="500" cy="500" r="100" fill="#888"/>"##]
            .map { ($0, true) }
        for (lighting, hasEdge) in [("individual", true), ("combined", false)] {
            let pixel = try Self.render(layers.reversed(), group: ["lighting": lighting])
            #expect(!FlatIconTests.near(pixel(500, 210), pixel(500, 500), within: 8))
            #expect(FlatIconTests.near(pixel(500, 410), pixel(500, 500), within: 8) == !hasEdge, "\(lighting)")
        }
    }

    @Test("A layer without glass doesn't change the translucency of the others")
    func translucency() throws {
        let square = (##"<rect x="200" y="400" width="600" height="400" fill="#fff"/>"##, true), dot = (#"<rect y="20" width="9" height="9"/>"#, false)
        let group: [String: Any] = ["translucency": ["enabled": true, "value": 0.5]]
        let alone = try Self.render([square], group: group), both = try Self.render([dot, square], group: group)
        #expect(alone(500, 420) != alone(500, 780))
        for y in [420, 600, 780] { #expect(alone(500, y) == both(500, y)) }
    }

    @Test("Glass on a translucent circle beside another shape")
    func circleAndSquare() throws {
        let pixel = try Self.render([(##"<circle cx="300" cy="500" r="200" fill="#fff" fill-opacity="0.5"/><rect x="600" y="300" width="300" height="400" fill="#fff"/>"##, true)])
        #expect(pixel(300, 500)[0] > 100 && pixel(300, 500)[0] < 230)
        #expect(pixel(700, 500)[0] > 240)
        #expect(pixel(550, 500)[0] < 20)
    }

    // MARK: - Layers

    private static let canvas = (1024, 1024)

    private static func layer(_ body: String, side: Int = 1024, isFill: Bool = false) throws -> Drawing {
        let data = svg(body, root: #"width="1024" height="1024" viewBox="0 0 \#(side) \#(side)""#)
        return try #require(SVGPaints.layer(data).drawing).fitted(to: canvas, isFill: isFill)
    }

    // Seen in the iOS 27.2 simulator, where Apple's renderer draws a shape with
    // the paint of the layer. Rounding alone moves it past the box of its paint.
    @Test("A filled shape is a mask where the paint doesn't hold it", arguments: [
        (#"<rect x="206.43" y="66.382" width="46.057" height="425.236"/>"#, 1024, false),
        (#"<rect x="109.491" y="186.057" width="210.179" height="317.803"/>"#, 1024, true),
        (#"<rect x="13.9883" y="5.4161" width="6.4752" height="3.7529"/>"#, 24, false),
        (#"<rect x="8.7898" y="5.8611" width="6.9564" height="4.3968"/>"#, 24, true),
        (#"<circle cx="7.4225" cy="11.3889" r="6.731"/>"#, 24, false),
        (#"<circle cx="6.6768" cy="8.7397" r="5.5804"/>"#, 24, true),
        (#"<ellipse cx="11.2623" cy="3.6644" rx="6.1225" ry="2.7302"/>"#, 24, false),
        (#"<ellipse cx="8.3601" cy="3.6527" rx="4.3028" ry="2.7573"/>"#, 24, true),
    ])
    func paint(_ body: String, side: Int, isMask: Bool) throws {
        let shape = try Self.layer(body, side: side, isFill: true)
        let area = try #require(shape.extent(size: Self.canvas, origin: (0, 0)))
        let corner = SIMD2(Int(area.x), Int(area.y))
        #expect(shape.settled(size: Self.canvas, origin: (0, 0), shift: 0 &- corner).isCut == isMask)
    }

    // A pixel at an edge is compared with the other one of its pair.
    @Test("Pixels and noise count from the corner of what a group's layers share")
    func page() throws {
        func isSame(_ drawing: Drawing, _ left: Float, _ right: Float) -> Bool {
            func draw(_ x: Float) -> GlassRender.Image {
                var none: [Float]?
                return drawing.draw(size: Self.canvas, origin: (0, 0), tinted: false, silhouette: &none, page: SIMD4(x, 10, 900, 900))
            }
            let a = draw(left), b = draw(right)
            return a.r == b.r && a.a == b.a
        }
        let circle = try Self.layer(#"<circle cx="200.3" cy="200.3" r="50"/>"#)
        #expect(isSame(circle, 0, 64) && !isSame(circle, 0, 33))
        let gradient = try Self.layer(##"""
            <linearGradient id="g"><stop stop-color="#444"/><stop offset="1" stop-color="#fff"/></linearGradient>
            <rect x="96" y="96" width="64" height="64" fill="url(#g)"/>
            """##)
        #expect(isSame(gradient, 0, 64) && !isSame(gradient, 0, 34))
    }

    /// Gray, darkened by the shadows of black layers.
    private static func shade(_ bodies: [String], size: (Int, Int) = canvas, origin: (Int, Int) = (0, 0)) throws -> (Int, Int) -> Float {
        var shadow = try #require(IconShadow(colored: false, opacity: 1))
        for body in bodies {
            let drawing = try layer(body), area = try #require(drawing.extent(size: size, origin: origin))
            shadow.add(drawing, placed: GlassRender.Image(count: 0), size: size, origin: origin, extent: area, fill: nil, mode: 0, opacity: 1)
        }
        var image = GlassRender.Image(fill: 0.5, 0.5, 0.5, 1)
        shadow.draw(on: &image)
        return { x, y in (0.5 - image.r[y * 1024 + x]) / 0.1 }
    }

    @Test("Every layer's shadow is blurred on its own")
    func shadows() throws {
        let square = #"<rect x="300" y="300" width="400" height="400"/>"#
        let one = try Self.shade([square]), two = try Self.shade([square, square])
        // The middle of the edge, 16 pixels to the right and down.
        for (x, y, value) in [(500, 500, Float(1)), (716, 500, 0.5), (500, 716, 0.5), (900, 500, 0)] {
            #expect(abs(one(x, y) - value) < 0.02)
            #expect(abs(two(x, y) - (1 - (1 - value) * (1 - value))) < 0.02)
        }
    }

    @Test("A shape has no shadow beyond its layer")
    func shadowOfLayer() throws {
        let shade = try Self.shade([#"<rect x="-300" y="200" width="700" height="600"/>"#], size: (512, 512), origin: (256, 256))
        #expect(shade(180, 512) == 0)
        #expect(abs(shade(272, 512) - 0.5) < 0.05)
        #expect(shade(360, 512) > 0.95)
    }

    @Test("Behind glass at the edge of the canvas, the blur takes in the background around it")
    func border() {
        var image = GlassRender.Image(fill: 0, 0, 0, 1), distances = IconDistance.Cache()
        let field = distances.field([Float](repeating: 1, count: GlassRender.count))
        IconBackdrop(radius: 64, low: .zero, high: SIMD2(1024, 1024)).apply(to: &image, field: field) { _ in { _ in .one } }
        for (x, y, value) in [(512, 512, Float(0)), (0, 512, 0.5), (512, 1023, 0.5), (0, 0, 0.75)] {
            #expect(abs(image.r[y * 1024 + x] - value) < 0.02)
        }
    }

    @Test("A flat ellipse ends where its box does")
    func flatEllipse() throws {
        let image = try Self.draw(#"<ellipse cx="32" cy="32.3" rx="20" ry="2"/>"#)
        // The box is 2.1 pixels high on both sides, the middle of the last row is 2.2 away.
        #expect((29..<36).map { image.a[$0 * 64 + 32] > 0 } == [false, true, true, true, true, false, false])
        #expect(image.a[30 * 64 + 32] < 1)
    }

    // MARK: - Limits

    @Test("Layers of any size and place compile", arguments: [
        ["scale": 10_000, "translation-in-points": [0, 0]], ["scale": 1e30, "translation-in-points": [-1e30, 1e300]],
        ["scale": 1e-30, "translation-in-points": [1e9, 0]],
    ] as [[String: any Sendable]])
    func places(_ position: [String: any Sendable]) throws {
        let images = ["a.svg": try C.loadSVG(Self.svg(#"<circle cx="32" cy="32" r="20"/>"#)), "b.png": C.LoadedImage(width: 1, height: 1, pixels: [C.Pixel(r: 9, g: 9, b: 9, a: 255)])]
        let model = try C.parseModel(["fill": ["solid": FlatIconTests.p3Blue], "groups": [
            ["layers": [["image-name": "a.svg", "position": position], ["image-name": "b.png", "position": position]]],
        ]])
        #expect(C.render(model: model, images: images, appearance: nil).count == 1024 * 1024 * 4)
    }

    @Test("Coordinates of any size compile", arguments: [
        ##"<path d="M100 600 L1e19 600 L200 100 Z"/>"##,
        ##"<circle cx="500" cy="500" r="300" stroke="#fff" stroke-width="1e20"/>"##,
        ##"<path d="M-1e38 -1e38 L1e38 600 L1e30 1e38 L3e38 -3e38 Z" stroke="#fff" stroke-width="1e38"/>"##,
        ##"<path d="M100 600 C1e19 600 -1e30 1e38 200 100 Z"/>"##,
        ##"<rect x="-1e30" y="-1e19" width="1e39" height="1e38" stroke="#fff" stroke-width="1e19"/>"##,
        ##"""
        <mask id="m"><path d="M-1e30 0 C1e38 1e38 1e19 -1e19 900 900" fill="#fff"/></mask>
        <rect width="900" height="900" mask="url(#m)"/>
        """##,
    ])
    func extremes(_ body: String) throws {
        let image = try C.loadSVG(Self.svg(body, root: #"width="1024" height="1024" viewBox="0 0 1024 1024""#))
        let model = try C.parseModel(["fill": ["solid": FlatIconTests.p3Blue], "groups": [
            ["layers": [["name": "shape", "image-name": "shape.svg"]], "translucency": ["enabled": true, "value": 0.5]],
        ]])
        #expect(C.render(model: model, images: ["shape.svg": image], appearance: nil).count == 1024 * 1024 * 4)
    }

    private static func nested(_ depth: Int) -> Data {
        svg(String(repeating: "<g>", count: depth) + #"<rect width="64" height="64"/>"# + String(repeating: "</g>", count: depth))
    }

    @Test("Elements nested too deeply are an error, as in librsvg", arguments: [256, 5000, 100_000])
    func tooDeep(_ depth: Int) {
        #expect(throws: (any Error).self) { try C.loadSVG(Self.nested(depth)) }
    }

    @Test("Elements nested less deeply are drawn", arguments: [10, 200])
    func nesting(_ depth: Int) throws {
        #expect(try C.loadSVG(Self.nested(depth)).pixels.allSatisfy { $0.a == 255 })
    }

    // MARK: - Strokes

    @Test("RenderBox strokes only some boxes as boxes", arguments: [
        (#"<rect x="8" y="8" width="40" height="40" stroke="red"/>"#, true),
        // CoreSVG scales a square to the size of a <rect>.
        (#"<rect x="8" y="8" width="40" height="41" stroke="red"/>"#, false),
        (#"<rect x="8" y="8" width="40" height="40" stroke="red" stroke-width="4" stroke-linejoin="round"/>"#, false),
        (#"<path d="M8 8H48V20H8Z" stroke="red"/>"#, true),
        (#"<path d="M8 8H48V20H8V8Z" stroke="red"/>"#, true),
        (#"<path d="M8 8H48V20H8V20Z" stroke="red"/>"#, false),
        (#"<path d="M8 8H48V20H8" stroke="red"/>"#, false),
        (#"<path d="M8 8L48 9V20H8Z" stroke="red"/>"#, false),
    ])
    func boxes(_ body: String, isBox: Bool) throws {
        let outline = try #require(Self.shapes(body).last)
        #expect((outline.stroke == nil) == isBox)
    }

    @Test("Joins and ends are inherited and drawn", arguments: [
        ("miter", "butt", [1, 1, 0, 0]), ("round", "round", [0, 1, 1, 0]), ("bevel", "square", [0, 0, 1, 1]),
    ] as [(String, String, [Float])])
    func joins(join: String, cap: String, expected: [Float]) throws {
        func draw(_ path: String) throws -> GlassRender.Image {
            try Self.draw(#"""
                <g stroke-width="8" stroke-linejoin="\#(join)" stroke-linecap="\#(cap)"><path d="\#(path)" fill="none" stroke="red"/></g>
                """#)
        }
        let corner = try draw("M10 54L32 20L54 54").a, line = try draw("M20 32H44").a
        // The corner reaches up to 12.6, 16 or 17.8, the line to 20 or 16.
        let actual = [corner[15 * 64 + 32], corner[16 * 64 + 32], line[29 * 64 + 18], line[28 * 64 + 16]]
        #expect(zip(actual, expected).allSatisfy { abs($0 - $1) < 0.01 }, "\(actual)")
    }

    @Test("A line thinner than a pixel is a pixel wide with its width as the opacity")
    func thinLine() throws {
        let image = try Self.draw(#"<path d="M8 32.25H56" stroke="red" stroke-width="0.5"/>"#)
        let column = (30..<34).map { image.a[$0 * 64 + 32] }
        #expect(zip(column, [0, 0.125, 0.375, 0]).allSatisfy { abs($0 - $1) < 0.002 }, "\(column)")
    }

    // MARK: - Masks

    @Test("The scan converter covers a pixel once, whatever the direction")
    func bitmap() {
        var bitmap = IconBitmap()
        func add(_ points: [SIMD2<Double>]) {
            bitmap.move(points[0])
            points.dropFirst().forEach { bitmap.line($0) }
            bitmap.close()
        }
        // Two triangles in one place, a box with a hole and two halves of a pixel.
        for _ in 0..<2 { add([[0, 0], [3, 0], [0, 3]]) }
        add([[4, 0], [8, 0], [8, 4], [4, 4]])
        add([[5, 1], [5, 3], [7, 3], [7, 1]])
        add([[0, 4.5], [2, 4.5], [2, 5], [0, 5]])
        add([[0.25, 4.5], [0.25, 5], [2, 5], [2, 4.5]])
        let half = Float(0.5), values = bitmap.coverage(width: 8, height: 5)
        let expected: [Float] = [
            1, 1, half, 0, 1, 1, 1, 1,
            1, half, 0, 0, 1, 0, 0, 1,
            half, 0, 0, 0, 1, 0, 0, 1,
            0, 0, 0, 0, 1, 1, 1, 1,
            0.125, 0, 0, 0, 0, 0, 0, 0,
        ]
        #expect(zip(values, expected).allSatisfy { abs($0 - $1) <= 1 / Float(255) }, "\(values)")
    }

    @Test("A mask takes the luminance under D50, within its region")
    func mask() throws {
        func row(_ color: String) throws -> [Float] {
            let image = try Self.draw(#"""
                <mask id="m"><rect width="64" height="64" fill="\#(color)"/></mask>
                <rect x="20" y="20" width="20" height="20" stroke="red" stroke-width="8" mask="url(#m)"/>
                """#)
            return (16..<20).map { image.a[30 * 64 + $0] }
        }
        // The region is the box without the stroke and 10% on each side.
        for (color, value) in [("white", Float(1)), ("gray", 128 / 255), ("red", 130 / 255)] {
            let actual = try row(color)
            #expect(zip(actual, [0, 0, value, value]).allSatisfy { abs($0 - $1) < 0.001 }, "\(actual)")
        }
    }

    @Test("A mask has one pixel per unit")
    func softMask() throws {
        let body = ##"""
            <mask id="m" maskUnits="userSpaceOnUse" x="0" y="0" width="8" height="8"><rect width="4" height="8" fill="#fff"/></mask>
            <rect width="8" height="8" mask="url(#m)"/>
            """##
        let drawing = try #require(SVGPaints.layer(Self.svg(body, root: #"viewBox="0 0 8 8""#)).drawing)
        var silhouette: [Float]?
        let image = drawing.draw(size: (64, 64), origin: (0, 0), tinted: false, silhouette: &silhouette, side: 64)
        let edge = (27..<37).map { image.a[32 * 64 + $0] }
        let expected = (27..<37).map { min(max((36 - Float($0) - 0.5) / 8, 0), 1) }
        #expect(zip(edge, expected).allSatisfy { abs($0 - $1) < 0.005 }, "\(edge)")
    }
}
