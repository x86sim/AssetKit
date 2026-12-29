import Foundation

/// Insets and center dimensions in source pixels. CoreUI records the rows
/// top to bottom, with y measured from the bottom of the compact bitmap.
struct NinePart: Sendable {
    let left, right, top, bottom, middleWidth, middleHeight: UInt32
    let layout: CSIHeader.Layout

    var descriptor: TVLEntry {
        var writer = ByteWriter()
        writer.writeLE(UInt32(9))
        for (y, height) in [(bottom + middleHeight, top), (bottom, middleHeight), (0, bottom)] {
            for (x, width) in [(0, left), (left, middleWidth), (left + middleWidth, right)] {
                writer.writeLE(x)
                writer.writeLE(y)
                writer.writeLE(width)
                writer.writeLE(height)
            }
        }
        return .rawBytes(tag: 1001, payload: Array(writer.data))
    }
}

extension BitmapBody {
    mutating func applyNinePart(_ resizing: ImageSetContents.Resizing) {
        guard resizing.mode == "9-part", let caps = resizing.insets,
              let center = resizing.center, let w = center.width, let h = center.height,
              w > 0, h > 0 else { return }
        let layout: CSIHeader.Layout
        switch center.mode {
        case "tile": layout = .ninePartTile
        case "stretch": layout = .ninePartStretch
        default: return
        }
        let left = caps.left ?? 0, right = caps.right ?? 0
        let top = caps.top ?? 0, bottom = caps.bottom ?? 0
        guard left <= width, right <= width - left, w <= width - left - right,
              top <= height, bottom <= height - top, h <= height - top - bottom else { return }

        // Retain the center adjacent to the top-left cap and the strips at
        // the far edges. Never scale the corners or the center pixels.
        let bpp = Int(pixelFormat.bytesPerPixel)
        let stride = Int(width) * bpp
        let prefix = Int(left + w) * bpp, suffix = Int(right) * bpp
        var compact: [UInt8] = []
        compact.reserveCapacity((prefix + suffix) * Int(top + h + bottom))
        for rows in [0..<(top + h), (height - bottom)..<height] {
            for y in rows {
                let start = Int(y) * stride, end = start + stride
                compact.append(contentsOf: pixelsBGRA[start..<(start + prefix)])
                compact.append(contentsOf: pixelsBGRA[(end - suffix)..<end])
            }
        }
        pixelsBGRA = compact
        width = left + w + right
        height = top + h + bottom
        ninePart = NinePart(left: left, right: right, top: top, bottom: bottom,
                            middleWidth: w, middleHeight: h, layout: layout)
    }
}
