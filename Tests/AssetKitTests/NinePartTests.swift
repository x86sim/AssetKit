import Foundation
import Testing
@testable import AssetKit

@Test("Nine-part images keep their corners and encode nine bottom-origin rectangles")
func ninePartImage() throws {
    let json = """
    {"images":[{"idiom":"universal","filename":"panel.png","resizing":{
      "mode":"9-part","cap-insets":{"top":2,"left":3,"bottom":4,"right":2},
      "center":{"width":1,"height":1,"mode":"stretch"}}}]}
    """
    let set = try JSONDecoder().decode(ImageSetContents.self, from: Data(json.utf8))
    var resizing = try #require(set.images.first?.resizing)
    let pixels = (0..<120).flatMap { [UInt8($0), UInt8(255)] }
    let source = BitmapBody(width: 10, height: 12, pixelsBGRA: pixels, colorSpaceID: 2,
                            kind: .image, pixelFormat: .gray8, renditionName: "panel.png")
    var image = source
    image.applyNinePart(resizing)
    #expect(image.width == 6)
    #expect(image.height == 7)
    #expect(image.ninePart?.layout == .ninePartStretch)
    let expected: [UInt8] = [0, 1, 2, 8, 9, 10, 11].flatMap { y in
        [0, 1, 2, 3, 8, 9].flatMap { x in [UInt8(y * 10 + x), UInt8(255)] }
    }
    #expect(image.pixelsBGRA == expected)
    let csi = CSIWriter.bitmap(name: "panel", body: image, scaleFactor: 100)
    let descriptor: [UInt32] = [1001, 148, 9,
        0,5,3,2, 3,5,1,2, 4,5,2,2,
        0,4,3,1, 3,4,1,1, 4,4,2,1,
        0,0,3,4, 3,0,1,4, 4,0,2,4]
    var writer = ByteWriter()
    for value in descriptor { writer.writeLE(value) }
    #expect(csi.dropFirst(CSIHeader.length).starts(with: writer.data))
    resizing.center?.mode = "tile"
    image = source
    image.applyNinePart(resizing)
    #expect(image.ninePart?.layout == .ninePartTile)
    resizing.insets?.left = .max
    image = source
    image.applyNinePart(resizing)
    #expect(image.ninePart == nil)
    #expect(image.pixelsBGRA == pixels)
}

private func panel(top: String, centerWidth: String) throws -> BitmapBody {
    let json = """
    {"images":[{"idiom":"universal","filename":"panel.png","resizing":{
      "mode":"9-part","cap-insets":{"top":\(top),"left":3,"bottom":4,"right":2},
      "center":{"width":\(centerWidth),"height":1,"mode":"stretch"}}},
      {"idiom":"universal","filename":"other.png","resizing":"9-part"}]}
    """
    let set = try JSONDecoder().decode(ImageSetContents.self, from: Data(json.utf8))
    #expect(set.images.count == 2)
    var image = BitmapBody(width: 10, height: 12, pixelsBGRA: [UInt8](repeating: 255, count: 240), colorSpaceID: 2,
                           kind: .image, pixelFormat: .gray8, renditionName: "panel.png")
    image.applyNinePart(try #require(set.images.first?.resizing))
    return image
}

@Test("Resizing numbers are cut to whole pixels, as actool 27.3", arguments: [
    ("2.5", "1", 2, 1), ("2.9", "1", 2, 1), ("-0.5", "1", 0, 1), ("\"3\"", "1", 3, 1), ("\"2.5\"", "1", 2, 1), ("\"x\"", "1", 0, 1),
    ("2", "1.6", 2, 1), ("2", "0.5", 2, 1), ("2", "-1", 2, 1), ("2", "\"1\"", 2, 1),
] as [(String, String, UInt32, UInt32)])
func resizingNumbers(_ top: String, _ centerWidth: String, _ topPixels: UInt32, _ centerPixels: UInt32) throws {
    let image = try panel(top: top, centerWidth: centerWidth)
    #expect(image.ninePart?.top == topPixels)
    #expect(image.ninePart?.middleWidth == centerPixels)
    #expect(image.width == 6)
    #expect(image.height == topPixels + 5)
}

@Test("Resizing that can't be read leaves the image unsliced", arguments: ["-1", "[]", "1e300"])
func unreadableResizing(_ top: String) throws {
    let image = try panel(top: top, centerWidth: "1")
    #expect(image.ninePart == nil)
    #expect(image.width == 10)
}

@Test("Slices of zero caps in actool 27.3's order", arguments: [
    // no top cap, no top and left cap, no cap
    (0, 3, 4, 2, [0,5,3,0, 0,4,3,1, 3,5,1,0, 3,4,1,1, 4,5,2,0, 4,4,2,1, 0,0,3,4, 3,0,1,4, 4,0,2,4]),
    (0, 0, 4, 2, [0,5,0,0, 0,4,0,1, 0,5,1,0, 0,4,1,1, 1,5,2,0, 1,4,2,1, 0,0,0,4, 0,0,1,4, 1,0,2,4]),
    (0, 0, 0, 0, [0,1,0,0, 0,0,0,1, 0,1,1,0, 0,0,1,1, 1,1,0,0, 1,0,0,1, 0,0,0,0, 0,0,1,0, 1,0,0,0]),
] as [(UInt32, UInt32, UInt32, UInt32, [UInt32])])
func zeroCapOrder(_ top: UInt32, _ left: UInt32, _ bottom: UInt32, _ right: UInt32, _ slices: [UInt32]) throws {
    let nine = NinePart(left: left, right: right, top: top, bottom: bottom, middleWidth: 1, middleHeight: 1, layout: .ninePartStretch)
    guard case .rawBytes(let tag, let payload) = nine.descriptor else { return #expect(Bool(false)) }
    var expected = ByteWriter()
    for value in [9] + slices { expected.writeLE(value) }
    #expect(tag == 1001)
    #expect(payload == Array(expected.data))
}
