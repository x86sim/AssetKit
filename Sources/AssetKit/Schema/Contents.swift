import Foundation

enum Idiom: String, Codable, Sendable, Hashable {
    case universal
    case iphone
    case ipad
    case mac
    case tv
    case watch
    case car
    case marketing = "ios-marketing"
    /// App Store slots of tvOS / watchOS sets (Top Shelf images, watch app icons), keyed as marketing
    case tvMarketing = "tv-marketing"
    case watchMarketing = "watch-marketing"
    /// visionOS image stack layers (solidimagestack Content.imageset; "reality" is the older name)
    case vision
    case reality

    var rawValueByte: UInt16 {
        switch self {
        case .universal: return 0
        case .iphone: return 1
        case .ipad: return 2
        case .tv: return 3
        case .car: return 4
        case .watch: return 5
        case .marketing, .tvMarketing, .watchMarketing: return 6
        case .mac: return 7
        case .vision, .reality: return 8
        }
    }
}

enum Scale: String, Codable, Sendable, Hashable {
    case x1 = "1x"
    case x2 = "2x"
    case x3 = "3x"

    var factor: Int {
        switch self {
        case .x1: return 1
        case .x2: return 2
        case .x3: return 3
        }
    }

    var rawValueByte: UInt16 { UInt16(factor) }
}

enum Gamut: String, Codable, Sendable, Hashable {
    case sRGB
    case displayP3 = "display-P3"

    /// CoreUI's per-rendition colorSpaceID (stored in the CSI header). Values
    /// derived from actool's reference Assets.car (Xcode 26 / CoreUI 970):
    /// sRGB renditions carry colorSpaceID=1, display-P3 carries 2.
    var colorSpaceID: UInt8 {
        switch self {
        case .sRGB: return 1
        case .displayP3: return 2
        }
    }

    /// Token used in the rendition key's appearance-adjacent slot. Distinct
    /// from `colorSpaceID` because CoreUI's KEYFORMAT no longer encodes
    /// display-gamut as a top-level key (the slot is gone in v1), but this
    /// value is retained for any internal callers that still distinguish.
    var rawValueByte: UInt16 {
        switch self {
        case .sRGB: return 0
        case .displayP3: return 1
        }
    }
}

struct Appearance: Codable, Sendable, Hashable {
    var appearance: String
    var value: String

    var darkLuminosity: Bool {
        appearance == "luminosity" && value == "dark"
    }

    var tintedLuminosity: Bool {
        appearance == "luminosity" && value == "tinted"
    }

    var lightLuminosity: Bool {
        appearance == "luminosity" && value == "light"
    }

    /// The id rendition keys carry in their `appearance` attribute, and the
    /// row this variant needs in APPEARANCEKEYS. Verified against the NNW
    /// single-size oracle car: dark icons key at 1 (UIAppearanceDark),
    /// tinted icons at 10 (ISAppearanceTintable). Icon Composer layered
    /// renditions key light variants explicitly at 4 (IceCubes oracle).
    var keyToken: UInt16? {
        if appearance == "contrast" {
            switch value {
            case "high": return AppearanceKeys.highContrastAny
            case "high-dark": return AppearanceKeys.highContrastDark
            case "high-light": return AppearanceKeys.highContrastLight
            default: return nil
            }
        }
        if darkLuminosity { return AppearanceKeys.dark }
        if tintedLuminosity { return AppearanceKeys.tintable }
        if lightLuminosity { return AppearanceKeys.light }
        return nil
    }

    /// The appearance an entry's "appearances" list keys: its luminosity, or with "contrast": "high" the
    /// increased-contrast variant of it (a synthetic "contrast" appearance "high", "high-dark", "high-light")
    static func resolve(_ list: [Appearance]?) -> Appearance? {
        guard let list else { return nil }
        let luminosity = list.first { $0.appearance == "luminosity" && $0.keyToken != nil }
        guard list.contains(where: { $0.appearance == "contrast" && $0.value == "high" }) else { return luminosity }
        switch luminosity?.value {
        case "dark": return Appearance(appearance: "contrast", value: "high-dark")
        case "light": return Appearance(appearance: "contrast", value: "high-light")
        default: return Appearance(appearance: "contrast", value: "high")
        }
    }

    static let dark = Appearance(appearance: "luminosity", value: "dark")
    static let light = Appearance(appearance: "luminosity", value: "light")
    static let tinted = Appearance(appearance: "luminosity", value: "tinted")
}

struct CatalogContents: Codable, Sendable {
    struct Info: Codable, Sendable {
        var version: Int
        var author: String

        init(version: Int, author: String) {
            self.version = version
            self.author = author
        }

        /// Apple's actool reads the info block loosely: exporters write the version as a string ("1", Zeplin) and
        /// may leave out the author; a Contents.json without it (Swiftfin's image stack layers) is read too
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let v = try? c.decode(Int.self, forKey: .version) {
                version = v
            } else {
                version = Int(try c.decode(String.self, forKey: .version)) ?? 1
            }
            author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        }
    }
    var info: Info?
}

/// `.symbolset` Contents.json: one symbol template SVG per entry.
struct SymbolSetContents: Codable, Sendable {
    struct Symbol: Codable, Sendable {
        var filename: String
        var idiom: Idiom?
    }
    var symbols: [Symbol]
    var info: CatalogContents.Info?
}

struct ImageSetContents: Codable, Sendable {
    /// `properties` block: `preserves-vector-representation` and
    /// `template-rendering-intent` drive how PDF sources are compiled.
    struct Properties: Codable, Sendable {
        var preservesVectorRepresentation: Bool?
        /// "template", "original", or "automatic" (Xcode's UI default is
        /// to omit the key, which behaves like "automatic").
        var templateRenderingIntent: String?

        enum CodingKeys: String, CodingKey {
            case preservesVectorRepresentation = "preserves-vector-representation"
            case templateRenderingIntent = "template-rendering-intent"
        }
    }

    struct Resizing: Codable, Sendable {
        struct Insets: Codable, Sendable {
            var top, left, bottom, right: UInt32?

            init(from decoder: any Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                top = try Resizing.pixels(values, .top)
                left = try Resizing.pixels(values, .left)
                bottom = try Resizing.pixels(values, .bottom)
                right = try Resizing.pixels(values, .right)
            }
        }
        struct Center: Codable, Sendable {
            var width, height: UInt32?
            var mode: String?

            /// actool keeps at least one pixel of the center.
            init(from decoder: any Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                width = try Resizing.pixels(values, .width, atLeast: 1)
                height = try Resizing.pixels(values, .height, atLeast: 1)
                mode = try? values.decode(String.self, forKey: .mode)
            }
        }

        /// A pixel count as actool 27.3 reads it (`integerValue`): cut to a whole number, also when it is written as
        /// text. Below `atLeast` it is that; without one a negative count throws, and the image compiles unsliced.
        private static func pixels<Key>(_ values: KeyedDecodingContainer<Key>, _ key: Key, atLeast: Int? = nil) throws -> UInt32? {
            guard values.contains(key) else { return nil }
            let number: Double
            if let text = try? values.decode(String.self, forKey: key) {
                number = Double((text as NSString).integerValue)
            } else {
                number = try values.decode(Double.self, forKey: key).rounded(.towardZero)
            }
            guard let count = UInt32(exactly: max(number, Double(atLeast ?? Int(Int32.min)))) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: values, debugDescription: "not a pixel count")
            }
            return count
        }

        var mode: String?
        var insets: Insets?
        var center: Center?

        enum CodingKeys: String, CodingKey {
            case mode, center
            case insets = "cap-insets"
        }

        /// Never throws: a part that can't be read (a negative inset, another
        /// type) is left out, and the image compiles unsliced.
        init(from decoder: any Decoder) {
            guard let values = try? decoder.container(keyedBy: CodingKeys.self) else { return }
            mode = try? values.decode(String.self, forKey: .mode)
            insets = try? values.decode(Insets.self, forKey: .insets)
            center = try? values.decode(Center.self, forKey: .center)
        }
    }

    struct Image: Codable, Sendable {
        var resizing: Resizing?
        var idiom: Idiom
        var scale: Scale?
        var filename: String?
        var appearances: [Appearance]?
        var displayGamut: Gamut?
        /// "left-to-right" / "right-to-left": the image is flippable for the other layout direction
        var languageDirection: String?

        enum CodingKeys: String, CodingKey {
            case resizing, idiom, scale, filename, appearances
            case displayGamut = "display-gamut"
            case languageDirection = "language-direction"
        }
    }
    var images: [Image]
    var properties: Properties?
    var info: CatalogContents.Info?
}

struct AppIconContents: Codable, Sendable {
    struct Image: Codable, Sendable {
        var idiom: Idiom
        var size: String
        var scale: Scale?
        var filename: String?
        var role: String?
        var subtype: String?
        var appearances: [Appearance]?

        var pointSize: (Double, Double)? {
            let parts = size.split(separator: "x")
            guard parts.count == 2,
                  let w = Double(parts[0]),
                  let h = Double(parts[1]) else { return nil }
            return (w, h)
        }
    }
    var images: [Image]
    var info: CatalogContents.Info?
}

struct ColorSetContents: Codable, Sendable {
    struct ColorEntry: Codable, Sendable {
        var idiom: Idiom
        var appearances: [Appearance]?
        var displayGamut: Gamut?
        var color: Color

        enum CodingKeys: String, CodingKey {
            case idiom, appearances, color
            case displayGamut = "display-gamut"
        }
    }

    struct Color: Codable, Sendable {
        /// Absent when the entry references a system color instead.
        var colorSpace: String?
        var components: Components?
        /// A system color name such as "labelColor" (Xcode: Content > System color).
        var reference: String?

        enum CodingKeys: String, CodingKey {
            case colorSpace = "color-space"
            case components, reference
        }

        struct Components: Codable, Sendable {
            var red: String?
            var green: String?
            var blue: String?
            /// Gray color spaces (`gray-gamma-22`, `extended-gray`) carry a
            /// single white level plus alpha instead of RGB.
            var white: String?
            var alpha: String?

            /// True when the entry is written in a gray color space (Xcode
            /// keys it on `white`, not `red`).
            var isGray: Bool { white != nil }

            /// `(white, alpha)` for gray spaces. Throws for RGB entries.
            func asGrayDoubles() throws -> (white: Double, alpha: Double) {
                guard let white, let alpha else {
                    throw XCAssetCompilerError.invalidColorComponent(
                        "gray components need white and alpha")
                }
                return (try parse(white), try parse(alpha))
            }

            /// `(r, g, b, a)` for RGB spaces. Throws for gray entries.
            func asRGBDoubles() throws -> (r: Double, g: Double, b: Double, a: Double) {
                guard let red, let green, let blue, let alpha else {
                    throw XCAssetCompilerError.invalidColorComponent(
                        "RGB components need red, green, blue and alpha")
                }
                return (try parse(red), try parse(green), try parse(blue), try parse(alpha))
            }

            /// Accepts Xcode's component forms: float ("0.500", "-0.100",
            /// extended values beyond [0,1] included), 8-bit hex ("0xFF")
            /// and 0-255 decimal ("255"). A decimal point means a direct
            /// float; a plain integer means the 0-255 form.
            ///
            /// actool parses every component string as a Float32 and widens
            /// to Double before any arithmetic (verified on the fraction
            /// oracle: "1.100" -> 1.100000023841858, "0.123" ->
            /// 0.12300000339746475) and divides integer forms by 255 in
            /// Double afterwards ("235" -> 235/255 = 0.9215686274509803,
            /// exact). Reproduce that order: quantize the parsed value
            /// first, divide later.
            func parse(_ s: String) throws -> Double {
                if s.hasPrefix("0x") || s.hasPrefix("0X") {
                    let hex = String(s.dropFirst(2))
                    guard let n = UInt8(hex, radix: 16) else {
                        throw XCAssetCompilerError.invalidColorComponent(s)
                    }
                    return Double(n) / 255
                }
                guard let n = Double(s) else {
                    throw XCAssetCompilerError.invalidColorComponent(s)
                }
                let widened = Double(Float(n))
                return s.contains(".") || s.contains("e") || s.contains("E") ? widened : widened / 255
            }
        }
    }

    var colors: [ColorEntry]
    var info: CatalogContents.Info?
}

/// tvOS `.brandassets` Contents.json: the app icon image stacks and Top
/// Shelf imagesets, each with a role.
struct BrandAssetsContents: Codable, Sendable {
    struct Asset: Codable, Sendable {
        var filename: String
        var idiom: Idiom?
        /// "primary-app-icon", "top-shelf-image", "top-shelf-image-wide".
        var role: String?
        /// Points, "400x240".
        var size: String?
    }
    var assets: [Asset]
}

/// `.imagestack` Contents.json: layers front to back.
struct ImageStackContents: Codable, Sendable {
    struct Layer: Codable, Sendable {
        var filename: String
    }
    var layers: [Layer]
}
