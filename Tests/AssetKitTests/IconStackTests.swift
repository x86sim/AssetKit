import Foundation
import Testing
@testable import AssetKit

/// Icon Composer icon stacks (CSI layout 1019). Bytes pinned against Apple
/// actool 27.3's compilation of probe icons with one and three groups (each
/// group one circle, a neutral shadow of 0.5 and translucency 0.5), dark
/// appearance.
@Suite("Icon Composer icon stacks")
struct IconStackTests {
    /// The stack of a probe: the background gradient and its groups, by
    /// Apple's identifiers.
    private func stack(background: UInt16, groups: [UInt16], lightsLayers: Bool = true) -> Data {
        let children = [IconStackChild(
            part: 247, identifier: background, blurStrength: 0, translucency: 0, shadowStyle: 0, shadowOpacity: 0)]
            + groups.map {
                IconStackChild(
                    part: 246, identifier: $0, blurStrength: 0, translucency: 0.5, shadowStyle: 3, shadowOpacity: 0.5,
                    lightsLayers: lightsLayers)
            }
        return CSIWriter.iconImageStack(
            name: "Probe", body: IconImageStackBody(canvasSide: 1024, children: children, csiName: "Probe.iconstack"))
    }

    private let child = "000000000000000000000000000000000000000000000000" + "0000803f" + "10000000"
    private let group = "01000000" + "0000003f" + "03000000" + "0000003f" + "00000000"

    @Test("Both slot tables of a two-layer icon group carry the layer count")
    func twoLayerGroup() {
        func layer(_ id: UInt16) -> IconGroupLayer {
            IconGroupLayer(imageFacetName: "", imageIdentifier: id, positionX: 0, positionY: 0,
                           width: 1024, height: 1024, blendMode: 0, opacity: 1, fillName: nil, hasLighting: false)
        }
        let body = IconGroupBody(layers: [layer(1), layer(2)], csiName: "IconGroup")
        let csi = CSIWriter.iconGroup(name: "Probe/Group", body: body)
        #expect(tvl(0x3fd, in: csi) == [2, 0, 0, 0] + [UInt8](repeating: 0, count: 44))
        #expect(tvl(0x3fe, in: csi) == [2, 0, 0, 0] + [UInt8](repeating: 0, count: 28))
    }

    @Test("One-group stack CSI matches Apple's bytes")
    func oneGroupCSI() {
        // Apple's identifiers: system-dark 11440 (0x2cb0), Group 50458 (0xc51a).
        let csi = stack(background: 11440, groups: [50458])
        #expect(tvl(0x3f4, in: csi) == hex(
            "0200000000000000" + child + "010055000200f7001100b02c00000000" + child + "010055000200f60011001ac500000000"))
        #expect(tvl(0x3fc, in: csi) == hex("02000000000000000000000000000000010000000002000000000000000100000000"))
        #expect(tvl(0x3fd, in: csi) == hex("02000000" + String(repeating: "00", count: 24) + group))
        #expect(tvl(0x3fe, in: csi) == [2, 0, 0, 0] + [UInt8](repeating: 0, count: 28))
        #expect(tvl(0x3ec, in: csi) == hex("000000000000803f"))
        #expect(tvl(0x3ed, in: csi) == hex("1400000000000000") + Array("public.layeredimage".utf8) + [0])
        #expect(tvl(0x3ee, in: csi) == [1, 0, 0, 0])
    }

    /// A flag of the group in the stack, from the "lighting" in icon.json.
    @Test("Layers with a common outline have no lighting of their own")
    func combinedLighting() throws {
        let model = try IconComposerCompiler.parseModel(["groups": ["combined", "individual", nil].map { lighting in
            ["layers": [["image-name": "a.svg"]]].merging(lighting.map { ["lighting": $0] } ?? [:]) { $1 }
        } as [[String: Any]]])
        #expect(model.groups.map { $0.lightsLayers(nil) } == [false, true, true])
        #expect(tvl(0x3fc, in: stack(background: 11440, groups: [50458], lightsLayers: false))
            == hex("02000000000000000000000000000000010000000000000000000000000100000000"))
    }

    @Test("Three-group stack CSI matches Apple's bytes")
    func threeGroupCSI() {
        // Apple's identifiers: system-dark 22771 (0x58f3), Group 3 50029
        // (0xc36d), Group 2 14092 (0x370c), Group 49663 (0xc1ff).
        let csi = stack(background: 22771, groups: [50029, 14092, 49663])
        #expect(tvl(0x3f4, in: csi) == hex(
            "0400000000000000" + child + "010055000200f7001100f35800000000" + child + "010055000200f60011006dc300000000"
            + child + "010055000200f60011000c3700000000" + child + "010055000200f6001100ffc100000000"))
        #expect(tvl(0x3fc, in: csi) == hex(
            "04000000000000000000000000000000" + String(repeating: "01000000000200000000000000", count: 3)
            + "0100000000"))
        #expect(tvl(0x3fd, in: csi) == hex(
            "04000000" + String(repeating: "00", count: 24) + String(repeating: group, count: 3)))
        #expect(tvl(0x3fe, in: csi) == [4, 0, 0, 0] + [UInt8](repeating: 0, count: 52))
    }
}
