import Foundation

/// Insets and center dimensions in source pixels. CoreUI records the slices
/// from the top, with y measured from the bottom of the compact bitmap.
struct NinePart: Sendable {
    let left, right, top, bottom, middleWidth, middleHeight: UInt32
    let layout: CSIHeader.Layout

    var descriptor: TVLEntry {
        var slices: [(x: UInt32, y: UInt32, width: UInt32, height: UInt32)] = []
        for (y, height) in [(bottom + middleHeight, top), (bottom, middleHeight), (0, bottom)] {
            for (x, width) in [(0, left), (left, middleWidth), (left + middleWidth, right)] {
                slices.append((x, y, width, height))
            }
        }
        // actool 27.3 orders them by top edge, then left, then right: with a cap of 0 not row by row, and CoreUI reads
        // the insets by position.
        slices.sort { a, b in
            (b.y + b.height, a.x, a.x + a.width, b.y) < (a.y + a.height, b.x, b.x + b.width, a.y)
        }
        var writer = ByteWriter()
        writer.writeLE(UInt32(9))
        for slice in slices {
            writer.writeLE(slice.x)
            writer.writeLE(slice.y)
            writer.writeLE(slice.width)
            writer.writeLE(slice.height)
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
