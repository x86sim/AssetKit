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

    @Test("A plain layer fill gives way in dark, opaque for a solid background")
    func plainLayerFill() throws {
        let half = ["solid": "display-p3:0.90000,0.10000,0.10000,0.50000"]
        let withFill = try Self.model(fill: half, layerFill: Self.ringGradient)
        #expect(withFill.groups[0].layers[0].plainFill)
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
        ("srgb:0.20200,0.20200,0.20200,1.00000", true),
        ("srgb:0.40500,0.00000,0.00000,1.00000", false),
        ("srgb:0.40600,0.00000,0.00000,1.00000", true),
        ("srgb:0.00000,0.33000,0.00000,1.00000", false),
        ("srgb:0.00000,0.34000,0.00000,1.00000", true),
        ("srgb:0.00000,0.00000,0.41600,1.00000", false),
        ("srgb:0.00000,0.00000,0.42000,1.00000", true),
        ("gray:0.20000,1.00000", false),
        ("gray:0.20200,1.00000", true),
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

        // A layer's own automatic gradient is not read (no actool oracle for it).
        let layer = try Self.model(fill: nil, layerFill: ["automatic-gradient": "srgb:0.12549,0.25098,0.37647,1.00000"])
        #expect(C.resolveFill(layer.groups[0].layers[0].fills, appearance: nil) == nil)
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
}
