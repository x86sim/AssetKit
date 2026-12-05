import Foundation

/// Orchestrates the BOM container and CAR-specific blocks/trees.
///
/// Physical layout matches actool 27.0's output byte-order (block allocation
/// order, vars order, tree shapes) because App Store ingest validates the
/// container, not just the parsed content:
///
/// 1. CARHEADER
/// 2. RENDITIONS tree header + leaf
/// 3. FACETKEYS tree header + leaf
/// 4. APPEARANCEKEYS tree header + leaf
/// 5. APPEARANCEKEYS entry data (key block, value block per entry)
/// 6. FACETKEYS entry data
/// 7. KEYFORMAT
/// 8. RENDITIONS entry data, in rendition list order
/// 9. EXTENDED_METADATA
/// 10. BITMAPKEYS tree header + leaf (1024-padded, inline u32 keys) + value
///     blocks
/// 11. Block index padded to 256 entries.
///
/// Tree leaves embed the sorted key bytes after a per-entry key-offset array
/// (see `BOMTree`); the same key/value bytes live in their own blocks.
struct CARWriter: Sendable {
    var deploymentTarget: String
    var renditions: [Rendition]
    /// True for `--platform macosx` compilations: widens KEYFORMAT and the
    /// BITMAPKEYS descriptors with the `dimension1` attribute (macOS 26
    /// CoreUI resolves nothing from a car in the iOS 12-attribute schema).
    var macSchema = false
    /// True for a `--platform macosx` catalog with an Icon Composer `.icon`:
    /// the classic macOS layout actool 27.0 writes for every macosx catalog
    /// (keySemantics 1, `classicMacKeyOrder`, NSAppearance names, platform
    /// "macosx", one BITMAPKEYS row per facet). macOS ignores an `.icon`
    /// compiled in the iOS layout and shows the generic app icon.
    var classicMacSchema = false

    func write() throws -> Data {
        try compile().data
    }

    /// The car's bytes, and the warnings about the renditions (assets whose
    /// renditions share a rendition key).
    func compile() throws -> (data: Data, warnings: [CompileWarning]) {
        var bom = BOMWriter()

        let layout = CARLayout(renditions: renditions)

        // KEYFORMAT is catalog-wide and actool only lists the attributes in
        // use: the base eight, plus dimension2 when some rendition carries
        // an Icon Index (app icons), plus appearance / displayGamut when
        // dark or tinted icon variants widen the tuple.
        let keyFormat = classicMacSchema
            ? KeyFormat.classicMac(for: renditions)
            : KeyFormat.format(for: renditions, macSchema: macSchema)

        // ---- Tree contents ----
        let renditionData: [(key: Data, value: Data)] = renditions.map { rendition in
            (renditionKey(rendition).encode(format: keyFormat), csiData(for: rendition))
        }
        let warnings = Self.duplicateKeyAssets(renditions.map(\.name), keys: renditionData.map(\.key)).map {
            CompileWarning(
                path: $0, message: "The asset has renditions with the same rendition key; CoreUI resolves only one of them")
        }
        let facetData: [(key: Data, value: Data)] = layout.assets
            .map { asset in (Data(asset.name.utf8), FacetKeys.value(for: asset.name, kind: facetKind(asset))) }
            .sorted { BOMTree.byteCompare($0.key, $1.key) < 0 }
        let appearanceData: [(key: Data, value: Data)] = (classicMacSchema
            ? AppearanceKeys.macEntries(used: Set(layout.usedAppearances.map {
                $0 == AppearanceKeys.light ? AppearanceKeys.aqua : $0 }))
            : AppearanceKeys.entries(used: layout.usedAppearances))
            .map { (key: $0.key, value: $0.value) }
            .sorted { BOMTree.byteCompare($0.key, $1.key) < 0 }
        let bitmapData: [(key: Data, value: Data)] = bitmapEntries(layout: layout, keyFormat: keyFormat)
            .sorted { BOMTree.byteCompare($0.key, $1.key) < 0 }

        // ---- Deterministic block ids (1-based, actool order) ----
        var next: UInt32 = 1
        func take() -> UInt32 { defer { next += 1 }; return next }
        func takePair() -> (key: UInt32, value: UInt32) {
            defer { next += 2 }
            return (next, next + 1)
        }

        let carHeaderID = take()
        let renditionsTree = takePair() // (header, leaf)
        let facetTree = takePair()
        let appearanceTree = takePair()
        let appearanceDataIDs = (0..<appearanceData.count).map { _ in takePair() }
        let facetDataIDs = (0..<facetData.count).map { _ in takePair() }
        let keyFormatID = take()
        let renditionsDataIDs = (0..<renditionData.count).map { _ in takePair() }
        let extendedMetadataID = take()
        let bitmapTreeHeaderID = take()
        let bitmapLeafID = take()
        let bitmapValueIDs = (0..<bitmapData.count).map { _ in take() }

        // ---- Blocks ----
        bom.addBlock(CARHeaderBlock.data(
            renditionCount: UInt32(renditions.count), keySemantics: classicMacSchema ? 1 : 2))

        // The RENDITIONS header and first leaf are filled in at the end: with more entries than a
        // page holds, the leaves link forward to pages (and a branch) appended after every other block.
        bom.addBlock(Data())
        bom.addBlock(Data())
        // Leaf entries are key-sorted; data blocks stay in list order.
        let renditionsWithIDs = zip(renditionData, renditionsDataIDs)
            .map { entry, ids in (entry: entry, ids: ids) }
            .sorted { BOMTree.byteCompare($0.entry.key, $1.entry.key) < 0 }
        // actool's leaf rule, verified across the icon / NNW / base+tinted
        // oracle cars: keys of ONE uniform length are inlined into the leaf
        // (trailer = that length, key area appended after the 4096 block);
        // variable-length keys go external-only with trailer -1.
        let facetKeysInline = Set(facetData.map { $0.key.count }).count <= 1
        let facetTrailer = facetKeysInline ? (facetData.first?.key.count ?? 0) : -1
        // Header and first leaf are filled in at the end: more facets than a page holds (510) go to
        // further leaves under a branch, as actool does (Signal's 759 facets: 256 + 503); one
        // oversized leaf left every name past it unresolvable.
        bom.addBlock(Data())
        bom.addBlock(Data())

        let appearanceKeysInline = Set(appearanceData.map { $0.key.count }).count <= 1
        let appearanceTrailer = appearanceKeysInline ? (appearanceData.first?.key.count ?? 0) : -1
        bom.addBlock(BOMTree.header(
            leafBlockID: appearanceTree.value, blockSize: BOMTree.defaultBlockSize,
            pathCount: appearanceData.count, isInternal: false,
            keyTrailerLength: appearanceTrailer))
        bom.addBlock(BOMTree.leafExternal(
            sorted: appearanceData,
            keyBlockIDs: appearanceDataIDs.map { $0.key },
            valueBlockIDs: appearanceDataIDs.map { $0.value },
            blockSize: BOMTree.defaultBlockSize,
            inlineKeys: appearanceKeysInline))

        for (entry, _) in zip(appearanceData, appearanceDataIDs) {
            bom.addBlock(entry.key)
            bom.addBlock(entry.value)
        }
        for (entry, _) in zip(facetData, facetDataIDs) {
            bom.addBlock(entry.key)
            bom.addBlock(entry.value)
        }
        bom.addBlock(KeyFormatBlock.data(attributes: keyFormat))
        // Rendition data blocks follow the list order (the ids were assigned
        // in list order; the leaf references them by id).
        for (entry, _) in zip(renditionData, renditionsDataIDs) {
            bom.addBlock(entry.key)
            bom.addBlock(entry.value)
        }
        bom.addBlock(ExtendedMetadata.data(
            deploymentTarget: deploymentTarget,
            platform: classicMacSchema ? "macosx" : ExtendedMetadata.defaultPlatform))

        if !bitmapData.isEmpty {
            bom.addBlock(Data()) // header, set below
            bom.addBlock(Data()) // first leaf, set below
            for entry in bitmapData {
                bom.addBlock(entry.value)
            }
            let inlineKeys: [UInt32] = bitmapData.map { entry in
                entry.key.withContiguousStorageIfAvailable { bytes -> UInt32 in
                    UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
                } ?? 0
            }
            var pageIDs = [bitmapLeafID]
            var pages: [Range<Int>] = []
            var first = 0
            for size in BOMTree.evenLeafSizes(count: bitmapData.count, blockSize: 1024) {
                pages.append(first..<first + size)
                first += size
            }
            for _ in pages.dropFirst() { pageIDs.append(bom.addBlock(Data())) }
            for (i, range) in pages.enumerated() {
                bom.setBlock(pageIDs[i], BOMTree.leafInternal(
                    sorted: range.map { (key: inlineKeys[$0], value: bitmapData[$0].value) },
                    valueBlockIDs: range.map { bitmapValueIDs[$0] },
                    blockSize: 1024,
                    forward: i + 1 < pageIDs.count ? pageIDs[i + 1] : 0,
                    backward: i > 0 ? pageIDs[i - 1] : 0))
            }
            var root = pageIDs[0]
            if pages.count > 1 {
                root = bom.addBlock(BOMTree.branchInternal(
                    children: pageIDs, separatorKeys: pages.dropLast().map { inlineKeys[$0.upperBound - 1] },
                    blockSize: 1024))
            }
            bom.setBlock(bitmapTreeHeaderID, BOMTree.header(
                leafBlockID: root, blockSize: 1024,
                pathCount: bitmapData.count, isInternal: true, keyTrailerLength: 0))
        }

        var facetLeafIDs = [facetTree.value]
        var facetLeaves: [Range<Int>] = []
        var facetStart = 0
        for size in BOMTree.leafSizes(count: facetData.count, blockSize: BOMTree.defaultBlockSize) {
            facetLeaves.append(facetStart..<facetStart + size)
            facetStart += size
        }
        for _ in facetLeaves.dropFirst() { facetLeafIDs.append(bom.addBlock(Data())) }
        for (i, range) in facetLeaves.enumerated() {
            bom.setBlock(facetLeafIDs[i], BOMTree.leafExternal(
                sorted: Array(facetData[range]),
                keyBlockIDs: range.map { facetDataIDs[$0].key },
                valueBlockIDs: range.map { facetDataIDs[$0].value },
                blockSize: BOMTree.defaultBlockSize,
                inlineKeys: facetKeysInline,
                forward: i + 1 < facetLeafIDs.count ? facetLeafIDs[i + 1] : 0,
                backward: i > 0 ? facetLeafIDs[i - 1] : 0))
        }
        var facetRoot = facetLeafIDs[0]
        if facetLeaves.count > 1 {
            let lasts = facetLeaves.dropLast().map { $0.upperBound - 1 }
            facetRoot = bom.addBlock(BOMTree.branch(
                children: facetLeafIDs, separatorKeys: lasts.map { facetData[$0].key },
                separatorKeyBlockIDs: lasts.map { facetDataIDs[$0].key }, blockSize: BOMTree.defaultBlockSize,
                inlineKeys: facetKeysInline))
        }
        bom.setBlock(facetTree.key, BOMTree.header(
            leafBlockID: facetRoot, blockSize: BOMTree.defaultBlockSize,
            pathCount: facetData.count, isInternal: false,
            keyTrailerLength: facetTrailer))

        var leafIDs = [renditionsTree.value]
        var leaves: [ArraySlice<(entry: (key: Data, value: Data), ids: (key: UInt32, value: UInt32))>] = []
        var start = 0
        for size in BOMTree.leafSizes(count: renditionsWithIDs.count, blockSize: BOMTree.defaultBlockSize) {
            leaves.append(renditionsWithIDs[start..<start + size])
            start += size
        }
        for _ in leaves.dropFirst() { leafIDs.append(bom.addBlock(Data())) }
        for (i, leaf) in leaves.enumerated() {
            bom.setBlock(leafIDs[i], BOMTree.leafExternal(
                sorted: leaf.map { $0.entry },
                keyBlockIDs: leaf.map { $0.ids.key },
                valueBlockIDs: leaf.map { $0.ids.value },
                blockSize: BOMTree.defaultBlockSize,
                forward: i + 1 < leafIDs.count ? leafIDs[i + 1] : 0,
                backward: i > 0 ? leafIDs[i - 1] : 0))
        }
        var renditionsRoot = leafIDs[0]
        if leaves.count > 1 {
            let lasts = leaves.dropLast().map { $0[$0.endIndex - 1] }
            renditionsRoot = bom.addBlock(BOMTree.branch(
                children: leafIDs, separatorKeys: lasts.map { $0.entry.key },
                separatorKeyBlockIDs: lasts.map { $0.ids.key }, blockSize: BOMTree.defaultBlockSize))
        }
        bom.setBlock(renditionsTree.key, BOMTree.header(
            leafBlockID: renditionsRoot, blockSize: BOMTree.defaultBlockSize,
            pathCount: renditionData.count, isInternal: false,
            keyTrailerLength: renditionData.first?.key.count ?? 0))

        // ---- Variables table (actool order) ----
        bom.setVariable("CARHEADER", blockID: carHeaderID)
        bom.setVariable("RENDITIONS", blockID: renditionsTree.key)
        bom.setVariable("FACETKEYS", blockID: facetTree.key)
        bom.setVariable("APPEARANCEKEYS", blockID: appearanceTree.key)
        bom.setVariable("KEYFORMAT", blockID: keyFormatID)
        bom.setVariable("EXTENDED_METADATA", blockID: extendedMetadataID)
        if !bitmapData.isEmpty {
            bom.setVariable("BITMAPKEYS", blockID: bitmapTreeHeaderID)
        }

        return (bom.finalize(), warnings)
    }

    /// Names of the assets that have two renditions with the same key. AssetKit
    /// does not key some variants (a "light" appearance next to "any", locale,
    /// high contrast), so those collide; the writer keeps them as before and
    /// warns (CoreUI resolves only one entry per key).
    static func duplicateKeyAssets(_ names: [String], keys: [Data]) -> [String] {
        var seen = Set<Data>(), duplicates: [String] = []
        for (name, key) in zip(names, keys) where !seen.insert(key).inserted && !duplicates.contains(name) {
            duplicates.append(name)
        }
        return duplicates
    }

    /// The rendition key; a classic macOS car keys the light appearance as
    /// NSAppearanceNameAqua (8) instead of iOS's UIAppearanceLight (4).
    private func renditionKey(_ rendition: Rendition) -> RenditionKey {
        var key = RenditionKey(rendition: rendition)
        if classicMacSchema, key.appearance == AppearanceKeys.light {
            key.appearance = AppearanceKeys.aqua
        }
        return key
    }

    private func facetKind(_ asset: AssetFacts) -> FacetKeys.Kind {
        guard classicMacSchema else { return asset.kind }
        let hasStack = asset.renditions.contains {
            if case .iconImageStack = $0.body { return true }
            return false
        }
        return hasStack ? .iconStack : asset.kind
    }

    /// BITMAPKEYS entries: inline u32 key = NameIdentifier (big-endian 4
    /// bytes), value = the descriptor. iOS: color-only assets produce no
    /// row. Classic macOS: every facet has a row.
    private func bitmapEntries(layout: CARLayout, keyFormat: [AttributeID]) -> [(key: Data, value: Data)] {
        if classicMacSchema {
            return layout.assets.map { asset in
                let identifier = UInt32(FacetKeys.identifier(asset.name))
                return (key: Data([
                    UInt8(truncatingIfNeeded: identifier >> 24),
                    UInt8(truncatingIfNeeded: identifier >> 16),
                    UInt8(truncatingIfNeeded: identifier >> 8),
                    UInt8(truncatingIfNeeded: identifier),
                ]), value: BitmapKeys.classicMacDescriptor(
                    keys: asset.renditions.map(renditionKey), keyFormat: keyFormat))
            }
        }
        return layout.assets.compactMap { asset in
            guard let descriptor = BitmapKeys.descriptor(
                forAsset: asset.name,
                renditions: asset.renditions,
                keyFormat: keyFormat
            ) else { return nil }
            let identifier = UInt32(FacetKeys.identifier(asset.name))
            return (key: Data([
                UInt8(truncatingIfNeeded: identifier >> 24),
                UInt8(truncatingIfNeeded: identifier >> 16),
                UInt8(truncatingIfNeeded: identifier >> 8),
                UInt8(truncatingIfNeeded: identifier),
            ]), value: descriptor.encode())
        }
    }

    private func csiData(for rendition: Rendition) -> Data {
        var csi = csiBody(for: rendition)
        // A flippable image sets CSI rendition flag 0x40 (actool 27.2 probe)
        if rendition.flippable {
            csi[csi.startIndex + 8] |= 0x40
        }
        return csi
    }

    private func csiBody(for rendition: Rendition) -> Data {
        switch rendition.body {
        case .bitmap(let body):
            let scaleFactor = UInt32(rendition.scale?.factor ?? 1) * 100
            return CSIWriter.bitmap(name: rendition.name, body: body, scaleFactor: scaleFactor)
        case .symbolVector(let body):
            return CSIWriter.symbolVector(body: body)
        case .symbolCached(let body):
            let scaleFactor = UInt32(rendition.scale?.factor ?? 1) * 100
            return CSIWriter.symbolCached(body: body, scaleFactor: scaleFactor)
        case .symbolPacked(let body):
            let scaleFactor = UInt32(rendition.scale?.factor ?? 1) * 100
            return CSIWriter.symbolPacked(body: body, scaleFactor: scaleFactor)
        case .multiSized(let body):
            return CSIWriter.multiSized(name: rendition.name, body: body)
        case .color(let body):
            return CSIWriter.color(name: rendition.name, body: body)
        case .namedGradient(let body):
            return CSIWriter.namedGradient(name: rendition.name, body: body)
        case .iconGroup(let body):
            return CSIWriter.iconGroup(name: rendition.name, body: body)
        case .iconImageStack(let body):
            return CSIWriter.iconImageStack(name: rendition.name, body: body)
        case .imageStack(let body):
            return CSIWriter.imageStack(body: body)
        case .preservedSource(let body):
            // SVG and PDF renditions are scale-free; the reference leaves
            // scaleFactor=0 for them. JPGs respect the @Nx suffix the same
            // way PNGs do; the preserved HEIF does too (avatar probe:
            // header scaleFactor 100).
            let scaleFactor: UInt32 = {
                switch body.format {
                case .svg, .pdf: return 0
                case .jpeg, .heif: return UInt32(rendition.scale?.factor ?? 1) * 100
                }
            }()
            return CSIWriter.preservedSource(body: body, scaleFactor: scaleFactor)
        }
    }
}
