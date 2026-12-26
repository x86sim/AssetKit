import Foundation
import PNG

/// Compiles an Icon Composer `.icon` bundle (icon.json + Assets/ layer
/// images) into the layered rendition set Apple actool 27.0 emits: named
/// colors, named gradients, one image rendition per layer bitmap, one group
/// rendition per (group, appearance), one icon image stack per appearance,
/// the per-appearance pre-rendered 1024 px icon bitmaps, and the MultiSized
/// containers (IceCubesApp `AppIcon.icon` oracle).
///
/// The pre-rendered bitmaps follow IconRendering's RenderBox display list (GlassRender): the
/// background fill, per-group shadows, blur material, translucency, glass glow and highlights,
/// the chiclet rim, and the tinted appearance as monochrome content over black.
public enum IconComposerCompiler {
    public struct Input: Sendable {
        /// Icon name without the .icon extension (the --app-icon value).
        public var name: String
        /// The .icon bundle directory.
        public var directory: URL
        /// actool's --target-device values.
        public var idioms: [String]
        /// actool's --platform value. `macosx` compiles the macOS icon set:
        /// flat icon images at 16 to 1024 pt for the system appearance,
        /// an `.icns`, and the CFBundleIconFile/CFBundleIconName plist keys.
        public var platform: String

        public init(name: String, directory: URL, idioms: [String], platform: String = "iphoneos") {
            self.name = name
            self.directory = directory
            self.idioms = idioms
            self.platform = platform
        }
    }

    struct Result: Sendable {
        var renditions: [Rendition]
        var appIconBundle: AppIconBundle
    }

    // MARK: - icon.json model

    /// An Icon Composer color: COLR color-space code + components.
    struct IconColor: Hashable {
        /// 1 sRGB, 2 gray gamma 22, 3 Display P3, 4 extended sRGB, 6 extended gray.
        var colorSpaceID: UInt8
        var components: [Double]
        /// The components as icon.json writes them, when rounding them to
        /// three decimals changed them: actool stores the rounded ones but
        /// decides on these (`lightness`). Not part of the color's identity.
        var written: [Double]? = nil

        static func == (a: Self, b: Self) -> Bool { a.colorSpaceID == b.colorSpaceID && a.components == b.components }
        func hash(into h: inout Hasher) {
            h.combine(colorSpaceID)
            h.combine(components)
        }
    }

    /// A linear gradient's axis in unit coordinates (icon.json "orientation"); top to bottom when unset.
    struct GradientAxis: Hashable {
        var start = (x: 0.5, y: 0.0)
        var stop = (x: 0.5, y: 1.0)
        static let vertical = GradientAxis()
        static func == (a: Self, b: Self) -> Bool { a.start == b.start && a.stop == b.stop }
        func hash(into h: inout Hasher) { h.combine([start.x, start.y, stop.x, stop.y]) }
    }

    /// A resolved fill: a color, two stop colors (a linear gradient), or
    /// Icon Composer's automatic gradient from one color.
    enum Fill: Hashable {
        case solid(IconColor)
        case gradient(IconColor, IconColor, GradientAxis = .vertical)
        /// `{"automatic-gradient": color}`. actool 27.2 writes it as a named
        /// gradient with one stop (the source color); the system derives
        /// the shading at draw time.
        case automaticGradient(IconColor)
    }

    /// The three appearances actool compiles for an .icon app icon.
    static let appearances: [Appearance?] = [nil, .dark, .tinted]

    struct Layer {
        /// The light image; `imageName(_:)` has each appearance's.
        var imageName: String
        var darkImageName: String? = nil
        var tintedImageName: String? = nil
        var scale: Double
        var translation: (Double, Double)
        var fills: [[String: Any]]
        var blends: [[String: Any]]
        var opacities: [[String: Any]]
        /// glass-specializations, a plain "glass" as the default entry (`glass(_:)`).
        var glasses: [[String: Any]] = []
        /// An SVG layer in dark (stored as a vector); any other image is a bitmap.
        var vector: Bool { imageName(.dark).lowercased().hasSuffix(".svg") }

        /// Whether the layer is glass in an appearance (actool 27.3: a dark
        /// entry of false clears the layer's lighting in dark only).
        func glass(_ appearance: Appearance?) -> Bool {
            specializedValue(glasses, appearance: appearance) as? Bool ?? true
        }

        func imageName(_ appearance: Appearance?) -> String {
            switch appearance {
            case .dark: darkImageName ?? imageName
            case .tinted: tintedImageName ?? imageName
            default: imageName
            }
        }
    }

    struct Group {
        var layers: [Layer]
        var scale: Double
        var translation: (Double, Double)
        /// Specializations, the plain key's value first when there is one
        /// (`resolveShadow`, `resolveBlur`, `resolveTranslucency`).
        var shadows: [[String: Any]]
        var blurs: [[String: Any]]
        var translucency: [[String: Any]]
        var opacities: [[String: Any]] = []
        var blends: [[String: Any]] = []
        var speculars: [[String: Any]] = []
        var hiddens: [[String: Any]] = []
        var lightings: [[String: Any]] = []
        /// The group's "name" in icon.json (Element X's "Background"): its facet is "<icon>/<name>"
        var name: String? = nil

        func hidden(_ appearance: Appearance?) -> Bool {
            specializedValue(hiddens, appearance: appearance) as? Bool == true
        }

        func opacity(_ appearance: Appearance?) -> Float {
            hidden(appearance) ? 0 : resolveOpacity(opacities, appearance: appearance)
        }

        func blendMode(_ appearance: Appearance?) -> UInt32 {
            blendModeWord(specializedValue(blends, appearance: appearance))
        }

        func specular(_ appearance: Appearance?) -> Bool {
            specializedValue(speculars, appearance: appearance) as? Bool ?? true
        }

        /// Whether each layer has glass edges of its own ("lighting" is
        /// "individual", the default) or the group's outline has ("combined").
        func lightsLayers(_ appearance: Appearance?) -> Bool {
            (specializedValue(lightings, appearance: appearance) as? String ?? "individual") == "individual"
        }
    }

    struct IconModel {
        var fills: [[String: Any]]       // top-level fill-specializations
        var groups: [Group]
    }

    enum IconComposerError: Error, CustomStringConvertible {
        case corruptJSON
        case nestedSVG

        var description: String {
            switch self {
            case .corruptJSON: "icon.json is not a JSON object"
            case .nestedSVG: "an SVG has more than \(SVGPaints.maximumDepth) elements inside each other"
            }
        }
    }

    static func jsonDoubles(_ value: Any?) -> [Double] {
        if let values = value as? [Double] { return values }
        if let values = value as? [NSNumber] { return values.map(\.doubleValue) }
        guard let values = value as? [Any] else { return [] }
        return values.compactMap { ($0 as? NSNumber)?.doubleValue }
    }

    /// A layer's image-name-specializations for one appearance: the
    /// appearance's entry, else the default one, the "square" idiom's first
    /// (iOS, iPadOS and macOS icons). A light entry is for light alone
    /// (actool 27.3 probes: `[{white}, {light: orange}]` is orange in light,
    /// white in dark and tinted; a list with only a light entry doesn't compile).
    static func imageName(_ specializations: Any?, appearance: Appearance? = nil) -> String {
        let entries = specializations as? [[String: Any]] ?? []
        let own = appearance == .dark ? "dark" : appearance == .tinted ? "tinted" : "light"
        for name in [own, nil] {
            let matching = entries.filter { $0["appearance"] as? String == name }
            if let entry = matching.first(where: { $0["idiom"] as? String == "square" })
                ?? matching.first(where: { $0["idiom"] == nil }) {
                return entry["value"] as? String ?? ""
            }
        }
        return ""
    }

    static func parseModel(_ json: [String: Any]) throws -> IconModel {
        var groups: [Group] = []
        for group in json["groups"] as? [[String: Any]] ?? [] {
            guard group["hidden"] as? Bool != true else { continue }
            let groupPosition = group["position"] as? [String: Any] ?? [:]
            let groupTranslation = jsonDoubles(groupPosition["translation-in-points"])
            var layers: [Layer] = []
            for layer in group["layers"] as? [[String: Any]] ?? [] {
                guard layer["hidden"] as? Bool != true else { continue }
                let position = layer["position"] as? [String: Any] ?? [:]
                let translation = jsonDoubles(position["translation-in-points"])
                var opacities = layer["opacity-specializations"] as? [[String: Any]] ?? []
                if opacities.isEmpty, let opacity = layer["opacity"] {
                    opacities = [["value": opacity]]
                }
                // A plain fill wins over fill-specializations, here as for the icon
                let fills = layer["fill"].map { [["value": $0]] } ?? layer["fill-specializations"] as? [[String: Any]] ?? []
                var blends = layer["blend-mode-specializations"] as? [[String: Any]] ?? []
                if let mode = layer["blend-mode"] as? String, !blends.contains(where: { $0["appearance"] == nil }) {
                    blends.insert(["value": mode], at: 0)
                }
                let plainImage = layer["image-name"] as? String
                let images = layer["image-name-specializations"]
                layers.append(Layer(
                    imageName: plainImage ?? imageName(images),
                    darkImageName: plainImage ?? imageName(images, appearance: .dark),
                    tintedImageName: plainImage ?? imageName(images, appearance: .tinted),
                    scale: (position["scale"] as? NSNumber)?.doubleValue ?? 1,
                    translation: (translation.first ?? 0, translation.count > 1 ? translation[1] : 0),
                    fills: fills,
                    blends: blends,
                    opacities: opacities,
                    glasses: layer["glass"].map { [["value": $0]] }
                        ?? layer["glass-specializations"] as? [[String: Any]] ?? []))
            }
            // actool drops hidden layers first, then what has become an empty
            // group, and only then names the groups.
            guard !layers.isEmpty else { continue }
            // A plain "shadow" wins over shadow-specializations (actool 27.3)
            let shadows = group["shadow"].map { [["value": $0]] }
                ?? group["shadow-specializations"] as? [[String: Any]] ?? []
            let blurs = group["blur-material"].map { [["value": $0]] }
                ?? group["blur-material-specializations"] as? [[String: Any]] ?? []
            func specializations(_ key: String) -> [[String: Any]] {
                group[key].map { [["value": $0]] } ?? group["\(key)-specializations"] as? [[String: Any]] ?? []
            }
            var translucency = group["translucency-specializations"] as? [[String: Any]] ?? []
            if translucency.isEmpty, let direct = group["translucency"] as? [String: Any] {
                translucency = [["value": direct]]
            }
            groups.append(Group(
                layers: layers,
                scale: (groupPosition["scale"] as? NSNumber)?.doubleValue ?? 1,
                translation: (groupTranslation.first ?? 0, groupTranslation.count > 1 ? groupTranslation[1] : 0),
                shadows: shadows,
                blurs: blurs,
                translucency: translucency,
                opacities: specializations("opacity"),
                blends: specializations("blend-mode"),
                speculars: specializations("specular"),
                hiddens: specializations("hidden"),
                lightings: specializations("lighting"),
                name: group["name"] as? String))
        }
        // A plain fill is the light background (`backgroundFill` has the dark
        // one), and wins over fill-specializations: actool 27.3 reads only the
        // fill of an icon with both, dark entry included.
        let fills = json["fill"].map { [["value": $0]] } ?? json["fill-specializations"] as? [[String: Any]] ?? []
        return IconModel(fills: fills, groups: groups)
    }

    // MARK: - Colors and fills

    /// Parses "srgb:r,g,b,a" / "display-p3:r,g,b,a" into raw Icon Composer
    /// color components (no conversion — colors are stored in their own
    /// space, exactly as the oracle shows: a display-p3 stop stays a p3
    /// COLR rendition). The five names below are the ones actool 27.3 reads;
    /// an icon with another one (linear-srgb, extended-display-p3, "sRGB")
    /// doesn't compile there. Extended colors keep components outside 0...1.
    static func parseColor(_ string: String) -> IconColor? {
        let parts = string.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let written = parts[1].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        let values = written.map { ($0 * 1000).rounded() / 1000 }
        // "gray:white,alpha" has two components (Signal's tinted fills: actool 27.2 keeps them as gray colors)
        let space: UInt8
        switch (parts[0], values.count) {
        case ("srgb", 4): space = 1
        case ("display-p3", 4): space = 3
        case ("gray", 2): space = 2
        case ("extended-srgb", 4): space = 4
        case ("extended-gray", 2): space = 6
        default: return nil
        }
        return IconColor(colorSpaceID: space, components: values, written: written == values ? nil : written)
    }

    /// Preset fills, decoded from the oracle's Named Gradient + Color
    /// renditions (FINDINGS 29): system-light = white to 92.5% gray,
    /// system-dark = 0.192 to 0.078 gray (top to bottom).
    static func presetFill(_ name: String) -> Fill? {
        switch name {
        case "system-light":
            return .gradient(IconColor(colorSpaceID: 2, components: [1, 1]),
                             IconColor(colorSpaceID: 2, components: [0.925, 1]))
        case "system-dark":
            return .gradient(IconColor(colorSpaceID: 2, components: [0.192, 1]),
                             IconColor(colorSpaceID: 2, components: [0.078, 1]))
        default:
            return nil
        }
    }

    /// Extended-gray white: Color-1 of every icon, and the light background
    /// of an icon.json without any fill.
    static let white = IconColor(colorSpaceID: 6, components: [1, 1])

    /// The dark fill of its own in an icon's or a layer's fill-specializations:
    /// the dark entry, unless that is "automatic" (actool 27.3 probes). Without
    /// one the icon's dark background is the automatic one, and a layer may
    /// take the light fill in dark (`automaticDarkFill`).
    static func ownDarkFill(_ fills: [[String: Any]]) -> Any? {
        let value = fills.first { $0["appearance"] as? String == "dark" }?["value"]
        return value as? String == "automatic" ? nil : value
    }

    /// The background fill of one appearance (actool 27.0, macosx and
    /// iphoneos oracles): the resolved fill; else system-dark in dark, white
    /// for an icon.json without a light fill, system-light for "automatic".
    /// The automatic dark background is system-dark whatever the light fill
    /// is, except for a solid one with alpha 0 (Icon Composer's clear
    /// background): actool keeps it clear in every appearance. The tinted
    /// background is the light one, whatever tinted entry there is (actool
    /// 27.3 probes).
    static func backgroundFill(_ model: IconModel, appearance: Appearance?) -> Fill {
        if appearance == .tinted { return backgroundFill(model, appearance: nil) }
        if appearance == .dark, ownDarkFill(model.fills) == nil {
            let light = backgroundFill(model, appearance: nil)
            if case .solid(let color) = light, color.components.last == 0 { return light }
            return presetFill("system-dark")!
        }
        if let fill = resolveFill(model.fills, appearance: appearance) { return fill }
        if appearance == .dark { return presetFill("system-dark")! }
        return specializedValue(model.fills, appearance: nil) == nil ? .solid(white) : presetFill("system-light")!
    }

    /// A dark layer's fill when the dark background is automatic (the icon
    /// has no dark fill of its own, and the light one isn't clear): the light
    /// background fill, unless that fill is dark (`isDark`: a white shape on
    /// black stays white). An SVG layer without a fill takes it when its shape
    /// is light. A bitmap layer without a fill never does, whatever its pixels
    /// (actool 27.3: white, light gray and pale PNGs, antialiased or not, with
    /// alpha or opaque, keep their own pixels in dark; the same white circle
    /// as SVG takes the fill). A layer with a fill of its own, plain or in
    /// fill-specializations, takes it when it has no dark fill of its own and
    /// its fill is light (`isLight`), whatever its shape or image kind: white
    /// gives way, orange stays. The fill tested is the one dark falls back
    /// on, the unqualified one, else the light one. A dark opacity or blend
    /// mode entry keeps the layer as it is, even with the light value; a dark
    /// image, glass or hidden entry doesn't (actool 27.3 probes). What the
    /// layer gets is the background with its own fill's alpha (`withAlpha`).
    /// nil: the layer keeps its own dark fill.
    static func automaticDarkFill(_ model: IconModel, layer: Layer, lightShape: Bool) -> Fill? {
        func hasDarkEntry(_ specializations: [[String: Any]]) -> Bool {
            specializations.contains { $0["appearance"] as? String == "dark" }
        }
        guard ownDarkFill(model.fills) == nil, ownDarkFill(layer.fills) == nil,
              !hasDarkEntry(layer.opacities), !hasDarkEntry(layer.blends) else { return nil }
        // A fill that isn't read ("automatic", an automatic gradient) goes by the shape
        let own = resolveFill(layer.fills, appearance: .dark)
        if let own {
            guard isLight(own) else { return nil }
        } else {
            guard layer.vector, lightShape else { return nil }
        }
        let light = backgroundFill(model, appearance: nil)
        guard backgroundFill(model, appearance: .dark) != light, !isDark(light) else { return nil }
        return own.map { withAlpha(light, alpha(of: $0)) } ?? light
    }

    /// A fill's alpha as a layer passes it on in dark: a gradient's is its
    /// first stop's (actool 27.3: white at 0.5 to light blue at 0.25 gives
    /// blue at 0.5).
    static func alpha(of fill: Fill) -> Double {
        switch fill {
        case .solid(let color), .automaticGradient(let color), .gradient(let color, _, _): color.components.last ?? 1
        }
    }

    /// The fill with every color at this alpha (actool 27.3: white at 0.5 on
    /// blue gives blue at 0.5, white on red at 0.5 gives red at 1, white at
    /// 0.5 on a gradient or an automatic gradient gives a new one of its
    /// colors at 0.5).
    static func withAlpha(_ fill: Fill, _ alpha: Double) -> Fill {
        func set(_ color: IconColor) -> IconColor {
            var color = color
            color.components[color.components.count - 1] = alpha
            return color
        }
        switch fill {
        case .solid(let color): return .solid(set(color))
        case .automaticGradient(let color): return .automaticGradient(set(color))
        case .gradient(let top, let bottom, let axis): return .gradient(set(top), set(bottom), axis)
        }
    }

    /// A color's HSL lightness in Display P3, (max + min) / 2, in Double as
    /// actool compares it, of the color as written: actool 27.3 takes Display
    /// P3 gray 0.19996 as dark and 0.84996 as not light, though it stores
    /// both to three decimals (0.2 and 0.85). Other colors, including grays,
    /// go through the bounded Display P3 conversion, so the negative green
    /// component of pure sRGB blue contributes zero.
    static func lightness(_ color: IconColor) -> Double {
        let c = color.written ?? color.components
        if color.colorSpaceID == 3 { return (max(c[0], c[1], c[2]) + min(c[0], c[1], c[2])) / 2 }
        let srgb = IconColor(colorSpaceID: 1, components: c.count == 2 ? [c[0], c[0], c[0], 1] : c)
        let p = GlassRender.p3(srgb)
        return (Double(GlassRender.sat(max(p.0, p.1, p.2))) + Double(GlassRender.sat(min(p.0, p.1, p.2)))) / 2
    }

    /// Whether a light background is too dark for a dark layer to take
    /// (actool 27.3 probes): its lightness is below 0.2. Gray 0.198 and red
    /// 0.39 are dark, gray 0.2 and red 0.4 are not. A gradient has the mean
    /// lightness of its two stops; alpha doesn't count. Double decides the
    /// colors on the boundary: 0.29 + 0.11 comes out under 0.4 (dark),
    /// 0.3 + 0.1 doesn't. sRGB gray 0.2 is dark, as for actool; 0.201 is not.
    static func isDark(_ fill: Fill) -> Bool {
        switch fill {
        case .solid(let color), .automaticGradient(let color): return lightness(color) < 0.2
        case .gradient(let top, let bottom, _): return (lightness(top) + lightness(bottom)) / 2 < 0.2
        }
    }

    /// Whether a layer's own fill is light enough to give way to the light
    /// background in dark (actool 27.3 probes): its lightness is 0.85 or more.
    /// Gray 0.849 and (1, 0.68, 0.68) stay, gray 0.85 and (1, 0.7, 0.7) give
    /// way; yellow (1, 1, 0) stays, however bright. Of a gradient both stops
    /// must be light: white to gray 0.849 stays. Alpha doesn't count.
    static func isLight(_ fill: Fill) -> Bool {
        func light(_ color: IconColor) -> Bool { lightness(color) >= 0.85 }
        switch fill {
        case .solid(let color), .automaticGradient(let color): return light(color)
        case .gradient(let top, let bottom, _): return light(top) && light(bottom)
        }
    }

    /// Resolves a fill for one appearance. "automatic" uses the unqualified
    /// fill (Alt1 dark stores the default white). No unqualified fill means
    /// no overlay (IceCubes front dark). An `automatic-gradient` is a one-stop
    /// gradient of its color, the background's (actool 27.2 oracle) as a
    /// layer's (actool 27.3 probes: a Gradient-N facet of the color, light by
    /// the color's lightness).
    static func resolveFill(_ specializations: [[String: Any]], appearance: Appearance?) -> Fill? {
        guard let value = specializedValue(specializations, appearance: appearance, lightFallback: true)
        else { return nil }
        if let name = value as? String {
            if name == "automatic" {
                guard appearance != nil else { return nil }
                return resolveFill(specializations, appearance: nil)
            }
            return presetFill(name)
        }
        guard let dict = value as? [String: Any] else { return nil }
        if let solid = dict["solid"] as? String {
            return parseColor(solid).map { Fill.solid($0) }
        }
        if let stops = dict["linear-gradient"] as? [String], stops.count >= 2,
           let top = parseColor(stops[0]), let bottom = parseColor(stops[1]) {
            var axis = GradientAxis.vertical
            if let o = dict["orientation"] as? [String: Any] {
                func point(_ key: String, _ d: (x: Double, y: Double)) -> (x: Double, y: Double) {
                    let p = o[key] as? [String: Any]
                    return ((p?["x"] as? NSNumber)?.doubleValue ?? d.x, (p?["y"] as? NSNumber)?.doubleValue ?? d.y)
                }
                axis = GradientAxis(start: point("start", axis.start), stop: point("stop", axis.stop))
            }
            return Fill.gradient(top, bottom, axis)
        }
        if let color = dict["automatic-gradient"] as? String {
            return parseColor(color).map { Fill.automaticGradient($0) }
        }
        return nil
    }

    /// The specialization list's value for one appearance (actool 27.3
    /// probes): the entry for that appearance, else the one without an
    /// appearance key. Light (nil) reads the "light" entry. Dark and tinted
    /// fall back on the light entry last for a fill (`lightFallback`): a
    /// layer with only a light white fill is white in every appearance. An
    /// opacity, blend mode or translucency doesn't: there the light entry is
    /// for light alone, and dark and tinted take the built-in default.
    static func specializedValue(
        _ specializations: [[String: Any]], appearance: Appearance?, lightFallback: Bool = false
    ) -> Any? {
        func entry(_ name: String?) -> [String: Any]? {
            specializations.first { $0["appearance"] as? String == name }
        }
        let own = appearance == .dark ? "dark" : appearance == .tinted ? "tinted" : "light"
        return (entry(own) ?? entry(nil) ?? (lightFallback ? entry("light") : nil))?["value"]
    }

    static func resolveOpacity(_ specializations: [[String: Any]], appearance: Appearance?) -> Float {
        guard let value = specializedValue(specializations, appearance: appearance) else { return 1 }
        return (value as? NSNumber)?.floatValue ?? 1
    }

    /// Resolves the translucency value for one appearance: enabled ? value : 0.
    /// A group without one, or without an entry for the appearance and a
    /// default, has 0.3 (actool 27.3 probes).
    static func resolveTranslucency(_ specializations: [[String: Any]], appearance: Appearance?) -> Float {
        guard let dict = specializedValue(specializations, appearance: appearance) as? [String: Any] else { return 0.3 }
        guard let value = dict["value"] as? Double else { return 0 }
        return (dict["enabled"] as? Bool ?? true) ? Float(value) : 0
    }

    /// A group's shadow in one appearance as the icon stack stores it: style
    /// 3 for "neutral", 2 for "layer-color", 0 for "none", and the opacity,
    /// kept for "none" too. A group without one, or without an entry for the
    /// appearance and a default, has a neutral shadow at 0.5 (actool 27.3
    /// probes).
    static func resolveShadow(_ specializations: [[String: Any]], appearance: Appearance?)
        -> (style: UInt32, opacity: Float, kind: String) {
        guard let shadow = specializedValue(specializations, appearance: appearance) as? [String: Any] else {
            return (3, 0.5, "neutral")
        }
        let kind = shadow["kind"] as? String ?? ""
        let style: UInt32 = switch kind { case "neutral": 3; case "none": 0; default: 2 }
        return (style, (shadow["opacity"] as? NSNumber)?.floatValue ?? 0, kind)
    }

    /// A blend mode's number, as CGBlendMode numbers them (actool 27.3: a
    /// layer's lighten is 5, a group's multiply 1); normal for an unknown one.
    static func blendModeWord(_ value: Any?) -> UInt32 {
        let modes = ["normal", "multiply", "screen", "overlay", "darken", "lighten", "color-dodge", "color-burn",
                     "soft-light", "hard-light", "difference", "exclusion", "hue", "saturation", "color", "luminosity"]
        guard let name = value as? String else { return 0 }
        if let index = modes.firstIndex(of: name) { return UInt32(index) }
        return ["plus-darker": 26, "plus-lighter": 27][name] ?? 0
    }

    /// A group's blur material in one appearance; none (0) without an entry
    /// for it and a default, or for a null one (actool 27.3 probes).
    static func resolveBlur(_ specializations: [[String: Any]], appearance: Appearance?) -> Float {
        (specializedValue(specializations, appearance: appearance) as? NSNumber)?.floatValue ?? 0
    }
    // MARK: - Rendering

    /// Straight-alpha 8-bit pixel of a decoded layer image.
    struct Pixel {
        var r: UInt8 = 0, g: UInt8 = 0, b: UInt8 = 0, a: UInt8 = 0
    }

    static let canvasSide = 1024

    struct LoadedImage {
        var width: Int
        var height: Int
        var pixels: [Pixel]
        /// An SVG whose colors are all light (`SVGPaints`); a bitmap never is.
        var lightShape = false
        var tintedPixels: [Pixel]?
        var drawing: SVGPaints.Drawing?
        /// What the glass and a fill for the layer cover, an unpainted interior
        /// included: with a drawing as vectors, else as pixels.
        var shape: SVGPaints.Drawing?
        var mask: [UInt8]?
        /// The size of the pixels, if not that of the image.
        var raster: (Int, Int)?
    }

    static func decodePNG(_ bytes: Data) throws -> LoadedImage {
        struct Bytestream: PNG.BytestreamSource {
            var bytes: [UInt8]
            var offset: Int = 0
            mutating func read(count: Int) -> [UInt8]? {
                guard offset + count <= bytes.count else { return nil }
                defer { offset += count }
                return Array(bytes[offset..<offset + count])
            }
        }
        var stream = Bytestream(bytes: [UInt8](bytes))
        let image = try PNG.Image.decompress(stream: &stream)
        let rgba = image.unpack(as: PNG.RGBA<UInt8>.self)
        return LoadedImage(width: image.size.x, height: image.size.y, pixels: rgba.map { Pixel(r: $0.r, g: $0.g, b: $0.b, a: $0.a) })
    }

    /// The pixels are only needed where the vectors aren't drawn without librsvg.
    /// `scale` is how much larger the layer is on the canvas. RenderBox draws an
    /// SVG at that size, so librsvg does too instead of enlarging a small image.
    static func loadSVG(_ data: Data, scale: Double = 1, needsTint: Bool = true, needsPixels: Bool = true) throws -> LoadedImage {
        let svg = SVGPaints.layer(data)
        guard !svg.isTooDeep else { throw IconComposerError.nestedSVG }
        // librsvg reports an error for more than 32767 pixels.
        let size = svg.size.clamped(lowerBound: .one, upperBound: .init(repeating: 0x1p20)).rounded(.toNearestOrAwayFromZero)
        guard needsPixels || svg.drawing == nil else {
            return LoadedImage(width: Int(size.x), height: Int(size.y), pixels: [], lightShape: svg.light,
                               drawing: svg.drawing, shape: svg.shape)
        }
        // There is little to gain far beyond the size of the canvas.
        let limit = Double(max(2048, size.max())), drawn = SIMD2<Double>(size) * (scale > 0 ? min(scale, 0x1p40) : 1)
        let raster = (drawn * min(1, limit / drawn.max())).rounded(.toNearestOrAwayFromZero).clamped(lowerBound: .one, upperBound: .init(repeating: limit))
        func rasterize(_ source: Data) throws -> LoadedImage {
            let png = try RsvgConvertRasterizer()
                .rasterize(svgData: source, pixelWidth: UInt32(raster.x), pixelHeight: UInt32(raster.y))
            return try decodePNG(png)
        }
        var image = try rasterize(svg.raster)
        image.raster = (image.width, image.height)
        (image.width, image.height) = (Int(size.x), Int(size.y))
        image.lightShape = svg.light
        image.drawing = svg.drawing
        image.shape = svg.shape
        image.mask = try svg.mask.map { try rasterize($0).pixels.map(\.a) }
        if needsTint, let tinted = svg.tinted { image.tintedPixels = try rasterize(tinted).pixels }
        return image
    }

    /// Image pixels times scale, centered, plus layer and group translation. Origin is floored:
    /// half-pixel translations in AppIconAlternate2 land on the assetutil LayerPosition.
    static func placedRect(image: LoadedImage, layer: Layer, group: Group) -> (ox: Int, oy: Int, w: Int, h: Int) {
        let s = layer.scale * group.scale
        // The catalog has 32 bits for each of them.
        func pixels(_ value: Double) -> Int { Int(max(-0x1p31, min(0x1p31 - 1, value))) }
        let w = max(1, pixels((Double(image.width) * s).rounded()))
        let h = max(1, pixels((Double(image.height) * s).rounded()))
        let tx = layer.translation.0 * group.scale + group.translation.0
        let ty = layer.translation.1 * group.scale + group.translation.1
        let ox = pixels(((Double(canvasSide - w) / 2) + tx).rounded(.down))
        let oy = pixels(((Double(canvasSide - h) / 2) + ty).rounded(.down))
        return (ox, oy, w, h)
    }

    /// Renders the 1024 px pre-render for one appearance as opaque BGRA, following
    /// IconRendering's display list (GlassRender).
    static func render(model: IconModel, images: [String: LoadedImage], appearance: Appearance?) -> [UInt8] {
        GlassRender.render(model: model, images: images, appearance: appearance).bgra
    }

    // MARK: - Compilation

    static func compile(input: Input) throws -> Result {
        let jsonURL = input.directory.appendingPathComponent("icon.json")
        guard let json = try JSONSerialization.jsonObject(with: Data(contentsOf: jsonURL)) as? [String: Any] else {
            throw IconComposerError.corruptJSON
        }
        let model = try parseModel(json)
        let assets = input.directory.appendingPathComponent("Assets")

        // Decode every referenced layer image once.
        var images: [String: LoadedImage] = [:]
        var svgSources: [String: Data] = [:]
        let tintSources = Set(model.groups.flatMap(\.layers).compactMap { layer in
            resolveFill(layer.fills, appearance: .tinted) == nil ? layer.imageName(.tinted) : nil
        })
        /// The largest scale any layer shows an image at.
        var scales: [String: Double] = [:]
        for group in model.groups {
            for layer in group.layers {
                for name in appearances.map({ layer.imageName($0) }) { scales[name] = max(scales[name] ?? 0, layer.scale * group.scale) }
            }
        }
        for group in model.groups {
            for layer in group.layers {
                for imageName in appearances.map({ layer.imageName($0) }) where images[imageName] == nil {
                    let url = assets.appendingPathComponent(imageName)
                    let data = try Data(contentsOf: url)
                    if imageName.lowercased().hasSuffix(".svg") {
                        svgSources[imageName] = data
                        images[imageName] = try loadSVG(data, scale: scales[imageName] ?? 1, needsTint: tintSources.contains(imageName),
                                                        needsPixels: false)
                    } else {
                        images[imageName] = try decodePNG(data)
                    }
                }
            }
        }

        func facetStem(_ imageName: String) -> String {
            (imageName as NSString).deletingPathExtension
        }

        // Color-1 is the extended-gray white. Backgrounds are allocated in
        // appearance order; a custom light fill is Gradient-1 and a layer
        // gradient after both backgrounds is Gradient-3.
        var colors: [IconColor] = [white]
        var colorNames: [IconColor: String] = [white: "\(input.name)_Assets/Color-1"]
        func colorSlot(_ c: IconColor) -> String {
            if let known = colorNames[c] { return known }
            colors.append(c)
            let name = "\(input.name)_Assets/Color-\(colors.count)"
            colorNames[c] = name
            return name
        }

        var gradientFacets: [(facet: String, stops: [IconColor], axis: GradientAxis)] = []
        func presetSlot(_ preset: String) -> String {
            let fill = presetFill(preset)!
            if case .gradient(let top, let bottom, _) = fill {
                if let known = gradientFacets.first(where: { $0.stops == [top, bottom] })?.facet {
                    return known
                }
                _ = colorSlot(top)
                _ = colorSlot(bottom)
                let facet = "\(input.name)_Assets/\(preset)"
                gradientFacets.append((facet, [top, bottom], .vertical))
                return facet
            }
            fatalError("preset fills are gradients")
        }

        var fillNames: [Fill: String] = [:]
        func fillSlot(_ fill: Fill) -> String {
            if let known = fillNames[fill] { return known }
            let name: String
            switch fill {
            case .solid(let c):
                name = colorSlot(c)
            case .gradient(let top, let bottom, let axis):
                _ = colorSlot(top)
                _ = colorSlot(bottom)
                name = "\(input.name)_Assets/Gradient-\(gradientFacets.count + 1)"
                gradientFacets.append((name, [top, bottom], axis))
            case .automaticGradient(let color):
                _ = colorSlot(color)
                name = "\(input.name)_Assets/Gradient-\(gradientFacets.count + 1)"
                gradientFacets.append((name, [color], .vertical))
            }
            fillNames[fill] = name
            return name
        }

        // Backgrounds in appearance order, then layer fills. A custom light
        // fill is Gradient-1 and replaces system-light; a later layer gradient
        // is Gradient-3 because system-dark still occupies a slot.
        // A fill equal to a preset gradient uses the preset's facet, a layer's
        // too (actool 27.3: a layer filled with system-light refers to
        // "<icon>_Assets/system-light", not a Gradient-N).
        func namedFillSlot(_ fill: Fill) -> String {
            for preset in ["system-light", "system-dark"] where fill == presetFill(preset) {
                let name = presetSlot(preset)
                fillNames[fill] = name
                return name
            }
            return fillSlot(fill)
        }
        func backgroundSlot(_ appearance: Appearance?) -> String {
            namedFillSlot(backgroundFill(model, appearance: appearance))
        }
        let backgroundNames = appearances.map { backgroundSlot($0) }


        // Layer fills, in traversal order (group, layer, appearance).
        for group in model.groups {
            for layer in group.layers {
                for appearance in appearances {
                    if let fill = resolveFill(layer.fills, appearance: appearance) {
                        _ = namedFillSlot(fill)
                    }
                }
            }
        }

        func fillName(_ layer: Layer, _ appearance: Appearance?) -> String? {
            resolveFill(layer.fills, appearance: appearance).map { fillNames[$0]! }
        }
        func blendWord(_ layer: Layer, _ appearance: Appearance?) -> UInt32 {
            blendModeWord(specializedValue(layer.blends, appearance: appearance))
        }

        // The single layer image rendition, shared by every group.
        var imageRenditions: [Rendition] = []
        var imageIdentifiers: [String: UInt16] = [:]
        for imageName in images.keys.sorted() {
            let stem = facetStem(imageName)
            let facet = "\(input.name)_Assets/\(stem)"
            imageIdentifiers[stem] = FacetKeys.identifier(facet)
            if let svg = svgSources[imageName] {
                // Apple stores Icon Composer SVG layers as scale-free vectors
                // (CSI name image.svg, 0x0). A raster here makes assetutil SIGSEGV.
                imageRenditions.append(Rendition(
                    name: facet, idiom: .universal, scale: .x1, appearance: nil,
                    iconComposerSource: true,
                    body: .preservedSource(PreservedSourceBody(
                        format: .svg(preservesVector: true), sourceData: svg, renditionName: "image.svg"))))
            } else {
                let image = images[imageName]!
                var body = BitmapBody(
                    width: UInt32(image.width), height: UInt32(image.height),
                    pixelsBGRA: premultipliedBGRA(image), colorSpaceID: 1, kind: .image,
                    renditionName: "image.png")
                // actool 27.3 stores a bitmap whose pixels are all gray (R = G = B,
                // opaque or not) as 8-bit gray + alpha in gray gamma 22 ('GA8 ',
                // color space 2), a colored one as ARGB in sRGB.
                if let gray = PNGSource.grayAlpha(premultipliedBGRA: body.pixelsBGRA) {
                    body.pixelsBGRA = gray
                    body.pixelFormat = .gray8
                    body.colorSpaceID = 2
                }
                imageRenditions.append(Rendition(
                    name: facet, idiom: .universal, scale: .x1, appearance: nil,
                    iconComposerSource: true, body: .bitmap(body)))
            }
        }

        // Groups, one rendition per (group, appearance). Group facet names:
        // "AppIcon/Group", then "AppIcon/Group 2", "AppIcon/Group 3", ...
        var groupRenditions: [Rendition] = []
        var groupFacets: [(facet: String, identifier: UInt16, group: Group)] = []
        for (index, group) in model.groups.enumerated() {
            let facet = group.name.map { "\(input.name)/\($0)" }
                ?? (index == 0 ? "\(input.name)/Group" : "\(input.name)/Group \(index + 1)")
            groupFacets.append((facet, FacetKeys.identifier(facet), group))
            for appearance in appearances {
                let layers = group.layers.reversed().map { layer -> IconGroupLayer in
                    let image = images[layer.imageName(appearance)]!
                    let rect = placedRect(image: image, layer: layer, group: group)
                    var name = fillName(layer, appearance)
                    if appearance == .dark, let inherited = automaticDarkFill(
                        model, layer: layer, lightShape: image.lightShape) {
                        name = namedFillSlot(inherited)
                    }
                    return IconGroupLayer(
                        imageFacetName: "",
                        imageIdentifier: imageIdentifiers[facetStem(layer.imageName(appearance))] ?? 0,
                        positionX: Int32(rect.ox),
                        positionY: Int32(rect.oy),
                        width: UInt32(rect.w), height: UInt32(rect.h),
                        blendMode: blendWord(layer, appearance),
                        opacity: resolveOpacity(layer.opacities, appearance: appearance),
                        fillName: name,
                        hasLighting: layer.glass(appearance) && !group.hidden(appearance))
                }
                groupRenditions.append(Rendition(
                    name: facet, idiom: .universal, scale: .x1,
                    appearance: appearance == nil ? .light : appearance,
                    iconComposerSource: true,
                    body: .iconGroup(IconGroupBody(layers: layers, csiName: "IconGroup"))))

            }
        }

        // The icon image stack, one rendition per appearance. Children: the
        // background gradient, then the groups in reverse json order
        // (topmost first — oracle order for two groups).
        var stackRenditions: [Rendition] = []
        for (appearance, backgroundName) in zip(appearances, backgroundNames) {
            let backgroundIdentifier = FacetKeys.identifier(backgroundName)
            // A solid background is a color facet (part 217), else a gradient (247).
            let solid = if case .solid = backgroundFill(model, appearance: appearance) { true } else { false }
            var children = [IconStackChild(
                part: solid ? RenditionKey.Part.color.rawValue : 247, identifier: backgroundIdentifier,
                blurStrength: 0, translucency: 0, shadowStyle: 0, shadowOpacity: 0)]
            for groupFacet in groupFacets.reversed() {
                let group = groupFacet.group
                let shadow = resolveShadow(group.shadows, appearance: appearance)
                children.append(IconStackChild(
                    part: 246, identifier: groupFacet.identifier,
                    blurStrength: resolveBlur(group.blurs, appearance: appearance),
                    translucency: resolveTranslucency(group.translucency, appearance: appearance),
                    shadowStyle: shadow.style,
                    shadowOpacity: shadow.opacity,
                    blendMode: group.blendMode(appearance),
                    opacity: group.opacity(appearance),
                    specular: group.specular(appearance),
                    lightsLayers: group.lightsLayers(appearance)))
            }
            stackRenditions.append(Rendition(
                name: input.name, idiom: .universal, scale: .x1,
                appearance: appearance == nil ? .light : appearance,
                iconComposerSource: true,
                body: .iconImageStack(IconImageStackBody(
                    canvasSide: UInt32(canvasSide), children: children,
                    csiName: "\(input.name).iconstack"))))
        }

        // Pre-rendered icons per appearance, keyed per idiom, plus the
        // MultiSized containers.
        // macOS renders its own flat icon set (compileMacIcons): no iOS
        // per-idiom pre-renders, so no render pass here.
        let idioms = input.platform == "macosx" ? [] : input.idioms.map { Idiom(rawValue: $0) ?? .universal }
        var iconRenditions: [Rendition] = []
        var lightPixels: [UInt8] = []
        var distances = IconDistance.Cache()
        for appearance in input.platform == "macosx" ? [] : appearances {
            let rendered = GlassRender.render(model: model, images: images, appearance: appearance, distances: &distances)
            let pixels = rendered.bgra
            if appearance == nil { lightPixels = pixels }
            let renditionTag = renditionUUIDTag(name: input.name, appearance: appearance, pixels: pixels)
            var body = BitmapBody(
                width: UInt32(canvasSide), height: UInt32(canvasSide),
                pixelsBGRA: pixels, colorSpaceID: 1, kind: .appIcon,
                renditionName: "\(input.name)1024x1024_\(appearanceNameTag(appearance))_\(renditionTag).png")
            if rendered.gray16 != nil, let gray = PNGSource.grayAlpha(premultipliedBGRA: pixels) {
                body.pixelsBGRA = gray
                body.pixelFormat = .gray8
                body.colorSpaceID = 2
            }
            for idiom in idioms {
                iconRenditions.append(Rendition(
                    name: input.name, idiom: idiom, scale: .x1,
                    appearance: appearance,
                    iconComposerSource: true, iconIndex: 1,
                    body: .bitmap(body)))
                if let gray16 = rendered.gray16 {
                    var wide = body
                    wide.pixelsBGRA = gray16
                    wide.pixelFormat = .gray16
                    wide.colorSpaceID = 6
                    iconRenditions.append(Rendition(
                        name: input.name, idiom: idiom, scale: .x1,
                        appearance: appearance, gamut: .displayP3,
                        iconComposerSource: true, iconIndex: 1, body: .bitmap(wide)))
                }
            }
        }
        var multiSizedRenditions: [Rendition] = []
        for idiom in idioms {
            multiSizedRenditions.append(Rendition(
                name: input.name, idiom: idiom, scale: .x1,
                body: .multiSized(MultiSizedBody(sizes: [.init(pointWidth: 1024, pointHeight: 1024, iconIndex: 1)]))))
        }

        // Colors and gradients.
        var colorRenditions: [Rendition] = []
        for (index, color) in colors.enumerated() {
            colorRenditions.append(Rendition(
                name: "\(input.name)_Assets/Color-\(index + 1)", idiom: .universal, scale: .x1,
                iconComposerSource: true,
                body: .color(ColorBody(
                    components: color.components.map { Double(Float($0)) },
                    colorSpaceID: color.colorSpaceID))))
        }
        var gradientRenditions: [Rendition] = []
        for gradient in gradientFacets {
            gradientRenditions.append(Rendition(
                name: gradient.facet, idiom: .universal, scale: .x1,
                iconComposerSource: true,
                body: .namedGradient(NamedGradientBody(
                    stopColorNames: gradient.stops.map { colorNames[$0]! },
                    start: (Float(gradient.axis.start.x), Float(gradient.axis.start.y)),
                    stop: (Float(gradient.axis.stop.x), Float(gradient.axis.stop.y))))))
        }

        if input.platform == "macosx" {
            return try compileMacIcons(
                input: input, model: model, images: images,
                otherRenditions: colorRenditions + gradientRenditions + imageRenditions
                    + groupRenditions + stackRenditions)
        }

        // Order the rendition list by rendition-key bytes: the CARWriter
        // writes rendition data blocks in list order, and the oracle's block
        // order is the key-sorted order.
        let renditions = (colorRenditions + gradientRenditions + imageRenditions
            + multiSizedRenditions + iconRenditions + groupRenditions + stackRenditions)
            .sorted { a, b in
                let ka = RenditionKey(rendition: a).encode(format: v1KeyFormat)
                let kb = RenditionKey(rendition: b).encode(format: v1KeyFormat)
                return BOMTree.byteCompare(ka, kb) < 0
            }

        // App icon bundle: loose home-screen PNGs from the light render and
        // Apple's .icon partial-plist shape (no top-level CFBundleIconName).
        var loose: [LooseFile] = []
        let lightRGBA = stride(from: 0, to: lightPixels.count, by: 4).map {
            PNG.RGBA(lightPixels[$0 + 2], lightPixels[$0 + 1], lightPixels[$0], lightPixels[$0 + 3])
        }
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("iconcomposer-\(UUID().uuidString)")
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scratch) }
        for (points, scale, suffix) in [(60, 2, "60x60@2x.png"), (76, 2, "76x76@2x~ipad.png")] {
            let file = "\(input.name)\(suffix)"
            guard idioms.contains(points == 60 ? .iphone : .ipad) else { continue }
            let side = points * scale
            let down = downsampleRGBA(lightRGBA, from: canvasSide, to: side)
            let image = PNG.Image(
                packing: down, size: (side, side),
                layout: .init(format: .rgba8(palette: [], fill: nil)))
            let path = scratch.appendingPathComponent(file).path
            try image.compress(path: path, level: 9)
            loose.append(LooseFile(name: file, data: try Data(contentsOf: URL(fileURLWithPath: path))))
        }
        let iphoneIcons = idioms.contains(.iphone) ? ["\(input.name)60x60"] : []
        let ipadIcons = idioms.contains(.ipad) ? ["\(input.name)60x60", "\(input.name)76x76"] : []
        var additions: [String: any Sendable] = [
            "CFBundleIcons": [
                "CFBundlePrimaryIcon": [
                    "CFBundleIconFiles": iphoneIcons,
                    "CFBundleIconName": input.name,
                ] as [String: any Sendable],
            ],
        ]
        if !ipadIcons.isEmpty {
            additions["CFBundleIcons~ipad"] = [
                "CFBundlePrimaryIcon": [
                    "CFBundleIconFiles": ipadIcons,
                    "CFBundleIconName": input.name,
                ] as [String: any Sendable],
            ]
        }
        let bundle = AppIconBundle(
            primaryIconName: input.name,
            infoPlistAdditions: additions,
            looseFiles: loose)

        return Result(renditions: renditions, appIconBundle: bundle)
    }

    /// macOS: the flat icon images Finder and the Dock draw (actool 27.0
    /// macosx oracle). Seven Icon Image renditions for the system appearance
    /// only, 16 to 512 pt at 2x and 1024 pt at 1x, Icon Index 1 to 7; one
    /// MultiSized container listing the seven sizes; the `.icns`; and the
    /// flat CFBundleIconFile/CFBundleIconName keys. The dark and tinted
    /// looks come from the layered stack, as on Apple-built bundles.
    static func compileMacIcons(
        input: Input, model: IconModel, images: [String: LoadedImage], otherRenditions: [Rendition]
    ) throws -> Result {
        let straight = macIconCanvas(
            straightRGBA(fromPremultipliedBGRA: render(model: model, images: images, appearance: nil)))
        let light = premultipliedBGRA(fromStraightRGBA: straight)
        var downsampled: [Int: [PNG.RGBA<UInt8>]] = [:]
        func pixels(side: Int) -> [PNG.RGBA<UInt8>] {
            if let cached = downsampled[side] { return cached }
            let result = downsampleRGBA(straight, from: canvasSide, to: side)
            downsampled[side] = result
            return result
        }
        let sizes: [(points: Int, scale: Scale)] = [
            (16, .x2), (32, .x2), (64, .x2), (128, .x2), (256, .x2), (512, .x2), (1024, .x1),
        ]
        var icons: [Rendition] = []
        var sizeEntries: [MultiSizedBody.Size] = []
        for (index, size) in sizes.enumerated() {
            let side = size.points * size.scale.factor
            let bitmap = side == canvasSide ? light : premultipliedBGRA(fromStraightRGBA: pixels(side: side))
            icons.append(Rendition(
                name: input.name, idiom: .universal, scale: size.scale,
                appearance: nil,
                iconComposerSource: true, iconIndex: UInt16(index + 1),
                body: .bitmap(BitmapBody(
                    width: UInt32(side), height: UInt32(side),
                    pixelsBGRA: bitmap, colorSpaceID: 1, kind: .appIcon,
                    renditionName:
                        "\(input.name)\(size.points)x\(size.points)_NSAppearanceNameSystem_\(renditionUUIDTag(name: input.name, appearance: nil, pixels: bitmap)).png"))))
            sizeEntries.append(.init(
                pointWidth: UInt32(size.points), pointHeight: UInt32(size.points), iconIndex: UInt32(index + 1)))
        }
        let multiSized = Rendition(
            name: input.name, idiom: .universal, scale: .x1,
            body: .multiSized(MultiSizedBody(sizes: sizeEntries)))

        var pngs: [Int: Data] = [:]
        for side in [16, 32, 128, 256] {
            pngs[side] = try pngData(pixels(side: side), side: side)
        }
        let bundle = AppIconBundle(
            primaryIconName: input.name,
            infoPlistAdditions: [
                "CFBundleIconFile": input.name,
                "CFBundleIconName": input.name,
            ] as [String: any Sendable],
            looseFiles: [LooseFile(
                name: "\(input.name).icns",
                data: try IcnsWriter.write(iconName: input.name, pngs: pngs))])
        return Result(renditions: otherRenditions + icons + [multiSized], appIconBundle: bundle)
    }

    /// The macOS app icon on its 1024 px canvas, from the full-bleed design
    /// render: the design scaled to an 824 px body at (100, 100), a rounded
    /// rectangle with 186 px corners, over a black drop shadow (Gaussian,
    /// sigma 16, 8 px down, opacity 0.248). Fitted to actool 27.0's flat
    /// 1024 px icon: the body edge matches to under half a pixel on
    /// average. macOS before 26 draws these flat images as they are.
    static func macIconCanvas(_ design: [PNG.RGBA<UInt8>]) -> [PNG.RGBA<UInt8>] {
        let n = canvasSide, origin = 100, side = 824, radius = 186.0
        let body = downsampleRGBA(design, from: n, to: side)

        // Body coverage, 4x4 supersampled.
        var coverage = [Float](repeating: 0, count: side * side)
        let half = Double(side) / 2, inner = half - radius
        for y in 0..<side {
            for x in 0..<side {
                var hits = 0
                for sy in 0..<4 {
                    for sx in 0..<4 {
                        let px = abs(Double(x) + (Double(sx) + 0.5) / 4 - half) - inner
                        let py = abs(Double(y) + (Double(sy) + 0.5) / 4 - half) - inner
                        let qx = max(px, 0), qy = max(py, 0)
                        if qx * qx + qy * qy <= radius * radius { hits += 1 }
                    }
                }
                coverage[y * side + x] = Float(hits) / 16
            }
        }

        // Shadow: the coverage 8 px lower, blurred (separable Gaussian).
        var shadow = [Float](repeating: 0, count: n * n)
        for y in 0..<side {
            for x in 0..<side {
                shadow[(y + origin + 8) * n + x + origin] = coverage[y * side + x]
            }
        }
        let sigma: Float = 16, reach = 48
        let kernel = (-reach...reach).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
        let total = kernel.reduce(0, +)
        let weights = kernel.map { $0 / total }
        var pass = [Float](repeating: 0, count: n * n)
        for y in 0..<n {
            for x in 0..<n {
                var sum: Float = 0
                for k in -reach...reach where x + k >= 0 && x + k < n {
                    sum += shadow[y * n + x + k] * weights[k + reach]
                }
                pass[y * n + x] = sum
            }
        }
        for y in 0..<n {
            for x in 0..<n {
                var sum: Float = 0
                for k in -reach...reach where y + k >= 0 && y + k < n {
                    sum += pass[(y + k) * n + x] * weights[k + reach]
                }
                shadow[y * n + x] = sum * 0.248
            }
        }

        // Body over the black shadow, straight alpha.
        var out = [PNG.RGBA<UInt8>]()
        out.reserveCapacity(n * n)
        for y in 0..<n {
            for x in 0..<n {
                let bx = x - origin, by = y - origin
                var bodyAlpha: Float = 0
                var color = (r: Float(0), g: Float(0), b: Float(0))
                if bx >= 0, bx < side, by >= 0, by < side {
                    let p = body[by * side + bx]
                    bodyAlpha = coverage[by * side + bx] * Float(p.a) / 255
                    color = (Float(p.r), Float(p.g), Float(p.b))
                }
                let a = bodyAlpha + shadow[y * n + x] * (1 - bodyAlpha)
                func channel(_ c: Float) -> UInt8 {
                    a <= 0 ? 0 : UInt8(min(255, (c * bodyAlpha / a).rounded()))
                }
                out.append(PNG.RGBA(channel(color.r), channel(color.g), channel(color.b),
                                    UInt8(min(255, (a * 255).rounded()))))
            }
        }
        return out
    }

    /// Straight-alpha RGBA from premultiplied BGRA (the render's format).
    static func straightRGBA(fromPremultipliedBGRA bgra: [UInt8]) -> [PNG.RGBA<UInt8>] {
        stride(from: 0, to: bgra.count, by: 4).map { i in
            let a = Int(bgra[i + 3])
            func un(_ c: UInt8) -> UInt8 { a == 0 ? 0 : UInt8(min(255, Int(c) * 255 / a)) }
            return PNG.RGBA(un(bgra[i + 2]), un(bgra[i + 1]), un(bgra[i]), bgra[i + 3])
        }
    }

    /// Premultiplied BGRA (BitmapBody's format) from straight-alpha RGBA.
    static func premultipliedBGRA(fromStraightRGBA rgba: [PNG.RGBA<UInt8>]) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(rgba.count * 4)
        for p in rgba {
            let a = Int(p.a)
            out.append(UInt8(Int(p.b) * a / 255))
            out.append(UInt8(Int(p.g) * a / 255))
            out.append(UInt8(Int(p.r) * a / 255))
            out.append(p.a)
        }
        return out
    }

    static func pngData(_ rgba: [PNG.RGBA<UInt8>], side: Int) throws -> Data {
        let image = PNG.Image(
            packing: rgba, size: (side, side), layout: .init(format: .rgba8(palette: [], fill: nil)))
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("iconcomposer-\(UUID().uuidString).png").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        try image.compress(path: path, level: 9)
        return try Data(contentsOf: URL(fileURLWithPath: path))
    }

    static func appearanceNameTag(_ appearance: Appearance?) -> String {
        switch appearance {
        case .dark: return "UIAppearanceDark"
        case .tinted: return "ISAppearanceTintable"
        default: return "UIAppearanceAny"
        }
    }

    /// The RenditionName suffix in Apple's shape: UUID, process id, 64-bit
    /// counter. actool fills it with a fresh UUID, its pid and a clock value,
    /// so its own cars differ per compile (IceCubes oracle runs: pids 53704
    /// and 53930). We derive all three from the content instead, so the same
    /// inputs give a byte-identical car. The UUID bytes keep Apple's RFC-4122
    /// v4 shape (version nibble 4, variant 10xx): 98ff033's raw hash nibbles
    /// and per-rendition pid are the only untested deltas against the VALID
    /// 9f509fe car, so both now match actool's observable shape. The pid is
    /// one value per compile in actool (it is a process id), so it is a
    /// constant here.
    static func renditionUUIDTag(name: String, appearance: Appearance?, pixels: [UInt8]) -> String {
        func fnv1a(_ seed: UInt64) -> UInt64 {
            var h: UInt64 = 0xCBF2_9CE4_8422_2325 ^ seed
            for byte in name.utf8 { h = (h ^ UInt64(byte)) &* 0x100_0000_01B3 }
            for byte in appearanceNameTag(appearance).utf8 { h = (h ^ UInt64(byte)) &* 0x100_0000_01B3 }
            for byte in pixels { h = (h ^ UInt64(byte)) &* 0x100_0000_01B3 }
            return h
        }
        let a = fnv1a(1), b = fnv1a(2), c = fnv1a(3)
        var bytes = [UInt8]()
        for value in [a, b] {
            for shift in stride(from: 56, through: 0, by: -8) {
                bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(shift)))
            }
        }
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let hex = bytes.map { String(format: "%02X", $0) }.joined()
        let chars = Array(hex)
        let uuid = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(chars[$0]) }.joined(separator: "-")
        return "\(uuid)-\(53_704)-\(String(format: "%016llX", c >> 8))"
    }

    /// Premultiplied BGRA bytes for a decoded layer image (PNGSource's
    /// bitmap convention).
    static func premultipliedBGRA(_ image: LoadedImage) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(image.pixels.count * 4)
        for p in image.pixels {
            let a = Int(p.a)
            out.append(UInt8(Int(p.b) * a / 255))
            out.append(UInt8(Int(p.g) * a / 255))
            out.append(UInt8(Int(p.r) * a / 255))
            out.append(p.a)
        }
        return out
    }

    /// Area-average downsample of a square RGBA image, preserving alpha
    /// (premultiplied accumulate, then un-premultiply per target pixel).
    static func downsampleRGBA(
        _ src: [PNG.RGBA<UInt8>], from n: Int, to m: Int
    ) -> [PNG.RGBA<UInt8>] {
        var out: [PNG.RGBA<UInt8>] = []
        out.reserveCapacity(m * m)
        for y in 0..<m {
            let y0 = y * n / m, y1 = max(y0 + 1, (y + 1) * n / m)
            for x in 0..<m {
                let x0 = x * n / m, x1 = max(x0 + 1, (x + 1) * n / m)
                var r = 0, g = 0, b = 0, a = 0, count = 0
                for sy in y0..<y1 {
                    for sx in x0..<x1 {
                        let p = src[sy * n + sx], alpha = Int(p.a)
                        r += Int(p.r) * alpha; g += Int(p.g) * alpha; b += Int(p.b) * alpha
                        a += alpha; count += 1
                    }
                }
                let outAlpha = a / count
                // mean(premultiplied channel) / mean(alpha): straight color.
                // (Multiplying by 255 here saturated opaque content to white —
                // the all-white loose-PNG bug, reproduced in isolation.)
                let unpre: (Int) -> UInt8 = { channel in
                    outAlpha == 0 ? 0 : UInt8(min(255, (channel / count) / outAlpha))
                }
                out.append(PNG.RGBA(unpre(r), unpre(g), unpre(b), UInt8(outAlpha)))
            }
        }
        return out
    }
}
