import Foundation
import Testing
@testable import AssetKit

/// actool 27.2 behaviours found compiling Signal's and Element X's catalogs (x86Sim corpus), each checked against
/// Apple's actool on a Mac.
@Suite("actool 27.2 parity")
struct ActoolParityTests {
    /// A catalog in a temporary directory: `assets` maps "<path>/<name>.<type>" to its Contents.json; PNG
    /// entries named in it ("r.png") get a 4x4 image.
    static func catalog(_ assets: [String: String]) throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("parity-\(UUID().uuidString).xcassets")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(#"{"info":{"author":"xcode","version":1}}"#.utf8).write(to: root.appendingPathComponent("Contents.json"))
        let png = try StubSVGRasterizer().rasterize(svgData: Data(), pixelWidth: 4, pixelHeight: 4)
        for (path, json) in assets {
            let dir = root.appendingPathComponent(path)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(json.utf8).write(to: dir.appendingPathComponent("Contents.json"))
            if json.contains("r.png") { try png.write(to: dir.appendingPathComponent("r.png")) }
        }
        return root
    }

    static func compile(_ assets: [String: String]) async throws -> CARReader {
        let root = try catalog(assets)
        defer { try? FileManager.default.removeItem(at: root) }
        let result = try await XCAssetCompiler(deploymentTarget: "17.0", svgRasterizer: StubSVGRasterizer())
            .compile(catalog: root)
        return try CARReader(result.carData)
    }

    static func color(_ red: String, _ appearances: String = "") -> String {
        """
        {"idiom":"universal",\(appearances)"color":{"color-space":"srgb","components":{"red":"\(red)","green":"0","blue":"0","alpha":"1"}}}
        """
    }

    static func image(_ extra: String = "", properties: String = "") -> String {
        #"{"images":[{"filename":"r.png","idiom":"universal","scale":"1x"\#(extra)}],"info":{"author":"xcode","version":1}\#(properties)}"#
    }

    @Test("More facets than a BOM page holds: every name still resolves (Signal: 759 names)")
    func pagedFacets() async throws {
        var assets: [String: String] = [:]
        for i in 0..<600 {
            assets["c\(i).colorset"] = #"{"colors":[\#(Self.color("0.5"))],"info":{"author":"xcode","version":1}}"#
        }
        let car = try await Self.compile(assets)
        #expect(try car.facets.count == 600)
        // every rendition's identifier names a facet
        #expect(try car.renditionKeys.allSatisfy { !$0.hasPrefix("|") })
    }

    @Test("Names whose CRC16 clash get distinct identifiers")
    func uniqueIdentifiers() async throws {
        var seen: [UInt32: String] = [:]
        var pair: (String, String)?
        for i in 0..<100_000 where pair == nil {
            let name = "n\(i)"
            let crc = FacetKeys.nameHash(name) & 0xFFFF
            if let other = seen[crc] { pair = (other, name) } else { seen[crc] = name }
        }
        let (a, b) = try #require(pair)
        let car = try await Self.compile([
            "\(a).imageset": Self.image(),
            "\(b).colorset": #"{"colors":[\#(Self.color("0.5"))],"info":{"author":"xcode","version":1}}"#,
        ])
        let facets = try car.facets
        #expect(facets[a]?[17] != facets[b]?[17])
        #expect(try car.csiSizes(named: a).count == 1)
    }

    @Test("language-direction keys the direction; one direction alone is flippable (CSI 0x40)")
    func languageDirection() async throws {
        let car = try await Self.compile([
            "ltr.imageset": Self.image(#","language-direction":"left-to-right""#),
            "both.imageset": #"{"images":[{"filename":"r.png","idiom":"universal","scale":"1x","language-direction":"left-to-right"},{"filename":"r.png","idiom":"universal","scale":"2x","language-direction":"right-to-left"}],"info":{"author":"xcode","version":1}}"#,
        ])
        #expect(try car.keyFormat.contains(4))
        #expect(try car.renditionKeys.contains { $0.hasPrefix("ltr|") && $0.contains("Direction=5") })
        #expect(try car.renditionKeys.contains { $0.hasPrefix("both|") && $0.contains("Direction=4") })
        #expect(try car.csiFlags(named: "ltr").allSatisfy { $0 & 0x40 != 0 })
        #expect(try car.csiFlags(named: "both").allSatisfy { $0 & 0x40 == 0 })
    }

    @Test("template-rendering-intent of a PNG: template 0x8, original 0, automatic 0x10")
    func pngIntent() async throws {
        let car = try await Self.compile([
            "t.imageset": Self.image(properties: #","properties":{"template-rendering-intent":"template"}"#),
            "o.imageset": Self.image(properties: #","properties":{"template-rendering-intent":"original"}"#),
            "a.imageset": Self.image(),
        ])
        #expect(try car.csiFlags(named: "t") == [0x8])
        #expect(try car.csiFlags(named: "o") == [0x0])
        #expect(try car.csiFlags(named: "a") == [0x10])
    }

    @Test("light / high-contrast appearances key as actool's (Element X's colors)")
    func contrastAppearances() async throws {
        let lum = { (v: String) in #"{"appearance":"luminosity","value":"\#(v)"}"# }
        let high = #"{"appearance":"contrast","value":"high"}"#
        let colors = [
            Self.color("0.1"), Self.color("0.2", #""appearances":[\#(lum("light"))],"#),
            Self.color("0.3", #""appearances":[\#(lum("dark"))],"#), Self.color("0.4", #""appearances":[\#(high)],"#),
            Self.color("0.5", #""appearances":[\#(lum("light")),\#(high)],"#),
            Self.color("0.6", #""appearances":[\#(lum("dark")),\#(high)],"#),
        ]
        let car = try await Self.compile(["c.colorset": #"{"colors":[\#(colors.joined(separator: ","))],"info":{"author":"xcode","version":1}}"#])
        #expect(try car.appearances == [
            "UIAppearanceAny": 0, "UIAppearanceDark": 1, "UIAppearanceHighContrastAny": 2,
            "UIAppearanceHighContrastDark": 3, "UIAppearanceLight": 4, "UIAppearanceHighContrastLight": 5,
        ])
        let tokens = try car.renditionKeys.map { $0.split(separator: ",").first { $0.contains("Appearance=") } ?? "" }
        #expect(Set(tokens).count == 6)
    }

    @Test("Icon Composer: gray colors, gradient orientation, group names")
    func iconComposerModel() throws {
        let gray = IconComposerCompiler.parseColor("gray:0.31820,1.00000")
        #expect(gray == IconComposerCompiler.IconColor(colorSpaceID: 2, components: [0.318, 1]))
        let fill = IconComposerCompiler.resolveFill([["value": [
            "linear-gradient": ["srgb:1,0,0,1", "gray:0.5,1"],
            "orientation": ["start": ["x": 0.5, "y": 0], "stop": ["x": 0.5057908442982456, "y": 1]],
        ] as [String: Any]]], appearance: nil)
        guard case .gradient(_, let bottom, let axis)? = fill else { Issue.record("no gradient"); return }
        #expect(bottom.colorSpaceID == 2)
        #expect(abs(axis.stop.x - 0.50579) < 1e-4)
        let model = try IconComposerCompiler.parseModel(["groups": [["name": "Background", "layers": [["image-name": "a.svg"]]]]])
        #expect(model.groups.first?.name == "Background")
    }
}
