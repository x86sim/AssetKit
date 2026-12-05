import Foundation

public struct CompileResult: Sendable {
    /// The compiled `Assets.car` bytes. Always present, even if the catalog
    /// contained no assets (callers receive a structurally valid empty CAR).
    public var carData: Data

    /// Number of renditions the catalog produced. actool writes no
    /// `Assets.car` at all when this is zero (Apple oracle: a catalog whose
    /// only asset is dropped for the platform, or an empty one, compiles to
    /// just the partial-info plist), and callers use it to match that.
    public var renditionCount: Int

    /// Glue needed to ship an `.appiconset` as part of an iOS app bundle.
    /// `nil` if the catalog contained no `.appiconset`. Present iff the
    /// catalog contained exactly one `.appiconset`.
    public var appIconBundle: AppIconBundle?

    /// Warnings about the catalog that don't stop the compile, for example an
    /// asset whose renditions share a rendition key.
    public var warnings: [CompileWarning]

    public init(
        carData: Data, renditionCount: Int, appIconBundle: AppIconBundle? = nil,
        warnings: [CompileWarning] = []
    ) {
        self.carData = carData
        self.renditionCount = renditionCount
        self.appIconBundle = appIconBundle
        self.warnings = warnings
    }
}

/// iOS-app-bundle glue derived from the catalog's `.appiconset`. The .car
/// alone is not enough to ship an iOS app icon: SpringBoard's icon-render
/// pipeline falls back to a set of loose PNGs in the bundle root, and the
/// `Info.plist` must declare them.
public struct AppIconBundle: Sendable {
    /// The basename of the `.appiconset` (e.g. "AppIcon"), used as the
    /// `CFBundleIconName` value.
    public var primaryIconName: String

    /// Alternate icon names compiled alongside the primary (actool's
    /// `--alternate-app-icon` / `--include-all-app-icons` sets, sorted).
    /// Apple's partial plist lists each as
    /// `CFBundleAlternateIcons.<name> = {CFBundleIconName: <name>}`.
    public var alternateIconNames: [String]

    /// Plist keys to merge into the app's `Info.plist`. Includes
    /// `CFBundleIconName`, `CFBundleIcons`, `CFBundleIcons~ipad`, and the
    /// flat `CFBundleIconFiles` fallback list.
    public var infoPlistAdditions: [String: any Sendable]

    /// Loose PNG files that must be copied into the app bundle root
    /// alongside `Assets.car`, named per `CFBundleIconFiles` entries (e.g.
    /// `AppIcon60x60@2x.png`). SpringBoard's icon-rendering pipeline reads
    /// these directly when CoreUI's rendition lookup misses (which happens
    /// when our CRC32-derived NameIdentifier differs from actool's hash) --
    /// without these files, home-screen icons fail to render.
    public var looseFiles: [LooseFile]

    public init(
        primaryIconName: String,
        alternateIconNames: [String] = [],
        infoPlistAdditions: [String: any Sendable],
        looseFiles: [LooseFile]
    ) {
        self.primaryIconName = primaryIconName
        self.alternateIconNames = alternateIconNames
        self.infoPlistAdditions = infoPlistAdditions
        self.looseFiles = looseFiles
    }
}

public struct LooseFile: Sendable {
    /// Filename relative to the app bundle root (e.g. "AppIcon60x60@2x.png").
    public var name: String
    public var data: Data

    public init(name: String, data: Data) {
        self.name = name
        self.data = data
    }
}

public struct XCAssetCompiler: Sendable {
    /// The renditions a classic macOS car keeps (actool 27.0 macosx
    /// oracles). Its key has no idiom, subtype or 3x slot, so:
    /// - no 3x renditions (Macs have no 3x displays), no idioms other than
    ///   mac and universal;
    /// - where a mac and a universal rendition land on the same key (same
    ///   asset, scale, appearance, gamut, ...), the mac one wins. A slot
    ///   without a mac rendition keeps its universal one (oracle: universal
    ///   1x and dark 2x kept next to a mac-only 2x).
    static func macRenditions(_ renditions: [Rendition]) -> [Rendition] {
        let candidates = renditions.filter { rendition in
            rendition.scale != .x3 && (rendition.idiom == .mac || rendition.idiom == .universal)
        }
        let format = KeyFormat.classicMac(for: candidates)
        let keys = candidates.map { RenditionKey(rendition: $0).encode(format: format) }
        let macSlots = Set(zip(candidates, keys).filter { $0.0.idiom == .mac }.map(\.1))
        return zip(candidates, keys)
            .filter { rendition, key in rendition.idiom == .mac || !macSlots.contains(key) }
            .map(\.0)
    }

    public var deploymentTarget: String
    /// Strategy used to rasterise `.svg` sources to PNG bytes. Defaults to
    /// `RsvgConvertRasterizer`, which shells out to `rsvg-convert`. Replace
    /// when you need a different rasteriser (no PATH dep, different
    /// performance profile, sandbox restrictions, etc).
    public var svgRasterizer: any SVGRasterizer
    /// Strategy used to measure and rasterise `.pdf` sources. Defaults to
    /// `PdftoCairoRasterizer`, which shells out to poppler's `pdfinfo` and
    /// `pdftocairo`. Replace when you need a different rasteriser.
    public var pdfRasterizer: any PDFRasterizer
    /// Strategy used to decode `.heic`/`.heif` sources. Defaults to
    /// `HeifConvertDecoder`, which shells out to libheif's `heif-convert`.
    /// Replace when you need a different decoder.
    public var heicDecoder: any HEICDecoder
    /// The actool `--platform` value. Only `macosx` changes the output
    /// schema (the macOS CoreUI rendition-key layout); every other value,
    /// including the default `iphoneos`, compiles byte-identically to the
    /// previous releases.
    public var platform: String

    public init(
        deploymentTarget: String,
        platform: String = "iphoneos",
        svgRasterizer: any SVGRasterizer = RsvgConvertRasterizer(),
        pdfRasterizer: any PDFRasterizer = PdftoCairoRasterizer(),
        heicDecoder: any HEICDecoder = HeifConvertDecoder()
    ) {
        self.deploymentTarget = deploymentTarget
        self.platform = platform
        self.svgRasterizer = svgRasterizer
        self.pdfRasterizer = pdfRasterizer
        self.heicDecoder = heicDecoder
    }

    /// - Parameters:
    ///   - catalog: the merged `.xcassets` directory.
    ///   - appIconName: the primary icon's name (actool `--app-icon`).
    ///   - iconComposer: the primary Icon Composer `.icon` source, compiled
    ///     layered instead of through the appiconset path.
    ///   - alternateIconComposers: alternate `.icon` sources; their renditions
    ///     join the car and their names join `CFBundleAlternateIcons`.
    ///
    /// Alternate `.appiconset`s are every loaded appiconset except the
    /// primary (actool `--include-all-app-icons`, or the explicit
    /// `--alternate-app-icon` list already applied by the caller's catalog
    /// merge). Apple 27.0 emits their renditions into the same car and one
    /// `CFBundleAlternateIcons` plist entry each; no loose files.
    public func compile(
        catalog catalogURL: URL,
        appIconName: String? = nil,
        iconComposer: IconComposerCompiler.Input? = nil,
        alternateIconComposers: [IconComposerCompiler.Input] = []
    ) async throws -> CompileResult {
        FacetKeys.resetIdentifiers()
        let loader = CatalogLoader()
        let loaded = try await loader.load(catalog: catalogURL)

        var renditions: [Rendition] = []

        // Image rasters at scales the platform's screens have: tvOS 1x and 2x, watchOS and visionOS 2x (actool
        // 27.2: Moonlight's and Yattee's tvOS @3x PNGs, Backyard Birds' watch PDF rasters); a set with none of those
        // keeps what it has
        let screenScales: Set<Scale>? = switch platform {
        case let p where p.hasPrefix("appletv"): [.x1, .x2]
        case let p where p.hasPrefix("watch"), let p where p.hasPrefix("xr"): [.x2]
        default: nil
        }
        for imageSet in loaded.imageSets {
            var images = try ImageRenderer.renditions(
                for: imageSet,
                svgRasterizer: svgRasterizer,
                pdfRasterizer: pdfRasterizer,
                heicDecoder: heicDecoder
            )
            if let screenScales, images.contains(where: { $0.scale.map(screenScales.contains) == true }) {
                images.removeAll { image in
                    guard case .bitmap = image.body, let scale = image.scale else { return false }
                    return !screenScales.contains(scale)
                }
            }
            renditions.append(contentsOf: images)
        }
        for colorSet in loaded.colorSets {
            renditions.append(contentsOf: try ColorRenderer.renditions(for: colorSet))
        }
        // Sequential on purpose: sprite rasterization feeds the atlas shelf
        // order, which is part of the byte-stable output.
        var preparedSymbols: [SymbolRenderer.PreparedSymbolSet] = []
        for symbolSet in loaded.symbolSets {
            preparedSymbols.append(try SymbolRenderer.prepare(for: symbolSet, svgRasterizer: svgRasterizer))
        }
        renditions.append(contentsOf: SymbolRenderer.renditions(for: preparedSymbols))

        var appIconBundle: AppIconBundle?
        if let iconComposer {
            // Icon Composer .icon source: the layered rendition set plus the
            // loose home-screen PNGs and partial plist.
            var iconComposer = iconComposer
            iconComposer.platform = platform
            let compiled = try IconComposerCompiler.compile(input: iconComposer)
            renditions.append(contentsOf: compiled.renditions)
            appIconBundle = compiled.appIconBundle
        } else if let appIcon = loaded.appIcon(named: appIconName) {
            let plist = try AppIconPlistEmitter.emit(appIcon)
            renditions.append(contentsOf: try ImageRenderer.appIconRenditions(for: appIcon, files: plist.iconFiles))
            if platform == "macosx" {
                // Apple's macosx partial plist is two flat keys, and the icns
                // is the only loose file (oracle: actool 27.0 on the NNW Mac
                // AppIcon; Calculator/1Password ship the same icns shape).
                appIconBundle = AppIconBundle(
                    primaryIconName: appIcon.name,
                    infoPlistAdditions: [
                        "CFBundleIconFile": appIcon.name,
                        "CFBundleIconName": appIcon.name,
                    ] as [String: any Sendable],
                    looseFiles: [LooseFile(
                        name: "\(appIcon.name).icns",
                        data: try IcnsWriter.write(appIcon)
                    )]
                )
            } else {
                var looseFiles: [LooseFile] = []
                // home-screen slots only: no loose App Store (ios-marketing) or CarPlay files (actool 27.2, xDrip)
                for file in plist.iconFiles where file.idiom == .iphone || file.idiom == .ipad {
                    let suffix = file.scale == 1 ? "" : "@\(file.scale)x"
                    // iPad slots are "~ipad" files (actool 27.2: xDrip's AppIcon20x20@2x~ipad.png beside the
                    // iPhone AppIcon20x20@2x.png)
                    let target = "\(file.outputName)\(suffix)\(file.idiom == .ipad ? "~ipad" : "").png"
                    let data = try Data(contentsOf: file.sourceURL)
                    looseFiles.append(LooseFile(name: target, data: data))
                }

                appIconBundle = AppIconBundle(
                    primaryIconName: plist.iconName,
                    infoPlistAdditions: plist.infoPlistAdditions,
                    looseFiles: looseFiles
                )
            }
        }

        // tvOS .brandassets: layered app icon stacks plus Top Shelf images.
        // Only the set named by --app-icon (or the catalog's only one).
        // tvOS only, as Apple's actool: for other platforms brand assets compile to nothing.
        if appIconBundle == nil, platform == "appletvos" || platform == "appletvsimulator",
           let brand = loaded.brandAssets(named: appIconName) {
            let compiled = try BrandAssetsCompiler.compile(
                brand, svgRasterizer: svgRasterizer, pdfRasterizer: pdfRasterizer, heicDecoder: heicDecoder)
            renditions.append(contentsOf: compiled.renditions)
            // primaryIconName is the --app-icon (brandassets) name, which
            // callers match; the plist carries the stack name.
            appIconBundle = AppIconBundle(
                primaryIconName: brand.name,
                infoPlistAdditions: compiled.infoPlistAdditions,
                looseFiles: [])
        }

        // tvOS .imagestacks outside a .brandassets (Swiftfin's alternate icons): each one compiles as a tv stack
        // under its own name, with or without --alternate-app-icon (actool 27.2).
        if platform == "appletvos" || platform == "appletvsimulator" {
            for stack in loaded.imageStacks {
                renditions.append(contentsOf: try BrandAssetsCompiler.compileStandalone(
                    name: stack.name, directory: stack.directory,
                    svgRasterizer: svgRasterizer, pdfRasterizer: pdfRasterizer, heicDecoder: heicDecoder))
            }
        }

        // Without --app-icon, a catalog with one appiconset uses it as the
        // primary (CatalogLoader.appIcon(named:)); it is not also its own
        // alternate (that wrote its renditions twice, with identical keys).
        let primaryName = iconComposer == nil ? loaded.appIcon(named: appIconName)?.name : appIconName
        // An Icon Composer alternate wins over a same-named app icon set (Home Assistant's AppIcon.icon and
        // AppIcon.appiconset: actool 27.2 lists "AppIcon" once)
        let alternateAppIcons = loaded.alternateAppIcons(primary: appIconName)
            .filter { set in set.name != primaryName && !alternateIconComposers.contains { $0.name == set.name } }
        var alternates = alternateAppIcons.map(\.name)
        // Each alternate .appiconset renders its own renditions into the car.
        // Apple's partial plist doesn't carry CFBundleIconFiles for them
        // (oracle: only CFBundleIconName), so no per-set plist/loose here.
        for altAppIcon in alternateAppIcons {
            let plist = try AppIconPlistEmitter.emit(altAppIcon)
            renditions.append(contentsOf: try ImageRenderer.appIconRenditions(
                for: altAppIcon, files: plist.iconFiles))
        }
        for alternate in alternateIconComposers {
            var alternate = alternate
            alternate.platform = platform
            let compiled = try IconComposerCompiler.compile(input: alternate)
            renditions.append(contentsOf: compiled.renditions)
            alternates.append(alternate.name)
        }
        appIconBundle?.alternateIconNames = alternates.sorted()

        let classicMac = platform == "macosx" && (iconComposer != nil || !alternateIconComposers.isEmpty)
        if classicMac {
            renditions = Self.macRenditions(renditions)
            // An alternate whose renditions were all for other idioms is gone.
            alternates = alternates.filter { name in renditions.contains { $0.name == name } }
            appIconBundle?.alternateIconNames = alternates.sorted()
        }

        let writer = CARWriter(
            deploymentTarget: deploymentTarget, renditions: renditions,
            macSchema: platform == "macosx" && !classicMac,
            classicMacSchema: classicMac)
        let car = try writer.compile()

        return CompileResult(
            carData: car.data, renditionCount: renditions.count, appIconBundle: appIconBundle,
            warnings: car.warnings)
    }
}
