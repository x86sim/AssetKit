import Foundation
import Testing
@testable import AssetKit

/// Background and dark-layer fill rules of Icon Composer icons, from
/// actool 27.0 oracles (the same for macosx and iphoneos).
@Suite("Icon Composer fills")
struct IconComposerFillTests {
    typealias C = IconComposerCompiler

    static func model(fill: Any?, layerFill: Any? = nil) throws -> C.IconModel {
        var layer: [String: Any] = ["image-name": "ring.svg", "name": "ring"]
        if let layerFill { layer["fill"] = layerFill }
        var json: [String: Any] = ["groups": [["layers": [layer]]]]
        if let fill { json["fill"] = fill }
        return try C.parseModel(json)
    }

    static let red = C.IconColor(colorSpaceID: 3, components: [0.9, 0.1, 0.1, 1])
    static let halfRed = C.IconColor(colorSpaceID: 3, components: [0.9, 0.1, 0.1, 0.5])
    static var ringGradient: [String: Any] { ["linear-gradient": [
        "display-p3:1.00000,1.00000,1.00000,1.00000", "display-p3:0.80000,0.90000,1.00000,1.00000"]] }

    @Test("No fill: white in light, system-dark in dark, white on dark layers")
    func noFill() throws {
        let m = try Self.model(fill: nil)
        #expect(C.backgroundFill(m, appearance: nil) == .solid(C.white))
        #expect(C.backgroundFill(m, appearance: .tinted) == .solid(C.white))
        #expect(C.backgroundFill(m, appearance: .dark) == C.presetFill("system-dark"))
        #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: true) == .solid(C.white))
        #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: false) == nil)
    }

    @Test("automatic is system-light; dark layers take system-light")
    func automatic() throws {
        let m = try Self.model(fill: "automatic")
        #expect(C.backgroundFill(m, appearance: nil) == C.presetFill("system-light"))
        #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: true) == C.presetFill("system-light"))
    }

    @Test("A clear fill stays clear in dark; layers keep their own fill")
    func clearFill() throws {
        let clear = C.IconColor(colorSpaceID: 3, components: [0, 0, 0, 0])
        let m = try Self.model(fill: ["solid": "display-p3:0.00000,0.00000,0.00000,0.00000"], layerFill: Self.ringGradient)
        #expect(C.backgroundFill(m, appearance: .dark) == .solid(clear))
        #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: true) == nil)
        #expect(C.resolveFill(m.groups[0].layers[0].fills, appearance: .dark) != nil)
        // The same as the only entry of fill-specializations (actool 27.3)
        let only = try Self.model(specializations: [["value": ["solid": "display-p3:0.00000,0.00000,0.00000,0.00000"]]])
        #expect(C.backgroundFill(only, appearance: .dark) == .solid(clear))
        #expect(C.automaticDarkFill(only, layer: only.groups[0].layers[0], lightShape: true) == nil)
    }

    @Test("A plain layer fill gives way in dark, with its own alpha")
    func plainLayerFill() throws {
        let half = ["solid": "display-p3:0.90000,0.10000,0.10000,0.50000"]
        let withFill = try Self.model(fill: half, layerFill: Self.ringGradient)
        #expect(C.resolveFill(withFill.groups[0].layers[0].fills, appearance: nil) != nil)
        #expect(C.automaticDarkFill(withFill, layer: withFill.groups[0].layers[0], lightShape: true) == .solid(Self.red))
        let without = try Self.model(fill: half)
        #expect(C.automaticDarkFill(without, layer: without.groups[0].layers[0], lightShape: true) == .solid(Self.halfRed))
    }

    // MARK: - A dark light background (actool 27.3, Xcode 27C47)

    /// A white circle on each background, compiled by actool 27.3: whether
    /// the dark layer takes the background's fill or stays as it is.
    @Test("A dark layer does not take a dark background", arguments: [
        ("display-p3:0.00000,0.00000,0.00000,1.00000", false),
        ("display-p3:0.19800,0.19800,0.19800,1.00000", false),
        ("display-p3:0.20000,0.20000,0.20000,1.00000", true),
        ("display-p3:0.39000,0.00000,0.00000,1.00000", false),
        ("display-p3:0.40000,0.00000,0.00000,1.00000", true),
        ("display-p3:0.00000,0.38000,0.00000,1.00000", false),
        ("display-p3:0.00000,0.40000,0.00000,1.00000", true),
        ("display-p3:0.00000,0.00000,0.38000,1.00000", false),
        ("display-p3:0.00000,0.00000,0.40000,1.00000", true),
        // Lightness is (max + min) / 2: the middle component doesn't count
        ("display-p3:0.38000,0.38000,0.00000,1.00000", false),
        ("display-p3:0.40000,0.40000,0.00000,1.00000", true),
        ("display-p3:0.28000,0.19000,0.10000,1.00000", false),
        ("display-p3:0.30000,0.20000,0.10000,1.00000", true),
        ("display-p3:0.30000,0.15000,0.00000,1.00000", false),
        ("display-p3:0.12500,0.25100,0.37600,1.00000", true),
        // On the boundary Double arithmetic decides: 0.29 + 0.11 < 0.4, 0.203 + 0.197 == 0.4
        ("display-p3:0.29000,0.20000,0.11000,1.00000", false),
        ("display-p3:0.35000,0.20000,0.05000,1.00000", false),
        ("display-p3:0.20300,0.20000,0.19700,1.00000", true),
        ("display-p3:0.23900,0.20000,0.16100,1.00000", true),
        // Alpha doesn't count
        ("display-p3:0.00000,0.00000,0.00000,0.50000", false),
        ("display-p3:0.19000,0.19000,0.19000,0.50000", false),
        ("display-p3:0.25000,0.25000,0.25000,0.50000", true),
        ("display-p3:1.00000,1.00000,1.00000,0.10000", true),
        // Other color spaces count by what they are in Display P3
        ("srgb:0.20000,0.20000,0.20000,1.00000", false),
        ("srgb:0.20001,0.20001,0.20001,1.00000", true),
        ("srgb:0.20200,0.20200,0.20200,1.00000", true),
        ("srgb:0.40500,0.00000,0.00000,1.00000", false),
        ("srgb:0.40600,0.00000,0.00000,1.00000", true),
        ("srgb:0.00000,0.33000,0.00000,1.00000", false),
        ("srgb:0.00000,0.34000,0.00000,1.00000", true),
        ("srgb:0.00000,0.00000,0.41600,1.00000", false),
        ("srgb:0.00000,0.00000,0.41811,1.00000", false),
        ("srgb:0.00000,0.00000,0.41812,1.00000", true),
        ("srgb:0.00000,0.00000,0.41816,1.00000", true),
        ("srgb:0.00000,0.00000,0.42000,1.00000", true),
        ("gray:0.20000,1.00000", false),
        ("gray:0.20200,1.00000", true),
        // The color as written decides, not the three decimals stored (0.2)
        ("display-p3:0.19950,0.19950,0.19950,1.00000", false),
        ("display-p3:0.19960,0.19960,0.19960,1.00000", false),
        ("display-p3:0.19990,0.19990,0.19990,1.00000", false),
        ("display-p3:0.19996,0.19996,0.19996,1.00000", false),
        ("display-p3:0.20004,0.20004,0.20004,1.00000", true),
    ])
    func darkBackground(color: String, taken: Bool) throws {
        let m = try Self.model(fill: ["solid": color])
        let light = C.backgroundFill(m, appearance: nil)
        #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: true) == (taken ? light : nil))
    }

    @Test("A dark layer does not take a dark automatic gradient", arguments: [
        ("display-p3:0.00000,0.00000,0.00000,1.00000", false),
        ("display-p3:0.19000,0.19000,0.19000,1.00000", false),
        ("display-p3:0.20000,0.20000,0.20000,1.00000", true),
        ("display-p3:0.38000,0.00000,0.00000,1.00000", false),
        ("display-p3:0.40000,0.00000,0.00000,1.00000", true),
    ])
    func darkAutomaticGradient(color: String, taken: Bool) throws {
        let m = try Self.model(fill: ["automatic-gradient": color])
        let light = C.backgroundFill(m, appearance: nil)
        #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: true) == (taken ? light : nil))
    }

    /// A gradient has the mean lightness of its two stops (of each stop, not
    /// of their mean color: red 0.4 to green 0.4 is 0.2).
    @Test("A dark layer does not take a dark gradient", arguments: [
        ("display-p3:0.00000,0.00000,0.00000,1.00000", "display-p3:0.38000,0.38000,0.38000,1.00000", false),
        ("display-p3:0.00000,0.00000,0.00000,1.00000", "display-p3:0.40000,0.40000,0.40000,1.00000", true),
        ("display-p3:0.40000,0.40000,0.40000,1.00000", "display-p3:0.00000,0.00000,0.00000,1.00000", true),
        ("display-p3:0.18000,0.18000,0.18000,1.00000", "display-p3:0.20000,0.20000,0.20000,1.00000", false),
        ("display-p3:0.18000,0.18000,0.18000,1.00000", "display-p3:0.22000,0.22000,0.22000,1.00000", true),
        ("display-p3:0.29000,0.29000,0.29000,1.00000", "display-p3:0.11000,0.11000,0.11000,1.00000", false),
        ("display-p3:0.20300,0.20300,0.20300,1.00000", "display-p3:0.19700,0.19700,0.19700,1.00000", true),
        ("display-p3:0.38000,0.00000,0.00000,1.00000", "display-p3:0.00000,0.38000,0.00000,1.00000", false),
        ("display-p3:0.40000,0.00000,0.00000,1.00000", "display-p3:0.00000,0.40000,0.00000,1.00000", true),
        ("display-p3:0.50000,0.00000,0.00000,1.00000", "display-p3:0.00000,0.00000,0.00000,1.00000", false),
        ("srgb:0.19000,0.19000,0.19000,1.00000", "srgb:0.21000,0.21000,0.21000,1.00000", false),
        ("srgb:0.20000,0.20000,0.20000,1.00000", "srgb:0.22000,0.22000,0.22000,1.00000", true),
    ])
    func darkGradient(top: String, bottom: String, taken: Bool) throws {
        let m = try Self.model(fill: ["linear-gradient": [top, bottom]])
        let light = C.backgroundFill(m, appearance: nil)
        #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: true) == (taken ? light : nil))
    }

    @Test("A layer with a plain fill keeps it on a dark background")
    func plainLayerFillOnDark() throws {
        let dark = try Self.model(fill: ["solid": "display-p3:0.18000,0.18000,0.18000,1.00000"], layerFill: Self.ringGradient)
        #expect(C.automaticDarkFill(dark, layer: dark.groups[0].layers[0], lightShape: true) == nil)
        let gray = C.IconColor(colorSpaceID: 3, components: [0.2, 0.2, 0.2, 1])
        let light = try Self.model(fill: ["solid": "display-p3:0.20000,0.20000,0.20000,1.00000"], layerFill: Self.ringGradient)
        #expect(C.automaticDarkFill(light, layer: light.groups[0].layers[0], lightShape: true) == .solid(gray))
    }

    // MARK: - An icon's own dark fill (actool 27.3, Xcode 27C47)

    static let blue = C.IconColor(colorSpaceID: 3, components: [0, 0, 1, 1])
    static let plainRed = C.IconColor(colorSpaceID: 3, components: [1, 0, 0, 1])
    static var blueFill: [String: Any] { ["solid": "display-p3:0.00000,0.00000,1.00000,1.00000"] }
    static var redFill: [String: Any] { ["solid": "display-p3:1.00000,0.00000,0.00000,1.00000"] }

    static func model(specializations: [[String: Any]], layerFill: Any? = nil) throws -> C.IconModel {
        var layer: [String: Any] = ["image-name": "circle.svg", "name": "circle"]
        if let layerFill { layer["fill"] = layerFill }
        return try C.parseModel(["groups": [["layers": [layer]]], "fill-specializations": specializations])
    }

    /// A white circle on blue, compiled by actool 27.3 with each of these
    /// fill-specializations: the dark background is system-dark and the
    /// dark layer has the blue fill.
    @Test("Without a dark fill of its own an icon is system-dark, and its dark layers take the light fill")
    func automaticDarkBackground() throws {
        let cases: [[[String: Any]]] = [
            [["value": Self.blueFill]],
            [["value": Self.blueFill], ["appearance": "dark", "value": "automatic"]],
            [["value": Self.blueFill], ["appearance": "tinted", "value": Self.redFill]],
        ]
        for specializations in cases {
            let m = try Self.model(specializations: specializations)
            #expect(C.backgroundFill(m, appearance: nil) == .solid(Self.blue))
            #expect(C.backgroundFill(m, appearance: .dark) == C.presetFill("system-dark"))
            #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: true) == .solid(Self.blue))
        }
        // The same for the presets as the only fill
        for name in ["automatic", "system-light"] {
            let m = try Self.model(specializations: [["value": name]])
            #expect(C.backgroundFill(m, appearance: nil) == C.presetFill("system-light"))
            #expect(C.backgroundFill(m, appearance: .dark) == C.presetFill("system-dark"))
            #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: true) == C.presetFill("system-light"))
        }
        // A layer with a light fill of its own gives way too
        let ring = try Self.model(specializations: [["value": Self.blueFill]], layerFill: Self.ringGradient)
        #expect(C.automaticDarkFill(ring, layer: ring.groups[0].layers[0], lightShape: true) == .solid(Self.blue))
    }

    /// The same icon with a dark fill of its own: that fill is the dark
    /// background, and actool leaves the dark layer as it is, also when the
    /// dark fill is system-dark or the light fill again.
    @Test("An icon's own dark fill is its dark background, and its dark layers keep their fill")
    func ownDarkBackground() throws {
        let cases: [(Any, C.Fill)] = [
            (Self.redFill, .solid(Self.plainRed)),
            (Self.blueFill, .solid(Self.blue)),
            ("system-dark", C.presetFill("system-dark")!),
            ("system-light", C.presetFill("system-light")!),
            (["automatic-gradient": "display-p3:1.00000,0.00000,0.00000,1.00000"], .automaticGradient(Self.plainRed)),
            (["linear-gradient": ["display-p3:1.00000,0.00000,0.00000,1.00000", "display-p3:0.00000,0.00000,1.00000,1.00000"]],
             .gradient(Self.plainRed, Self.blue)),
            (["solid": "display-p3:0.00000,0.00000,0.00000,0.00000"],
             .solid(C.IconColor(colorSpaceID: 3, components: [0, 0, 0, 0]))),
        ]
        for (dark, expected) in cases {
            let m = try Self.model(specializations: [["value": Self.blueFill], ["appearance": "dark", "value": dark]])
            #expect(C.backgroundFill(m, appearance: nil) == .solid(Self.blue))
            #expect(C.backgroundFill(m, appearance: .dark) == expected)
            #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: true) == nil)
        }
        // The dark entry counts wherever it stands, and without a light one
        let first = try Self.model(specializations: [["appearance": "dark", "value": Self.redFill], ["value": Self.blueFill]])
        #expect(C.backgroundFill(first, appearance: .dark) == .solid(Self.plainRed))
        #expect(C.automaticDarkFill(first, layer: first.groups[0].layers[0], lightShape: true) == nil)
        let only = try Self.model(specializations: [["appearance": "dark", "value": Self.redFill]])
        #expect(C.backgroundFill(only, appearance: .dark) == .solid(Self.plainRed))
        #expect(C.automaticDarkFill(only, layer: only.groups[0].layers[0], lightShape: true) == nil)
        // A layer with a light fill of its own keeps it as well
        let ring = try Self.model(
            specializations: [["value": Self.blueFill], ["appearance": "dark", "value": Self.redFill]],
            layerFill: Self.ringGradient)
        #expect(C.automaticDarkFill(ring, layer: ring.groups[0].layers[0], lightShape: true) == nil)
    }

    // MARK: - A layer's own fill (actool 27.3, Xcode 27C47)

    static var whiteFill: [String: Any] { ["solid": "display-p3:1.00000,1.00000,1.00000,1.00000"] }
    static var orangeFill: [String: Any] { ["solid": "display-p3:1.00000,0.50000,0.00000,1.00000"] }

    /// A circle with this fill on blue, compiled by actool 27.3: the dark
    /// layer has the blue fill (true) or its own (false).
    @Test("A layer's own color gives way in dark from lightness 0.85", arguments: [
        ("display-p3:0.80000,0.80000,0.80000,1.00000", false),
        ("display-p3:0.84800,0.84800,0.84800,1.00000", false),
        ("display-p3:0.84900,0.84900,0.84900,1.00000", false),
        ("display-p3:0.85000,0.85000,0.85000,1.00000", true),
        ("display-p3:0.85100,0.85100,0.85100,1.00000", true),
        ("display-p3:0.90000,0.90000,0.90000,1.00000", true),
        ("display-p3:1.00000,1.00000,1.00000,1.00000", true),
        // (max + min) / 2: beside a channel at 1 the others give way from 0.7
        ("display-p3:1.00000,0.68000,0.68000,1.00000", false),
        ("display-p3:1.00000,0.70000,0.70000,1.00000", true),
        ("display-p3:0.65000,0.65000,1.00000,1.00000", false),
        ("display-p3:0.70000,0.70000,1.00000,1.00000", true),
        ("display-p3:1.00000,1.00000,0.65000,1.00000", false),
        ("display-p3:1.00000,1.00000,0.70000,1.00000", true),
        ("display-p3:1.00000,1.00000,0.00000,1.00000", false),
        ("display-p3:1.00000,0.50000,0.00000,1.00000", false),
        ("display-p3:0.90000,0.90000,0.70000,1.00000", false),
        ("display-p3:1.00000,0.50000,0.80000,1.00000", false),
        ("display-p3:0.95000,0.90000,0.84000,1.00000", true),
        ("display-p3:1.00000,0.90000,0.80000,1.00000", true),
        // max + min = 1.7
        ("display-p3:0.86100,0.85000,0.83900,1.00000", true),
        ("display-p3:0.85300,0.85000,0.84700,1.00000", true),
        ("display-p3:0.99900,0.85000,0.70100,1.00000", true),
        ("display-p3:1.00000,0.85000,0.70000,1.00000", true),
        // Another space counts by its Display P3 value
        ("srgb:0.84000,0.84000,0.84000,1.00000", false),
        ("srgb:0.84900,0.84900,0.84900,1.00000", false),
        ("srgb:0.85000,0.85000,0.85000,1.00000", true),
        ("srgb:0.86000,0.86000,0.86000,1.00000", true),
        ("gray:0.84900,1.00000", false),
        ("gray:0.85000,1.00000", true),
        ("srgb:1.00000,0.72000,0.72000,1.00000", false),
        ("srgb:1.00000,0.74000,0.74000,1.00000", true),
        ("srgb:0.72000,0.72000,1.00000,1.00000", false),
        ("srgb:0.74000,0.74000,1.00000,1.00000", true),
        // The color as written decides, not the three decimals stored (0.85)
        ("display-p3:0.84950,0.84950,0.84950,1.00000", false),
        ("display-p3:0.84990,0.84990,0.84990,1.00000", false),
        ("display-p3:0.84996,0.84996,0.84996,1.00000", false),
        ("display-p3:0.85004,0.85004,0.85004,1.00000", true),
        ("srgb:0.84950,0.84950,0.84950,1.00000", false),
        ("srgb:0.84990,0.84990,0.84990,1.00000", false),
        ("srgb:0.84996,0.84996,0.84996,1.00000", false),
        ("srgb:0.84998,0.84998,0.84998,1.00000", false),
        ("srgb:0.84999,0.84999,0.84999,1.00000", false),
        ("srgb:0.85004,0.85004,0.85004,1.00000", true),
        ("extended-srgb:0.84998,0.84998,0.84998,1.00000", false),
        ("extended-srgb:0.84999,0.84999,0.84999,1.00000", false),
        ("gray:0.84998,1.00000", false),
        ("gray:0.84999,1.00000", false),
        ("extended-gray:0.84998,1.00000", false),
        ("extended-gray:0.84999,1.00000", false),
        ("srgb:1.00000,0.73443,0.73443,1.00000", false),
        ("srgb:1.00000,0.73447,0.73447,1.00000", false),
        ("srgb:1.00000,0.73456,0.73456,1.00000", false),
        ("srgb:0.72075,0.72075,1.00000,1.00000", false),
        ("srgb:0.72079,0.72079,1.00000,1.00000", false),
        ("srgb:0.72081,0.72081,1.00000,1.00000", false),
        ("srgb:0.72082,0.72082,1.00000,1.00000", true),
        ("srgb:0.67856,1.00000,0.67856,1.00000", false),
        ("srgb:0.67860,1.00000,0.67860,1.00000", false),
        ("srgb:0.67861,1.00000,0.67861,1.00000", false),
        ("srgb:0.67862,1.00000,0.67862,1.00000", true),
    ])
    func lightLayerColor(fill: String, taken: Bool) throws {
        let m = try Self.model(fill: Self.blueFill, layerFill: ["solid": fill])
        #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: true) == (taken ? .solid(Self.blue) : nil))
    }

    /// The same with a gradient of two Display P3 grays as the layer's fill.
    @Test("A layer's own gradient gives way in dark when both stops are light", arguments: [
        (0.85, 0.85, true), (1.0, 0.85, true), (0.86, 0.9, true), (0.88, 0.92, true), (0.9, 0.9, true),
        (0.85, 0.849, false), (0.849, 1.0, false), (0.852, 0.848, false), (1.0, 0.849, false),
        (1.0, 0.84, false), (0.8, 1.0, false), (0.9, 0.8, false), (0.84, 0.88, false), (1.0, 0.6, false),
    ])
    func lightLayerGradient(top: Double, bottom: Double, taken: Bool) throws {
        func gray(_ v: Double) -> String { String(format: "display-p3:%.5f,%.5f,%.5f,1.00000", v, v, v) }
        let m = try Self.model(fill: Self.blueFill, layerFill: ["linear-gradient": [gray(top), gray(bottom)]])
        #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: true) == (taken ? .solid(Self.blue) : nil))
    }

    @Test("A layer with a fill goes by the fill, one without by its shape")
    func filledLayerShape() throws {
        // A black and a gray circle with a white fill turn blue; a black one with an orange fill stays orange
        let white = try Self.model(fill: Self.blueFill, layerFill: Self.whiteFill)
        #expect(C.automaticDarkFill(white, layer: white.groups[0].layers[0], lightShape: false) == .solid(Self.blue))
        let orange = try Self.model(fill: Self.blueFill, layerFill: Self.orangeFill)
        #expect(C.automaticDarkFill(orange, layer: orange.groups[0].layers[0], lightShape: false) == nil)
        let none = try Self.model(fill: Self.blueFill)
        #expect(C.automaticDarkFill(none, layer: none.groups[0].layers[0], lightShape: false) == nil)
        #expect(C.automaticDarkFill(none, layer: none.groups[0].layers[0], lightShape: true) == .solid(Self.blue))
    }

    @Test("A light layer fill takes the light background, whatever that is")
    func lightLayerFillBackgrounds() throws {
        // No fill in the icon: the white of the light background
        let none = try Self.model(fill: nil, layerFill: Self.whiteFill)
        #expect(C.automaticDarkFill(none, layer: none.groups[0].layers[0], lightShape: true) == .solid(C.white))
        let orange = try Self.model(fill: nil, layerFill: Self.orangeFill)
        #expect(C.automaticDarkFill(orange, layer: orange.groups[0].layers[0], lightShape: true) == nil)
        // A gradient: that gradient
        let gradient = try Self.model(
            fill: ["linear-gradient": ["display-p3:0.00000,0.00000,1.00000,1.00000", "display-p3:1.00000,0.00000,0.00000,1.00000"]],
            layerFill: Self.whiteFill)
        #expect(C.automaticDarkFill(gradient, layer: gradient.groups[0].layers[0], lightShape: true)
            == .gradient(Self.blue, Self.plainRed))
        // Black: none, the layer stays white
        let black = try Self.model(fill: ["solid": "display-p3:0.00000,0.00000,0.00000,1.00000"], layerFill: Self.whiteFill)
        #expect(C.automaticDarkFill(black, layer: black.groups[0].layers[0], lightShape: true) == nil)
    }

    /// left-fill-and-specs and left-layer-fill-and-specs as actool 27.3
    /// compiles them: with both a plain fill and fill-specializations, the
    /// icon and a layer take the plain fill alone. The icon's blue is its
    /// light background and its dark one is system-dark, not the dark entry's
    /// green; the layer is orange in light and dark, not white.
    @Test("A plain fill wins over fill-specializations")
    func plainFillWins() throws {
        let p3 = { (r: Double, g: Double, b: Double) in ["solid": String(format: "display-p3:%.5f,%.5f,%.5f,1.00000", r, g, b)] }
        let m = try C.parseModel([
            "fill": p3(0, 0, 1),
            "fill-specializations": [["value": p3(1, 0, 0)], ["appearance": "dark", "value": p3(0, 1, 0)]],
            "groups": [["layers": [["image-name": "circle.svg", "name": "circle", "fill": p3(1, 0.5, 0),
                                    "fill-specializations": [["value": p3(1, 1, 1)]]]]]],
        ])
        #expect(C.backgroundFill(m, appearance: nil) == .solid(Self.blue))
        #expect(C.backgroundFill(m, appearance: .dark) == C.presetFill("system-dark"))
        let orange = C.Fill.solid(C.IconColor(colorSpaceID: 3, components: [1, 0.5, 0, 1]))
        #expect(C.resolveFill(m.groups[0].layers[0].fills, appearance: nil) == orange)
        #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: true) == nil)
        #expect(C.resolveFill(m.groups[0].layers[0].fills, appearance: .dark) == orange)
    }

    // MARK: - A layer's own fill-specializations (actool 27.3, Xcode 27C47)

    static func layerModel(_ specializations: [[String: Any]], image: String = "circle.svg", fill: Any? = nil) throws
        -> C.IconModel {
        try C.parseModel([
            "fill": fill ?? Self.blueFill,
            "groups": [["layers": [["image-name": image, "name": "circle", "fill-specializations": specializations]]]],
        ])
    }

    static func p3Fill(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> [String: Any] {
        ["solid": String(format: "display-p3:%.5f,%.5f,%.5f,%.5f", r, g, b, a)]
    }

    /// JSON with "W", "O", "G849" and "G85" for opaque Display P3 white,
    /// orange and gray 0.849 and 0.85.
    static func json(_ text: String) throws -> Any {
        var text = text
        for (key, value) in [("W", "1.00000,1.00000,1.00000"), ("O", "1.00000,0.50000,0.00000"),
                             ("G849", "0.84900,0.84900,0.84900"), ("G85", "0.85000,0.85000,0.85000")] {
            text = text.replacingOccurrences(of: "\"\(key)\"", with: "\"display-p3:\(value),1.00000\"")
        }
        return try JSONSerialization.jsonObject(with: Data(text.utf8))
    }

    /// A white circle with these fill-specializations on blue, compiled by
    /// actool 27.3: the dark layer has the blue (true) or a fill of its own.
    /// The rule is a plain fill's: no dark entry of its own ("automatic"
    /// doesn't count), and a light default entry.
    @Test("A layer's own fill-specializations give way in dark as a plain fill", arguments: [
        (#"[{"value": {"solid": "W"}}]"#, true),
        (#"[{"value": {"solid": "G849"}}]"#, false),
        (#"[{"value": {"solid": "G85"}}]"#, true),
        (#"[{"value": {"solid": "display-p3:1.00000,0.68000,0.68000,1.00000"}}]"#, false),
        (#"[{"value": {"solid": "display-p3:1.00000,0.70000,0.70000,1.00000"}}]"#, true),
        (#"[{"value": {"solid": "srgb:0.84900,0.84900,0.84900,1.00000"}}]"#, false),
        (#"[{"value": {"solid": "srgb:0.85000,0.85000,0.85000,1.00000"}}]"#, true),
        (#"[{"value": {"linear-gradient": ["W", "G849"]}}]"#, false),
        (#"[{"value": {"linear-gradient": ["G85", "G85"]}}]"#, true),
        (#"[{"value": {"solid": "O"}}]"#, false),
        (#"[{"value": "system-light"}]"#, true),
        // A dark entry of "automatic" is none; a tinted one doesn't count
        (#"[{"value": {"solid": "W"}}, {"appearance": "dark", "value": "automatic"}]"#, true),
        (#"[{"value": {"solid": "G849"}}, {"appearance": "dark", "value": "automatic"}]"#, false),
        (#"[{"value": {"solid": "W"}}, {"appearance": "tinted", "value": {"solid": "W"}}]"#, true),
        (#"[{"value": {"solid": "W"}}, {"appearance": "tinted", "value": {"solid": "O"}}]"#, true),
        // A dark entry of its own is kept, whatever it is
        (#"[{"value": {"solid": "W"}}, {"appearance": "dark", "value": {"solid": "W"}}]"#, false),
        (#"[{"value": {"solid": "W"}}, {"appearance": "dark", "value": {"solid": "O"}}]"#, false),
        (#"[{"value": {"solid": "W"}}, {"appearance": "dark", "value": {"solid": "display-p3:0.00000,0.00000,0.00000,0.00000"}}]"#, false),
        (#"[{"value": {"solid": "O"}}, {"appearance": "dark", "value": {"solid": "W"}}]"#, false),
        (#"[{"appearance": "dark", "value": {"solid": "W"}}]"#, false),
    ])
    func layerSpecializations(specializations: String, taken: Bool) throws {
        let m = try Self.layerModel(try #require(Self.json(specializations) as? [[String: Any]]))
        #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: true) == (taken ? .solid(Self.blue) : nil))
    }

    @Test("Without a fill read from them, a layer's fill-specializations go by the shape")
    func layerSpecializationsWithoutFill() throws {
        // [] and "automatic" are no fill: the white SVG circle takes the blue, a black one doesn't (actool 27.3)
        for specializations: [[String: Any]] in [[], [["value": "automatic"]]] {
            let m = try Self.layerModel(specializations)
            #expect(C.resolveFill(m.groups[0].layers[0].fills, appearance: nil) == nil)
            #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: true) == .solid(Self.blue))
            #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: false) == nil)
        }
    }

    @Test("A layer's own fill-specializations go by the fill, not the shape or image kind")
    func layerSpecializationsShape() throws {
        // A black circle with a white entry takes the blue; so does a white PNG, but not with a gray 0.849 entry
        let white = try Self.layerModel([["value": Self.p3Fill(1, 1, 1)]])
        #expect(C.automaticDarkFill(white, layer: white.groups[0].layers[0], lightShape: false) == .solid(Self.blue))
        let png = try Self.layerModel([["value": Self.p3Fill(1, 1, 1)]], image: "circle.png")
        #expect(C.automaticDarkFill(png, layer: png.groups[0].layers[0], lightShape: false) == .solid(Self.blue))
        let gray = try Self.layerModel([["value": Self.p3Fill(0.849, 0.849, 0.849)]], image: "circle.png")
        #expect(C.automaticDarkFill(gray, layer: gray.groups[0].layers[0], lightShape: false) == nil)
    }

    @Test("A layer's own fill-specializations take the light background, whatever that is")
    func layerSpecializationsBackgrounds() throws {
        let white: [[String: Any]] = [["value": Self.p3Fill(1, 1, 1)]]
        // No fill in the icon: the white of the light background
        let none = try C.parseModel([
            "groups": [["layers": [["image-name": "circle.svg", "name": "circle", "fill-specializations": white]]]]])
        #expect(C.automaticDarkFill(none, layer: none.groups[0].layers[0], lightShape: true) == .solid(C.white))
        // A gradient: that gradient
        let gradient = try Self.layerModel(white, fill: ["linear-gradient": [
            "display-p3:0.00000,0.00000,1.00000,1.00000", "display-p3:1.00000,0.00000,0.00000,1.00000"]])
        #expect(C.automaticDarkFill(gradient, layer: gradient.groups[0].layers[0], lightShape: true)
            == .gradient(Self.blue, Self.plainRed))
        // Half-transparent red: the red, opaque
        let halfRed = try Self.layerModel(white, fill: Self.p3Fill(0.9, 0.1, 0.1, 0.5))
        #expect(C.automaticDarkFill(halfRed, layer: halfRed.groups[0].layers[0], lightShape: true) == .solid(Self.red))
        // Black, or an icon with a dark fill of its own: none
        let black = try Self.layerModel(white, fill: Self.p3Fill(0, 0, 0))
        #expect(C.automaticDarkFill(black, layer: black.groups[0].layers[0], lightShape: true) == nil)
        let own = try C.parseModel([
            "fill-specializations": [["value": Self.blueFill], ["appearance": "dark", "value": Self.redFill]],
            "groups": [["layers": [["image-name": "circle.svg", "name": "circle", "fill-specializations": white]]]]])
        #expect(C.automaticDarkFill(own, layer: own.groups[0].layers[0], lightShape: true) == nil)
    }

    // MARK: - What a layer that gives way gets (actool 27.3, Xcode 27C47)

    /// The background with the alpha of the layer's own fill (an opaque layer
    /// fill made a half-transparent background opaque, which looked like the
    /// alpha forced to 1).
    @Test("A layer that gives way passes its own fill's alpha on", arguments: [
        // layer fill, background, the dark layer's fill
        (#"{"solid": "display-p3:1.00000,1.00000,1.00000,0.50000"}"#, #"{"solid": "display-p3:0.00000,0.00000,1.00000,1.00000"}"#,
         C.Fill.solid(.init(colorSpaceID: 3, components: [0, 0, 1, 0.5]))),
        (#"{"solid": "display-p3:1.00000,1.00000,1.00000,0.10000"}"#, #"{"solid": "display-p3:0.00000,0.00000,1.00000,1.00000"}"#,
         .solid(.init(colorSpaceID: 3, components: [0, 0, 1, 0.1]))),
        (#"{"solid": "display-p3:0.90000,0.90000,0.90000,0.50000"}"#, #"{"solid": "display-p3:0.00000,0.00000,1.00000,1.00000"}"#,
         .solid(.init(colorSpaceID: 3, components: [0, 0, 1, 0.5]))),
        (#"{"solid": "W"}"#, #"{"solid": "display-p3:0.90000,0.10000,0.10000,0.50000"}"#,
         .solid(.init(colorSpaceID: 3, components: [0.9, 0.1, 0.1, 1]))),
        (#"{"solid": "display-p3:1.00000,1.00000,1.00000,0.50000"}"#, #"{"solid": "display-p3:0.90000,0.10000,0.10000,0.50000"}"#,
         .solid(.init(colorSpaceID: 3, components: [0.9, 0.1, 0.1, 0.5]))),
        // A gradient passes its first stop's alpha on
        (#"{"linear-gradient": ["display-p3:1.00000,1.00000,1.00000,0.50000", "display-p3:0.80000,0.90000,1.00000,1.00000"]}"#,
         #"{"solid": "display-p3:0.00000,0.00000,1.00000,1.00000"}"#, .solid(.init(colorSpaceID: 3, components: [0, 0, 1, 0.5]))),
        (#"{"linear-gradient": ["display-p3:1.00000,1.00000,1.00000,0.50000", "display-p3:0.80000,0.90000,1.00000,0.25000"]}"#,
         #"{"solid": "display-p3:0.00000,0.00000,1.00000,1.00000"}"#, .solid(.init(colorSpaceID: 3, components: [0, 0, 1, 0.5]))),
        // A gradient background gets it on both stops
        (#"{"solid": "display-p3:1.00000,1.00000,1.00000,0.50000"}"#,
         #"{"linear-gradient": ["display-p3:0.00000,0.00000,1.00000,1.00000", "display-p3:1.00000,0.00000,0.00000,1.00000"]}"#,
         .gradient(.init(colorSpaceID: 3, components: [0, 0, 1, 0.5]), .init(colorSpaceID: 3, components: [1, 0, 0, 0.5]))),
        (#"{"solid": "W"}"#,
         #"{"linear-gradient": ["display-p3:0.00000,0.00000,1.00000,0.50000", "display-p3:1.00000,0.00000,0.00000,0.50000"]}"#,
         .gradient(.init(colorSpaceID: 3, components: [0, 0, 1, 1]), .init(colorSpaceID: 3, components: [1, 0, 0, 1]))),
        // An automatic gradient: a new one at that alpha
        (#"{"solid": "display-p3:1.00000,1.00000,1.00000,0.50000"}"#,
         #"{"automatic-gradient": "display-p3:0.00000,0.00000,1.00000,1.00000"}"#,
         .automaticGradient(.init(colorSpaceID: 3, components: [0, 0, 1, 0.5]))),
        (#"{"solid": "W"}"#, #"{"automatic-gradient": "display-p3:0.00000,0.00000,1.00000,0.50000"}"#,
         .automaticGradient(.init(colorSpaceID: 3, components: [0, 0, 1, 1]))),
    ])
    func layerFillAlpha(layerFill: String, background: String, expected: C.Fill) throws {
        let m = try Self.model(fill: Self.json(background), layerFill: Self.json(layerFill))
        #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: true) == expected)
    }

    @Test("A layer's own fill-specializations pass their alpha on as a plain fill")
    func layerSpecializationsAlpha() throws {
        let half = try Self.layerModel([["value": Self.p3Fill(1, 1, 1, 0.5)]])
        #expect(C.automaticDarkFill(half, layer: half.groups[0].layers[0], lightShape: true)
            == .solid(.init(colorSpaceID: 3, components: [0, 0, 1, 0.5])))
        let onHalfRed = try Self.layerModel([["value": Self.p3Fill(1, 1, 1)]], fill: Self.p3Fill(0.9, 0.1, 0.1, 0.5))
        #expect(C.automaticDarkFill(onHalfRed, layer: onHalfRed.groups[0].layers[0], lightShape: true) == .solid(Self.red))
    }

    // MARK: - "appearance": "light" entries (actool 27.3, Xcode 27C47)

    /// "W", "O", "R", "G", "B" for opaque Display P3 white, orange, red, green and blue.
    static func fill(_ key: String) -> C.Fill {
        let p3 = ["W": [1.0, 1, 1], "O": [1, 0.5, 0], "R": [1, 0, 0], "G": [0, 1, 0], "B": [0, 0, 1]][key]!
        return .solid(C.IconColor(colorSpaceID: 3, components: p3 + [1]))
    }

    /// The le-layer-* probes: a white circle on blue with these
    /// fill-specializations, compiled by actool 27.3 (light, dark, tinted
    /// fill). Light reads the light entry; dark and tinted their own, else the
    /// default, else the light one. The dark layer without an entry of its own
    /// takes the blue when that fill is light.
    @Test("A layer's light fill entry is its light fill, and dark and tinted fall back on it", arguments: [
        (#"[{"appearance": "light", "value": {"solid": "W"}}, {"appearance": "dark", "value": {"solid": "O"}}]"#, "W", "O", "W"),
        (#"[{"appearance": "light", "value": {"solid": "O"}}, {"appearance": "dark", "value": {"solid": "W"}}]"#, "O", "W", "O"),
        (#"[{"appearance": "light", "value": {"solid": "W"}}, {"appearance": "tinted", "value": {"solid": "O"}}]"#, "W", "B", "O"),
        // Probes of sets 8 and 9: dark falls back on the default before the light entry
        (#"[{"appearance": "light", "value": {"solid": "W"}}]"#, "W", "B", "W"),
        (#"[{"value": {"solid": "O"}}, {"appearance": "light", "value": {"solid": "W"}}]"#, "W", "O", "O"),
    ])
    func layerLightEntry(specializations: String, light: String, dark: String, tinted: String) throws {
        let m = try Self.layerModel(try #require(Self.json(specializations) as? [[String: Any]]))
        let layer = m.groups[0].layers[0]
        #expect(C.resolveFill(layer.fills, appearance: nil) == Self.fill(light))
        let darkFill = C.automaticDarkFill(m, layer: layer, lightShape: true) ?? C.resolveFill(layer.fills, appearance: .dark)
        #expect(darkFill == Self.fill(dark))
        #expect(C.resolveFill(layer.fills, appearance: .tinted) == Self.fill(tinted))
    }

    /// The le-fill-* and spec-* probes: an icon with these fill-specializations
    /// compiled by actool 27.3 (light, dark and tinted background). The
    /// tinted background is the light one, whatever tinted entry there is; a
    /// list without a light or default entry is white in light.
    @Test("The icon's light entry is its light background, and tinted is light", arguments: [
        (#"[{"appearance": "light", "value": {"solid": "R"}}]"#, "R", "system-dark"),
        (#"[{"value": {"solid": "B"}}, {"appearance": "light", "value": {"solid": "R"}}]"#, "R", "system-dark"),
        (#"[{"appearance": "light", "value": {"solid": "R"}}, {"appearance": "dark", "value": {"solid": "G"}}]"#, "R", "G"),
        (#"[{"appearance": "light", "value": {"solid": "R"}}, {"appearance": "tinted", "value": {"solid": "G"}}]"#, "R", "system-dark"),
        (#"[{"value": {"solid": "B"}}, {"appearance": "tinted", "value": {"solid": "R"}}]"#, "B", "system-dark"),
        (#"[{"appearance": "dark", "value": {"solid": "R"}}]"#, "white", "R"),
    ])
    func backgroundLightEntry(specializations: String, light: String, dark: String) throws {
        let text = ["R": "1,0,0", "G": "0,1,0", "B": "0,0,1"].reduce(specializations) {
            $0.replacingOccurrences(of: "\"\($1.key)\"", with: "\"display-p3:\($1.value),1\"")
        }
        let m = try C.parseModel(["fill-specializations": try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)))])
        func expected(_ key: String) -> C.Fill {
            key == "white" ? .solid(C.white) : C.presetFill(key) ?? Self.fill(key)
        }
        #expect(C.backgroundFill(m, appearance: nil) == expected(light))
        #expect(C.backgroundFill(m, appearance: .dark) == expected(dark))
        #expect(C.backgroundFill(m, appearance: .tinted) == expected(light))
    }

    /// The le-opacity-*, le-blend-* and le-translucency-* probes (actool
    /// 27.3): a light entry of an opacity, blend mode or group translucency is
    /// for light alone; dark and tinted take their own, else the default, else
    /// the built-in value (opacity 1, blend mode normal).
    @Test("A light opacity, blend mode or translucency entry is for light alone")
    func scalarLightEntries() throws {
        let m = try C.parseModel(try #require(try Self.json(#"""
            {"groups": [{"translucency-specializations": [{"appearance": "light", "value": {"enabled": true, "value": 0.8}}],
                         "layers": [{"image-name": "circle.svg", "name": "circle",
                                     "opacity-specializations": [{"appearance": "light", "value": 0.5}],
                                     "blend-mode-specializations": [{"appearance": "light", "value": "lighten"}]},
                                    {"image-name": "circle.svg", "name": "circle",
                                     "opacity-specializations": [{"value": 0.5}, {"appearance": "light", "value": 0.8}]}]}]}
            """#) as? [String: Any]))
        let (first, second) = (m.groups[0].layers[0], m.groups[0].layers[1])
        #expect(C.resolveOpacity(first.opacities, appearance: nil) == 0.5)
        #expect(C.resolveOpacity(second.opacities, appearance: nil) == 0.8)
        #expect(C.specializedValue(first.blends, appearance: nil) as? String == "lighten")
        #expect(C.resolveTranslucency(m.groups[0].translucency, appearance: nil) == 0.8)
        for appearance in [Appearance.dark, .tinted] {
            #expect(C.resolveOpacity(first.opacities, appearance: appearance) == 1)
            #expect(C.resolveOpacity(second.opacities, appearance: appearance) == 0.5)
            #expect(C.specializedValue(first.blends, appearance: appearance) == nil)
        }
    }

    /// The le-* and dark-* probes: a white circle on blue whose layer has
    /// these specializations, compiled by actool 27.3. A dark opacity or blend
    /// mode entry keeps the layer's fill in dark, even one with the default's
    /// value; a light or tinted one doesn't, nor do dark image, glass, hidden
    /// and group entries.
    @Test("A dark opacity or blend mode entry keeps the layer from giving way", arguments: [
        (#"{"opacity-specializations": [{"value": 1}, {"appearance": "dark", "value": 1}]}"#, false),
        (#"{"opacity-specializations": [{"value": 0.5}, {"appearance": "dark", "value": 0.8}]}"#, false),
        (#"{"opacity-specializations": [{"appearance": "light", "value": 0.5}, {"appearance": "dark", "value": 0.8}]}"#, false),
        (#"{"blend-mode-specializations": [{"value": "normal"}, {"appearance": "dark", "value": "normal"}]}"#, false),
        (#"{"blend-mode-specializations": [{"value": "normal"}, {"appearance": "dark", "value": "lighten"}]}"#, false),
        (#"{"opacity-specializations": [{"appearance": "light", "value": 0.5}]}"#, true),
        (#"{"opacity-specializations": [{"value": 1}, {"appearance": "light", "value": 0.5}]}"#, true),
        (#"{"opacity-specializations": [{"value": 1}, {"appearance": "tinted", "value": 0.5}]}"#, true),
        (#"{"blend-mode-specializations": [{"appearance": "light", "value": "lighten"}]}"#, true),
        (#"{"glass-specializations": [{"value": true}, {"appearance": "dark", "value": false}]}"#, true),
        (#"{"hidden-specializations": [{"value": false}, {"appearance": "dark", "value": false}]}"#, true),
    ])
    func darkScalarEntries(keys: String, taken: Bool) throws {
        var layer = try #require(try Self.json(keys) as? [String: Any])
        layer["image-name"] = "circle.svg"
        layer["name"] = "circle"
        let m = try C.parseModel(["fill": Self.blueFill, "groups": [["layers": [layer]]]])
        #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: true) == (taken ? .solid(Self.blue) : nil))
    }

    // MARK: - Color spaces (actool 27.3, Xcode 27C47)

    @Test("A color is stored with three decimals, and keeps its written digits for lightness")
    func writtenDigits() throws {
        let color = try #require(C.parseColor("display-p3:0.84996,0.84996,0.84996,1.00000"))
        #expect(color.components == [0.85, 0.85, 0.85, 1])
        #expect(color.written == [0.84996, 0.84996, 0.84996, 1])
        #expect(color == C.IconColor(colorSpaceID: 3, components: [0.85, 0.85, 0.85, 1]))
        #expect(C.parseColor("display-p3:0.85000,0.85000,0.85000,1.00000")?.written == nil)
    }

    @Test("Colors of the five spaces actool reads keep their space", arguments: [
        ("srgb:0.50000,0.50000,0.50000,1.00000", UInt8(1), [0.5, 0.5, 0.5, 1]),
        ("gray:0.50000,1.00000", 2, [0.5, 1]),
        ("display-p3:0.50000,0.50000,0.50000,1.00000", 3, [0.5, 0.5, 0.5, 1]),
        ("extended-srgb:0.25000,0.50000,0.75000,1.00000", 4, [0.25, 0.5, 0.75, 1]),
        ("extended-srgb:1.20000,-0.10000,0.50000,1.00000", 4, [1.2, -0.1, 0.5, 1]),
        ("extended-srgb:1.23456,-0.12345,0.50049,1.00000", 4, [1.235, -0.123, 0.5, 1]),
        ("extended-gray:0.50000,1.00000", 6, [0.5, 1]),
        ("extended-gray:1.20000,0.50000", 6, [1.2, 0.5]),
    ])
    func colorSpaces(string: String, space: UInt8, components: [Double]) throws {
        let color = C.IconColor(colorSpaceID: space, components: components)
        #expect(C.parseColor(string) == color)
        // As the background, as a gradient's stop and as a layer's fill
        #expect(C.backgroundFill(try Self.model(fill: ["solid": string]), appearance: nil) == .solid(color))
        #expect(C.backgroundFill(try Self.model(fill: ["automatic-gradient": string]), appearance: nil)
            == .automaticGradient(color))
        #expect(C.backgroundFill(try Self.model(fill: ["linear-gradient": [string, string]]), appearance: nil)
            == .gradient(color, color))
        let layer = try Self.model(fill: nil, layerFill: ["solid": string])
        #expect(C.resolveFill(layer.groups[0].layers[0].fills, appearance: nil) == .solid(color))
    }

    /// actool compiles no icon with one of these.
    @Test("Other color space names are not colors", arguments: [
        "extended-display-p3:0.50000,0.50000,0.50000,1.00000", "linear-srgb:0.50000,0.50000,0.50000,1.00000",
        "extended-linear-srgb:0.50000,0.50000,0.50000,1.00000", "extended-linear-gray:0.50000,1.00000",
        "gray-gamma-22:0.50000,1.00000", "sRGB:0.50000,0.50000,0.50000,1.00000",
        "extended-sRGB:0.50000,0.50000,0.50000,1.00000",
    ])
    func otherColorSpaces(string: String) {
        #expect(C.parseColor(string) == nil)
    }

    @Test("An extended color outside 0...1 is byte-identical to actool 27.3")
    func extendedColorBytes() throws {
        // Color-2 from actool 27.3 for the background below.
        let apple = "495354430100000000000000000000000000000000000000000000000000000000000000f1030000"
            + "666978747572652d657874656e6465642d737267622d776964655f4173736574732f436f6c6f722d32"
            + String(repeating: "00", count: 87)
            + "1c000000010000000000000030000000"
            + "ec030000080000000000000000000000ee0300000400000001000000"
            + "524c4f43010000000400000004000000000000403333f33f000000a09999b9bf000000000000e03f000000000000f03f"
        let color = try #require(C.parseColor("extended-srgb:1.20000,-0.10000,0.50000,1.00000"))
        let ours = CSIWriter.color(name: "fixture-extended-srgb-wide_Assets/Color-2", body: ColorBody(
            components: color.components.map { Double(Float($0)) }, colorSpaceID: color.colorSpaceID))
        #expect(ours.map { String(format: "%02x", $0) }.joined() == apple)
    }

    // MARK: - automatic-gradient (actool 27.2, Xcode 27B52)

    static let navy = C.IconColor(colorSpaceID: 1, components: [0.125, 0.251, 0.376, 1])
    static let darkNavy = C.IconColor(colorSpaceID: 1, components: [0.063, 0.125, 0.188, 1])

    @Test("automatic-gradient is the background of its appearance, not a system preset")
    func automaticGradient() throws {
        let specialized = try C.parseModel(["groups": [["layers": [["image-name": "circle.svg"]]]],
            "fill-specializations": [
                ["value": ["automatic-gradient": "srgb:0.12549,0.25098,0.37647,1.00000"]],
                ["appearance": "dark", "value": ["automatic-gradient": "srgb:0.06275,0.12549,0.18824,1.00000"]],
            ]])
        #expect(C.backgroundFill(specialized, appearance: nil) == .automaticGradient(Self.navy))
        #expect(C.backgroundFill(specialized, appearance: .tinted) == .automaticGradient(Self.navy))
        #expect(C.backgroundFill(specialized, appearance: .dark) == .automaticGradient(Self.darkNavy))

        // A bare automatic-gradient fill: the light background; dark stays system-dark.
        let bare = try Self.model(fill: ["automatic-gradient": "srgb:0.12549,0.25098,0.37647,1.00000"])
        #expect(C.backgroundFill(bare, appearance: nil) == .automaticGradient(Self.navy))
        #expect(C.backgroundFill(bare, appearance: .dark) == C.presetFill("system-dark"))
    }

    /// The lag-* probes: a white circle filled with an automatic gradient,
    /// compiled by actool 27.3 (background, layer's automatic gradient, the
    /// dark layer's fill). It gives way by its color's lightness, with its
    /// alpha, to whatever the light background is; a dark entry of its own
    /// keeps it.
    @Test("A layer's automatic gradient gives way in dark by its color", arguments: [
        (#"{"solid": "B"}"#, #"[{"value": {"automatic-gradient": "W"}}]"#, #"{"solid": "B"}"#),
        (#"{"solid": "B"}"#, #"[{"value": {"automatic-gradient": "O"}}]"#, #"{"automatic-gradient": "O"}"#),
        (#"{"solid": "B"}"#, #"[{"value": {"automatic-gradient": "G849"}}]"#, #"{"automatic-gradient": "G849"}"#),
        (#"{"solid": "B"}"#, #"[{"value": {"automatic-gradient": "G85"}}]"#, #"{"solid": "B"}"#),
        (#"{"solid": "B"}"#, #"[{"value": {"automatic-gradient": "display-p3:1.00000,1.00000,1.00000,0.50000"}}]"#,
         #"{"solid": "display-p3:0.00000,0.00000,1.00000,0.50000"}"#),
        (#"{"linear-gradient": ["B", "display-p3:1.00000,0.00000,0.00000,1.00000"]}"#,
         #"[{"value": {"automatic-gradient": "W"}}]"#, #"{"linear-gradient": ["B", "display-p3:1.00000,0.00000,0.00000,1.00000"]}"#),
        (#"{"automatic-gradient": "B"}"#, #"[{"value": {"automatic-gradient": "W"}}]"#, #"{"automatic-gradient": "B"}"#),
        (#"{"solid": "B"}"#, #"[{"value": {"automatic-gradient": "W"}}, {"appearance": "dark", "value": {"automatic-gradient": "O"}}]"#,
         #"{"automatic-gradient": "O"}"#),
    ])
    func layerAutomaticGradient(background: String, layer: String, dark: String) throws {
        func value(_ text: String) throws -> Any {
            try Self.json(text.replacingOccurrences(of: "\"B\"", with: "\"display-p3:0.00000,0.00000,1.00000,1.00000\""))
        }
        let specializations = try #require(try value(layer) as? [[String: Any]])
        let m = try Self.layerModel(specializations, fill: try value(background))
        let own = try #require(C.resolveFill(m.groups[0].layers[0].fills, appearance: nil))
        guard case .automaticGradient = own else { Issue.record("not an automatic gradient: \(own)"); return }
        let expected = try #require(C.resolveFill([["value": try value(dark)]], appearance: nil))
        let darkFill = C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: true)
            ?? C.resolveFill(m.groups[0].layers[0].fills, appearance: .dark)
        #expect(darkFill == expected)
    }

    /// lag-white and lag-white-on-gradient as actool 27.3 names the layer's
    /// fill in light, dark and tinted: the automatic gradient is a Gradient-N
    /// facet of one stop, numbered after the background's and system-dark.
    @Test("A layer's automatic gradient is a one-stop gradient facet", arguments: [
        (#"{"solid": "display-p3:0.00000,0.00000,1.00000,1.00000"}"#, ["light": "Gradient-2", "dark": "Color-2", "tinted": "Gradient-2"]),
        (#"{"linear-gradient": ["display-p3:0.00000,0.00000,1.00000,1.00000", "display-p3:1.00000,0.00000,0.00000,1.00000"]}"#,
         ["light": "Gradient-3", "dark": "Gradient-1", "tinted": "Gradient-3"]),
    ])
    func layerAutomaticGradientFacets(background: String, expected: [String: String]) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LayerAutoGradient-\(UUID().uuidString).icon")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(##"<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024"><circle cx="512" cy="512" r="400" fill="#ffffff"/></svg>"##.utf8)
            .write(to: folder.appendingPathComponent("Assets/shape.svg"))
        let icon: [String: Any] = [
            "fill": try JSONSerialization.jsonObject(with: Data(background.utf8)),
            "groups": [["layers": [["image-name": "shape.svg", "name": "shape",
                                    "fill": ["automatic-gradient": "display-p3:1.00000,1.00000,1.00000,1.00000"]]],
                        "shadow": ["kind": "neutral", "opacity": 0.5], "translucency": ["enabled": true, "value": 0.5]]],
            "supported-platforms": ["squares": "shared"],
        ]
        try JSONSerialization.data(withJSONObject: icon).write(to: folder.appendingPathComponent("icon.json"))
        let result = try C.compile(input: .init(name: "AppIcon", directory: folder, idioms: ["iphone"]))
        var fills: [String: String] = [:]
        var stops: [String: [String]] = [:]
        for rendition in result.renditions {
            switch rendition.body {
            case .iconGroup(let body):
                let name = try #require(body.layers.first?.fillName)
                fills[try #require(rendition.appearance).value] = String(name.dropFirst("AppIcon_Assets/".count))
            case .namedGradient(let body): stops[String(rendition.name.dropFirst("AppIcon_Assets/".count))] = body.stopColorNames
            default: break
            }
        }
        #expect(fills == expected)
        #expect(stops[try #require(expected["light"])]?.count == 1)
    }

    /// Fixtures/IconFill/AutomaticGradient.icon compiled for iphoneos: each
    /// stack's background is a one-stop named gradient with the source color
    /// of its appearance (Apple: light and tinted Gradient-1 = Color-2,
    /// dark Gradient-2 = Color-3; no system-light or system-dark facet).
    @Test("automatic-gradient backgrounds in the compiled icon stack")
    func automaticGradientStack() throws {
        let fixtures = Bundle.module.url(forResource: "IconFill", withExtension: nil, subdirectory: "Fixtures")!
        let result = try C.compile(input: .init(
            name: "AppIcon", directory: fixtures.appendingPathComponent("AutomaticGradient.icon"), idioms: ["iphone"]))
        var gradients: [UInt16: (name: String, stops: [String])] = [:]
        var colors: [String: ColorBody] = [:]
        var stacks: [(Appearance?, IconImageStackBody)] = []
        for rendition in result.renditions {
            switch rendition.body {
            case .namedGradient(let body):
                gradients[UInt16(FacetKeys.nameHash(rendition.name) & 0xFFFF)] = (rendition.name, body.stopColorNames)
            case .color(let body): colors[rendition.name] = body
            case .iconImageStack(let body): stacks.append((rendition.appearance, body))
            default: break
            }
        }
        #expect(!gradients.values.contains { $0.name.hasSuffix("/system-light") || $0.name.hasSuffix("/system-dark") })

        let expected: [Appearance: (String, C.IconColor)] = [
            .light: ("AppIcon_Assets/Gradient-1", Self.navy),
            .tinted: ("AppIcon_Assets/Gradient-1", Self.navy),
            .dark: ("AppIcon_Assets/Gradient-2", Self.darkNavy),
        ]
        #expect(stacks.count == 3)
        for (appearance, stack) in stacks {
            let key = try #require(appearance)
            let (name, color) = try #require(expected[key])
            let background = try #require(stack.children.first)
            #expect(background.part == 247)
            let gradient = try #require(gradients[background.identifier])
            #expect(gradient.name == name)
            #expect(gradient.stops.count == 1)
            let stopName = try #require(gradient.stops.first)
            let stop = try #require(colors[stopName])
            #expect(stop.colorSpaceID == color.colorSpaceID)
            #expect(stop.components == color.components.map { Double(Float($0)) })
        }
    }

    @Test("A one-stop named gradient is byte-identical to actool 27.2")
    func oneStopGradientBytes() {
        // AppIcon_Assets/Gradient-1 from actool 27.2 for AutomaticGradient.icon.
        let apple = "495354430100000000000000000000000000000000000000000000000000000000000000fd03000041707049636f6e5f4173736574732f4772616469656e742d31"
            + String(repeating: "00", count: 103)
            + "1c00000001000000000000003f000000ec030000080000000000000000000000ee0300000400000001000000"
            + "415247470100000000000000000000000000003f000000000000003f0000803f00000000"
            + "1700000041707049636f6e5f4173736574732f436f6c6f722d3200"
        let ours = CSIWriter.namedGradient(
            name: "AppIcon_Assets/Gradient-1",
            body: NamedGradientBody(stopColorNames: ["AppIcon_Assets/Color-2"]))
        #expect(ours.map { String(format: "%02x", $0) }.joined() == apple)
    }

    // MARK: - Bitmap layers (actool 27.3, Xcode 27C47; x86sim/x86sim#774)

    /// A white circle on blue without a fill of its own, compiled by actool
    /// 27.3 as SVG and as PNG: the SVG layer takes the blue in dark, the
    /// bitmap keeps its own pixels. The same held for light gray, pale pink
    /// and yellow PNGs, antialiased or hard-edged, with alpha or opaque, and
    /// for gray + alpha and RGB PNG files.
    @Test("An unfilled bitmap layer keeps its pixels in dark, an SVG layer takes the light fill", arguments: [
        ("circle.svg", true), ("circle.SVG", true), ("circle.png", false), ("circle.PNG", false),
    ])
    func bitmapLayerWithoutFill(image: String, taken: Bool) throws {
        let m = try C.parseModel([
            "fill": ["solid": "display-p3:0.00000,0.00000,1.00000,1.00000"],
            "groups": [["layers": [["image-name": image, "name": "circle"]]]],
        ])
        let light = C.backgroundFill(m, appearance: nil)
        #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: true) == (taken ? light : nil))
        #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: false) == nil)
    }

    /// A bitmap layer with a plain fill of its own still goes by that fill
    /// (actool 27.3: a white PNG with a white fill takes the blue in dark, an
    /// orange PNG with a white fill too).
    @Test("A filled bitmap layer gives way by its fill, as an SVG one")
    func bitmapLayerWithFill() throws {
        let m = try C.parseModel([
            "fill": ["solid": "display-p3:0.00000,0.00000,1.00000,1.00000"],
            "groups": [["layers": [["image-name": "circle.png", "name": "circle",
                                    "fill": ["solid": "display-p3:1.00000,1.00000,1.00000,1.00000"]]]]],
        ])
        let light = C.backgroundFill(m, appearance: nil)
        #expect(C.automaticDarkFill(m, layer: m.groups[0].layers[0], lightShape: false) == light)
    }

    /// BitmapLayers.icon (an orange PNG, a white PNG, the white PNG with a
    /// white fill, on blue) as actool 27.3 compiles it: in dark only the
    /// filled layer has a fill (the blue); the gray PNG is stored as 'GA8 '
    /// in gray gamma 22, the orange one as ARGB in sRGB.
    @Test("Bitmap layers in the compiled icon: dark fills and pixel formats as actool 27.3")
    func bitmapLayersCompiled() throws {
        let fixtures = Bundle.module.url(forResource: "IconFill", withExtension: nil, subdirectory: "Fixtures")!
        let result = try C.compile(input: .init(
            name: "AppIcon", directory: fixtures.appendingPathComponent("BitmapLayers.icon"), idioms: ["iphone"]))
        var colors: [String: ColorBody] = [:]
        var bitmaps: [String: BitmapBody] = [:]
        var fills: [String: String?] = [:]
        for rendition in result.renditions {
            switch rendition.body {
            case .color(let body): colors[rendition.name] = body
            case .bitmap(let body) where rendition.name.hasPrefix("AppIcon_Assets/"): bitmaps[rendition.name] = body
            case .iconGroup(let body) where rendition.appearance == .dark:
                fills[rendition.name] = try #require(body.layers.first).fillName
            default: break
            }
        }
        #expect(fills.count == 3)
        #expect(fills["AppIcon/Orange"] == .some(nil))
        #expect(fills["AppIcon/White"] == .some(nil))
        let filled = try #require(fills["AppIcon/Filled"] ?? nil)
        #expect(colors[filled]?.components == [0, 0, 1, 1])

        let white = try #require(bitmaps["AppIcon_Assets/white"])
        #expect(white.pixelFormat == .gray8)
        #expect(white.colorSpaceID == 2)
        #expect(white.pixelsBGRA.count == 64 * 64 * 2)
        // The center is white and opaque, a corner clear
        let center = (32 * 64 + 32) * 2
        #expect(Array(white.pixelsBGRA[center..<center + 2]) == [255, 255])
        #expect(Array(white.pixelsBGRA[0..<2]) == [0, 0])
        let orange = try #require(bitmaps["AppIcon_Assets/orange"])
        #expect(orange.pixelFormat == .bgra8)
        #expect(orange.colorSpaceID == 1)
    }

    // MARK: - A group's values per appearance (actool 27.3)

    @Test("The flat icon composites groups in their own appearance", arguments: [
        (#"{"opacity":0.5}"#, Appearance.tinted, 53),
        (#"{"blend-mode":"multiply"}"#, .tinted, 0),
        (#"{"blend-mode":"multiply","opacity":0.5}"#, .tinted, 0),
        (#"{"blend-mode":"screen"}"#, .tinted, 105),
        (#"{"blend-mode":"lighten"}"#, .tinted, 105),
        (#"{"hidden-specializations":[{"appearance":"dark","value":true}]}"#, .dark, 34),
        (#"{"hidden-specializations":[{"appearance":"dark","value":true}]}"#, .tinted, 105),
    ])
    func flatGroup(keys: String, appearance: Appearance, center: Int) throws {
        var group = try #require(try JSONSerialization.jsonObject(with: Data(keys.utf8)) as? [String: Any])
        group["layers"] = [["image-name": "shape.svg", "glass": false, "fill": ["solid": "srgb:0.8,0.3,0.2,1"]]]
        group["shadow"] = ["kind": "none", "opacity": 0]
        group["translucency"] = ["enabled": false, "value": 0]
        let model = try C.parseModel(["groups": [group], "fill": ["solid": "srgb:0.2,0.6,0.4,1"]])
        let image = C.LoadedImage(width: 1024, height: 1024,
                                  pixels: Array(repeating: C.Pixel(r: 255, g: 255, b: 255, a: 255), count: 1024 * 1024))
        let bgra = C.render(model: model, images: ["shape.svg": image], appearance: appearance)
        let i = (512 * 1024 + 512) * 4
        #expect(bgra[i..<(i + 3)].allSatisfy { abs(Int($0) - center) <= 1 }, "\(bgra[i..<(i + 3)])")
    }

    @Test("A group that is hidden outright or has no visible layer is absent from every stack")
    func hiddenGroup() throws {
        let model = try C.parseModel(["groups": [
            ["hidden": true, "layers": [["image-name": "unused.svg"]]],
            ["layers": [["image-name": "unused.svg", "hidden": true]]],
            ["layers": [["image-name": "unused.svg", "hidden": true], ["image-name": "shape.svg"]]],
        ]])
        #expect(model.groups.map { $0.layers.map(\.imageName) } == [["shape.svg"]])
    }

    static let groupRows: [(String, [String])] = [
        (#"{"translucency": {"enabled": true, "value": 0.5}}"#, ["0.5 3 0.5 0 0 1 1 1", "0.5 3 0.5 0 0 1 1 1", "0.5 3 0.5 0 0 1 1 1"]),
        (#"{"shadow": {"kind": "neutral", "opacity": 0.5}}"#, ["0.3 3 0.5 0 0 1 1 1", "0.3 3 0.5 0 0 1 1 1", "0.3 3 0.5 0 0 1 1 1"]),
        (#"{"shadow": {"kind": "none", "opacity": 0.7}}"#, ["0.3 0 0.7 0 0 1 1 1", "0.3 0 0.7 0 0 1 1 1", "0.3 0 0.7 0 0 1 1 1"]),
        (#"{"shadow": {"kind": "neutral", "opacity": 0.7}}"#, ["0.3 3 0.7 0 0 1 1 1", "0.3 3 0.7 0 0 1 1 1", "0.3 3 0.7 0 0 1 1 1"]),
        (#"{"shadow": {"kind": "layer-color", "opacity": 0.7}}"#, ["0.3 2 0.7 0 0 1 1 1", "0.3 2 0.7 0 0 1 1 1", "0.3 2 0.7 0 0 1 1 1"]),
        (#"{"shadow": {"kind": "neutral", "opacity": 0.5}, "shadow-specializations": [{"appearance": "dark", "value": {"kind": "layer-color", "opacity": 0.8}}]}"#,
         ["0.3 3 0.5 0 0 1 1 1", "0.3 3 0.5 0 0 1 1 1", "0.3 3 0.5 0 0 1 1 1"]),
        (#"{"shadow-specializations": [{"value": {"kind": "layer-color", "opacity": 0.3}}, {"appearance": "dark", "value": {"kind": "none", "opacity": 0.8}}]}"#,
         ["0.3 2 0.3 0 0 1 1 1", "0.3 0 0.8 0 0 1 1 1", "0.3 2 0.3 0 0 1 1 1"]),
        (#"{"translucency": {"enabled": false, "value": 0.6}}"#, ["0 3 0.5 0 0 1 1 1", "0 3 0.5 0 0 1 1 1", "0 3 0.5 0 0 1 1 1"]),
        (#"{"translucency-specializations": [{"appearance": "dark", "value": {"enabled": true, "value": 0.6}}]}"#,
         ["0.3 3 0.5 0 0 1 1 1", "0.6 3 0.5 0 0 1 1 1", "0.3 3 0.5 0 0 1 1 1"]),
        (#"{"translucency-specializations": [{"appearance": "tinted", "value": {"enabled": true, "value": 0.6}}]}"#,
         ["0.3 3 0.5 0 0 1 1 1", "0.3 3 0.5 0 0 1 1 1", "0.6 3 0.5 0 0 1 1 1"]),
        (#"{"translucency-specializations": [{"value": {"enabled": false, "value": 0.2}}, {"appearance": "dark", "value": {"enabled": true, "value": 0.6}}]}"#,
         ["0 3 0.5 0 0 1 1 1", "0.6 3 0.5 0 0 1 1 1", "0 3 0.5 0 0 1 1 1"]),
        (#"{"blur-material-specializations": [{"value": 0.5}, {"appearance": "dark", "value": 0.8}]}"#,
         ["0.3 3 0.5 0.5 0 1 1 1", "0.3 3 0.5 0.8 0 1 1 1", "0.3 3 0.5 0.5 0 1 1 1"]),
        (#"{"blur-material-specializations": [{"appearance": "dark", "value": 0.8}]}"#,
         ["0.3 3 0.5 0 0 1 1 1", "0.3 3 0.5 0.8 0 1 1 1", "0.3 3 0.5 0 0 1 1 1"]),
        (#"{"blur-material": null}"#, ["0.3 3 0.5 0 0 1 1 1", "0.3 3 0.5 0 0 1 1 1", "0.3 3 0.5 0 0 1 1 1"]),
        // Opacity, blend mode (CGBlendMode), specular and hidden: the stack's entry for the group
        (#"{"opacity": 0.5}"#, ["0.3 3 0.5 0 0 0.5 1 1", "0.3 3 0.5 0 0 0.5 1 1", "0.3 3 0.5 0 0 0.5 1 1"]),
        (#"{"blend-mode": "multiply"}"#, ["0.3 3 0.5 0 1 1 1 1", "0.3 3 0.5 0 1 1 1 1", "0.3 3 0.5 0 1 1 1 1"]),
        (#"{"specular": false}"#, ["0.3 3 0.5 0 0 1 0 1", "0.3 3 0.5 0 0 1 0 1", "0.3 3 0.5 0 0 1 0 1"]),
        (#"{"specular-specializations": [{"appearance": "dark", "value": false}]}"#,
         ["0.3 3 0.5 0 0 1 1 1", "0.3 3 0.5 0 0 1 0 1", "0.3 3 0.5 0 0 1 1 1"]),
        // Hidden in dark: opacity 0 there, and its layers without lighting
        (#"{"hidden-specializations": [{"appearance": "dark", "value": true}]}"#,
         ["0.3 3 0.5 0 0 1 1 1", "0.3 3 0.5 0 0 0 1 0", "0.3 3 0.5 0 0 1 1 1"]),
    ]

    /// The g-* probes: a white circle on blue in a group with these keys,
    /// compiled by actool 27.3, and its icon stacks' values for the group in
    /// light, dark and tinted: translucency, shadow style and opacity, blur,
    /// blend mode, opacity, specular; then the lighting of its layer. A
    /// missing shadow is neutral at 0.5, a missing translucency 0.3; a plain
    /// "shadow" wins over shadow-specializations; an appearance without an
    /// entry or a default takes the missing value.
    @Test("A group's values per appearance as actool 27.3", arguments: groupRows)
    func groupValues(keys: String, expected: [String]) throws {
        var group = try #require(try JSONSerialization.jsonObject(with: Data(keys.utf8)) as? [String: Any])
        group["layers"] = [["image-name": "circle.svg", "name": "circle"]]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Group-\(UUID().uuidString).icon")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(##"<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024"><circle cx="512" cy="512" r="400" fill="#ffffff"/></svg>"##.utf8)
            .write(to: folder.appendingPathComponent("Assets/circle.svg"))
        let icon: [String: Any] = ["fill": Self.blueFill, "groups": [group], "supported-platforms": ["squares": "shared"]]
        try JSONSerialization.data(withJSONObject: icon).write(to: folder.appendingPathComponent("icon.json"))
        let result = try C.compile(input: .init(name: "AppIcon", directory: folder, idioms: ["iphone"]))
        func text(_ v: Float) -> String { v == v.rounded() ? String(Int(v)) : String(v) }
        var values: [String: String] = [:]
        var lighting: [String: Bool] = [:]
        for rendition in result.renditions {
            let appearance = rendition.appearance?.value ?? ""
            switch rendition.body {
            case .iconImageStack(let body):
                let g = try #require(body.children.last)
                values[appearance] = "\(text(g.translucency)) \(g.shadowStyle) \(text(g.shadowOpacity)) \(text(g.blurStrength)) "
                    + "\(g.blendMode) \(text(g.opacity)) \(g.specular ? 1 : 0)"
            case .iconGroup(let body): lighting[appearance] = try #require(body.layers.first).hasLighting
            default: break
            }
        }
        for (appearance, lit) in lighting { values[appearance]? += lit ? " 1" : " 0" }
        #expect([values["light"], values["dark"], values["tinted"]] == expected)
    }

    // MARK: - A layer's image per appearance (actool 27.3)

    /// The le-image-* and dark-image-* probes: a layer with a white and an
    /// orange SVG circle in its image-name-specializations on blue, compiled
    /// by actool 27.3. Each appearance shows its own image, else the default;
    /// a light entry is for light alone. The dark layer gives way by the dark
    /// image's shape.
    @Test("A layer's image-name-specializations give each appearance its image", arguments: [
        (#"[{"value": "white.svg"}, {"appearance": "light", "value": "orange.svg"}]"#,
         ["light": "orange", "dark": "white", "tinted": "white"], true),
        (#"[{"value": "white.svg"}, {"appearance": "dark", "value": "orange.svg"}]"#,
         ["light": "white", "dark": "orange", "tinted": "white"], false),
        (#"[{"value": "white.svg"}, {"appearance": "dark", "value": "other.svg"}]"#,
         ["light": "white", "dark": "other", "tinted": "white"], true),
    ])
    func layerAppearanceImages(specializations: String, expected: [String: String], darkTakesBlue: Bool) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Images-\(UUID().uuidString).icon")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (file, color) in [("white", "#ffffff"), ("orange", "#ff8000"), ("other", "#ffffff")] {
            try Data(##"<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024"><circle cx="512" cy="512" r="400" fill="\##(color)"/></svg>"##.utf8)
                .write(to: folder.appendingPathComponent("Assets/\(file).svg"))
        }
        let icon: [String: Any] = [
            "fill": Self.blueFill,
            "groups": [["layers": [["name": "shape", "image-name-specializations": try Self.json(specializations)]],
                        "shadow": ["kind": "neutral", "opacity": 0.5], "translucency": ["enabled": true, "value": 0.5]]],
            "supported-platforms": ["squares": "shared"],
        ]
        try JSONSerialization.data(withJSONObject: icon).write(to: folder.appendingPathComponent("icon.json"))
        let result = try C.compile(input: .init(name: "AppIcon", directory: folder, idioms: ["iphone"]))
        let stems = Dictionary(uniqueKeysWithValues: ["white", "orange", "other"].map { (FacetKeys.identifier("AppIcon_Assets/\($0)"), $0) })
        var images: [String: String] = [:]
        var darkFill: String?
        for rendition in result.renditions {
            guard case .iconGroup(let body) = rendition.body, let layer = body.layers.first else { continue }
            let appearance = try #require(rendition.appearance).value
            images[appearance] = stems[layer.imageIdentifier]
            if appearance == "dark" { darkFill = layer.fillName }
        }
        #expect(images == expected)
        #expect((darkFill != nil) == darkTakesBlue)
    }

    /// dark-glass-dark as actool 27.3 compiles it: a layer's glass is read
    /// per appearance; a dark entry of false takes the lighting off the dark
    /// layer only.
    @Test("A layer's glass-specializations give each appearance its lighting", arguments: [
        (#"{"glass-specializations": [{"value": true}, {"appearance": "dark", "value": false}]}"#,
         ["light": true, "dark": false, "tinted": true]),
        (#"{"glass": false}"#, ["light": false, "dark": false, "tinted": false]),
    ])
    func layerAppearanceGlass(keys: String, expected: [String: Bool]) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Glass-\(UUID().uuidString).icon")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(##"<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024"><circle cx="512" cy="512" r="400" fill="#ffffff"/></svg>"##.utf8)
            .write(to: folder.appendingPathComponent("Assets/circle.svg"))
        var layer = try #require(try Self.json(keys) as? [String: Any])
        layer["image-name"] = "circle.svg"
        layer["name"] = "circle"
        let icon: [String: Any] = ["fill": Self.blueFill, "groups": [["layers": [layer]]], "supported-platforms": ["squares": "shared"]]
        try JSONSerialization.data(withJSONObject: icon).write(to: folder.appendingPathComponent("icon.json"))
        let result = try C.compile(input: .init(name: "AppIcon", directory: folder, idioms: ["iphone"]))
        var lighting: [String: Bool] = [:]
        for rendition in result.renditions {
            guard case .iconGroup(let body) = rendition.body else { continue }
            lighting[try #require(rendition.appearance).value] = try #require(body.layers.first).hasLighting
        }
        #expect(lighting == expected)
    }

    // MARK: - System presets as a layer's fill (actool 27.3)

    /// The preset-layer-* probes, a white SVG circle on blue whose layer is
    /// filled with system-light or system-dark, as actool 27.3 compiles them:
    /// the layer refers to the preset's own facet ("<icon>_Assets/system-dark"),
    /// as a background with that preset does, and no Gradient-N is written.
    @Test("A layer filled with a system preset refers to the preset's facet", arguments: [
        (#"{"fill": "system-dark"}"#, false, ["light": "system-dark", "dark": "system-dark", "tinted": "system-dark"]),
        (#"{"fill": "system-light"}"#, true, ["light": "system-light", "dark": "system-light", "tinted": "system-light"]),
        (#"{"fill-specializations": [{"value": {"solid": "display-p3:1.00000,1.00000,1.00000,1.00000"}}, {"appearance": "dark", "value": "system-dark"}]}"#,
         false, ["light": "Color-5", "dark": "system-dark", "tinted": "Color-5"]),
        (#"{"fill-specializations": [{"value": "system-light"}, {"appearance": "dark", "value": "system-dark"}]}"#,
         false, ["light": "system-light", "dark": "system-dark", "tinted": "system-light"]),
    ])
    func presetLayerFill(layer: String, automaticBackground: Bool, expected: [String: String]) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PresetLayer-\(UUID().uuidString).icon")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(##"<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024"><circle cx="512" cy="512" r="400" fill="#ffffff"/></svg>"##.utf8)
            .write(to: folder.appendingPathComponent("Assets/shape.svg"))
        var shape = try #require(JSONSerialization.jsonObject(with: Data(layer.utf8)) as? [String: Any])
        shape["image-name"] = "shape.svg"
        shape["name"] = "shape"
        let icon: [String: Any] = [
            "fill": automaticBackground ? "automatic" as Any : ["solid": "display-p3:0.00000,0.00000,1.00000,1.00000"],
            "groups": [["layers": [shape], "shadow": ["kind": "neutral", "opacity": 0.5],
                        "translucency": ["enabled": true, "value": 0.5]]],
            "supported-platforms": ["squares": "shared"],
        ]
        try JSONSerialization.data(withJSONObject: icon).write(to: folder.appendingPathComponent("icon.json"))
        let result = try C.compile(input: .init(name: "AppIcon", directory: folder, idioms: ["iphone"]))
        var fills: [String: String] = [:]
        var gradients: [String] = []
        for rendition in result.renditions {
            switch rendition.body {
            case .iconGroup(let body):
                let appearance = try #require(rendition.appearance)
                let name = try #require(body.layers.first?.fillName)
                fills[appearance.value] = String(name.dropFirst("AppIcon_Assets/".count))
            case .namedGradient: gradients.append(rendition.name)
            default: break
            }
        }
        #expect(fills == expected)
        #expect(!gradients.contains { $0.contains("/Gradient-") })
    }
}
