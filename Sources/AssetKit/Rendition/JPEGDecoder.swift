import Foundation

/// Decodes baseline and extended sequential Huffman JPEGs (SOF0/SOF1, 8-bit, gray or YCbCr/RGB) to premultiplied
/// BGRA. AssetKit keeps JPEG sources verbatim in the car; it decodes them only where actool has to draw them itself:
/// the flattened and radiosity images of a tvOS image stack whose layers are JPEGs (Moonlight's and Bilibili's
/// App Icon). Progressive and arithmetic-coded JPEGs throw.
enum JPEGDecoder {
    struct Image {
        var width: Int
        var height: Int
        var bgra: [UInt8]
    }

    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    private static let zigzag: [Int] = [
        0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21,
        28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61,
        54, 47, 55, 62, 63,
    ]

    private struct Huffman {
        var maxCode = [Int32](repeating: -1, count: 18)
        var minCode = [Int32](repeating: 0, count: 17)
        var valuePointer = [Int](repeating: 0, count: 17)
        var values: [UInt8] = []

        init() {}

        init(counts: [Int], values: [UInt8]) {
            self.values = values
            var code: Int32 = 0
            var k = 0
            for length in 1...16 {
                valuePointer[length] = k
                minCode[length] = code
                code += Int32(counts[length - 1])
                k += counts[length - 1]
                maxCode[length] = counts[length - 1] > 0 ? code - 1 : -1
                code <<= 1
            }
        }
    }

    private struct Component {
        var id: UInt8
        var h: Int
        var v: Int
        var quantTable: Int
        var blocksPerLine = 0
        var blocksPerColumn = 0
        /// Blocks per line / column, padded to whole MCUs.
        var paddedPerLine = 0
        var paddedPerColumn = 0
        var coefficients: [Int32] = []
        var dcTable = 0
        var acTable = 0
        var predictor: Int32 = 0
    }

    private struct BitReader {
        let data: [UInt8]
        var position: Int
        var buffer: UInt32 = 0
        var count = 0

        mutating func bit() -> Int32 {
            if count == 0 {
                var byte: UInt8 = 0
                if position < data.count {
                    byte = data[position]
                    if byte == 0xFF {
                        let next = position + 1 < data.count ? data[position + 1] : 0
                        if next == 0 {
                            position += 2
                        } else {
                            // A marker: the scan's data ended; feed zero bits without consuming it.
                            byte = 0
                        }
                    } else {
                        position += 1
                    }
                }
                buffer = UInt32(byte)
                count = 8
            }
            count -= 1
            return Int32((buffer >> UInt32(count)) & 1)
        }

        mutating func bits(_ n: Int) -> Int32 {
            var value: Int32 = 0
            for _ in 0..<n { value = (value << 1) | bit() }
            return value
        }

        mutating func decode(_ table: Huffman) throws -> UInt8 {
            var code = bit()
            for length in 1...16 {
                if code <= table.maxCode[length] {
                    let index = table.valuePointer[length] + Int(code - table.minCode[length])
                    guard index < table.values.count else { break }
                    return table.values[index]
                }
                code = (code << 1) | bit()
            }
            throw Failure(description: "bad Huffman code")
        }

        mutating func receiveExtend(_ length: Int) -> Int32 {
            guard length > 0 else { return 0 }
            let value = bits(length)
            return value < (1 << (length - 1)) ? value - (1 << length) + 1 : value
        }

        /// After a restart interval: drop the partial byte and skip the RSTn marker.
        mutating func restart() {
            count = 0
            while position + 1 < data.count {
                if data[position] == 0xFF, (0xD0...0xD7).contains(data[position + 1]) {
                    position += 2
                    return
                }
                if data[position] == 0xFF, data[position + 1] != 0, data[position + 1] != 0xFF { return }
                position += 1
            }
        }
    }

    static func decode(_ bytes: Data) throws -> Image {
        let data = [UInt8](bytes)
        guard data.count > 4, data[0] == 0xFF, data[1] == 0xD8 else { throw Failure(description: "not a JPEG") }
        var quant = [[Int32]](repeating: [Int32](repeating: 1, count: 64), count: 4)
        var dcTables = [Huffman](repeating: Huffman(), count: 4)
        var acTables = [Huffman](repeating: Huffman(), count: 4)
        var components: [Component] = []
        var width = 0, height = 0, hMax = 1, vMax = 1, mcusPerLine = 0, mcusPerColumn = 0
        var restartInterval = 0
        var adobeTransform: Int? = nil
        var position = 2

        func u16(_ at: Int) -> Int { Int(data[at]) << 8 | Int(data[at + 1]) }

        while position + 4 <= data.count {
            guard data[position] == 0xFF else { position += 1; continue }
            let marker = data[position + 1]
            if marker == 0xFF { position += 1; continue }
            if marker == 0xD9 { break }
            if (0xD0...0xD7).contains(marker) || marker == 0x01 { position += 2; continue }
            let length = u16(position + 2)
            let segment = position + 4
            let end = position + 2 + length
            guard end <= data.count else { throw Failure(description: "truncated segment") }
            switch marker {
            case 0xDB:
                var p = segment
                while p < end {
                    let precision = data[p] >> 4, id = Int(data[p] & 15)
                    p += 1
                    guard id < 4 else { throw Failure(description: "bad DQT") }
                    for i in 0..<64 {
                        let value = precision == 0 ? Int32(data[p]) : Int32(u16(p))
                        p += precision == 0 ? 1 : 2
                        quant[id][zigzag[i]] = value
                    }
                }
            case 0xC4:
                var p = segment
                while p < end {
                    let tableClass = data[p] >> 4, id = Int(data[p] & 15)
                    guard id < 4 else { throw Failure(description: "bad DHT") }
                    let counts = (0..<16).map { Int(data[p + 1 + $0]) }
                    let total = counts.reduce(0, +)
                    let values = Array(data[(p + 17)..<(p + 17 + total)])
                    let table = Huffman(counts: counts, values: values)
                    if tableClass == 0 { dcTables[id] = table } else { acTables[id] = table }
                    p += 17 + total
                }
            case 0xDD:
                restartInterval = u16(segment)
            case 0xEE:
                if length >= 12, Array(data[segment..<(segment + 5)]) == Array("Adobe".utf8) {
                    adobeTransform = Int(data[segment + 11])
                }
            case 0xC0, 0xC1:
                guard data[segment] == 8 else { throw Failure(description: "\(data[segment])-bit JPEG") }
                height = u16(segment + 1)
                width = u16(segment + 3)
                let count = Int(data[segment + 5])
                guard width > 0, height > 0, count == 1 || count == 3 else {
                    throw Failure(description: "unsupported JPEG frame (\(count) components)")
                }
                for i in 0..<count {
                    let p = segment + 6 + 3 * i
                    components.append(Component(
                        id: data[p], h: max(1, Int(data[p + 1] >> 4)), v: max(1, Int(data[p + 1] & 15)),
                        quantTable: Int(data[p + 2] & 3)))
                }
                hMax = components.map(\.h).max()!
                vMax = components.map(\.v).max()!
                mcusPerLine = (width + 8 * hMax - 1) / (8 * hMax)
                mcusPerColumn = (height + 8 * vMax - 1) / (8 * vMax)
                for i in components.indices {
                    var c = components[i]
                    c.blocksPerLine = ((width * c.h + hMax - 1) / hMax + 7) / 8
                    c.blocksPerColumn = ((height * c.v + vMax - 1) / vMax + 7) / 8
                    c.paddedPerLine = mcusPerLine * c.h
                    c.paddedPerColumn = mcusPerColumn * c.v
                    c.coefficients = [Int32](repeating: 0, count: c.paddedPerLine * c.paddedPerColumn * 64)
                    components[i] = c
                }
            case 0xC2, 0xC3, 0xC5...0xC7, 0xC9...0xCB, 0xCD...0xCF:
                throw Failure(description: String(format: "unsupported JPEG process SOF%d", Int(marker) - 0xC0))
            case 0xDA:
                guard !components.isEmpty else { throw Failure(description: "scan before frame") }
                let count = Int(data[segment])
                var scan: [Int] = []
                for i in 0..<count {
                    let id = data[segment + 1 + 2 * i], tables = data[segment + 2 + 2 * i]
                    guard let index = components.firstIndex(where: { $0.id == id }) else {
                        throw Failure(description: "scan names an unknown component")
                    }
                    components[index].dcTable = Int(tables >> 4)
                    components[index].acTable = Int(tables & 15)
                    components[index].predictor = 0
                    scan.append(index)
                }
                var reader = BitReader(data: data, position: end)
                try decodeScan(
                    &components, scan: scan, reader: &reader, dc: dcTables, ac: acTables,
                    mcusPerLine: mcusPerLine, mcusPerColumn: mcusPerColumn, restartInterval: restartInterval)
                // Continue at the next marker after the entropy-coded data.
                var p = reader.position
                while p + 1 < data.count, !(data[p] == 0xFF && data[p + 1] != 0 && !(0xD0...0xD7).contains(data[p + 1])) {
                    p += 1
                }
                position = p
                continue
            default:
                break
            }
            position = end
        }
        guard width > 0, !components.isEmpty else { throw Failure(description: "no JPEG frame") }

        // Dequantize + inverse DCT into one sample plane per component.
        var planes: [[UInt8]] = []
        for c in components {
            let planeWidth = c.paddedPerLine * 8
            var plane = [UInt8](repeating: 0, count: planeWidth * c.paddedPerColumn * 8)
            let q = quant[c.quantTable]
            var block = [Float](repeating: 0, count: 64)
            var out = [UInt8](repeating: 0, count: 64)
            for row in 0..<c.paddedPerColumn {
                for column in 0..<c.paddedPerLine {
                    let base = (row * c.paddedPerLine + column) * 64
                    for k in 0..<64 { block[k] = Float(c.coefficients[base + k] * q[k]) }
                    inverseDCT(block, into: &out)
                    for y in 0..<8 {
                        let target = (row * 8 + y) * planeWidth + column * 8
                        for x in 0..<8 { plane[target + x] = out[y * 8 + x] }
                    }
                }
            }
            planes.append(plane)
        }

        // Color conversion (nearest upsampling of subsampled chroma) to opaque BGRA.
        let rgb = components.count == 3
            && (adobeTransform == 0 || (adobeTransform == nil && components.map(\.id) == Array("RGB".utf8)))
        var bgra = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                var samples: [Float] = []
                for (index, c) in components.enumerated() {
                    let sx = x * c.h / hMax, sy = y * c.v / vMax
                    samples.append(Float(planes[index][sy * c.paddedPerLine * 8 + sx]))
                }
                let r: Float, g: Float, b: Float
                if samples.count == 1 {
                    (r, g, b) = (samples[0], samples[0], samples[0])
                } else if rgb {
                    (r, g, b) = (samples[0], samples[1], samples[2])
                } else {
                    let (yy, cb, cr) = (samples[0], samples[1] - 128, samples[2] - 128)
                    (r, g, b) = (yy + 1.402 * cr, yy - 0.344136 * cb - 0.714136 * cr, yy + 1.772 * cb)
                }
                let o = (y * width + x) * 4
                bgra[o] = clamp(b)
                bgra[o + 1] = clamp(g)
                bgra[o + 2] = clamp(r)
            }
        }
        return Image(width: width, height: height, bgra: bgra)
    }

    private static func decodeScan(
        _ components: inout [Component], scan: [Int], reader: inout BitReader, dc: [Huffman], ac: [Huffman],
        mcusPerLine: Int, mcusPerColumn: Int, restartInterval: Int
    ) throws {
        func block(_ index: Int, row: Int, column: Int) throws {
            var c = components[index]
            let base = (row * c.paddedPerLine + column) * 64
            let t = Int(try reader.decode(dc[c.dcTable]))
            c.predictor += reader.receiveExtend(t)
            c.coefficients[base] = c.predictor
            var k = 1
            while k < 64 {
                let rs = Int(try reader.decode(ac[c.acTable]))
                let s = rs & 15, r = rs >> 4
                if s == 0 {
                    if r < 15 { break }
                    k += 16
                    continue
                }
                k += r
                guard k < 64 else { break }
                c.coefficients[base + zigzag[k]] = reader.receiveExtend(s)
                k += 1
            }
            components[index] = c
        }

        let single = scan.count == 1
        let total = single
            ? components[scan[0]].blocksPerLine * components[scan[0]].blocksPerColumn
            : mcusPerLine * mcusPerColumn
        for n in 0..<total {
            if restartInterval > 0, n > 0, n % restartInterval == 0 {
                reader.restart()
                for index in scan { components[index].predictor = 0 }
            }
            if single {
                let c = components[scan[0]]
                try block(scan[0], row: n / c.blocksPerLine, column: n % c.blocksPerLine)
            } else {
                let mcuRow = n / mcusPerLine, mcuColumn = n % mcusPerLine
                for index in scan {
                    let c = components[index]
                    for v in 0..<c.v {
                        for h in 0..<c.h {
                            try block(index, row: mcuRow * c.v + v, column: mcuColumn * c.h + h)
                        }
                    }
                }
            }
        }
    }

    private static let cosines: [Float] = (0..<64).map { i in
        let (x, u) = (i / 8, i % 8)
        let scale: Float = u == 0 ? 1 / Float(2).squareRoot() : 1
        return scale * Float(cos(Double(2 * x + 1) * Double(u) * Double.pi / 16))
    }

    /// Separable 8x8 inverse DCT, level-shifted and clamped.
    private static func inverseDCT(_ input: [Float], into output: inout [UInt8]) {
        var temp = [Float](repeating: 0, count: 64)
        for y in 0..<8 {
            for x in 0..<8 {
                var sum: Float = 0
                for u in 0..<8 { sum += cosines[x * 8 + u] * input[y * 8 + u] }
                temp[y * 8 + x] = sum / 2
            }
        }
        for x in 0..<8 {
            for y in 0..<8 {
                var sum: Float = 0
                for v in 0..<8 { sum += cosines[y * 8 + v] * temp[v * 8 + x] }
                output[y * 8 + x] = clamp(sum / 2 + 128)
            }
        }
    }

    private static func clamp(_ value: Float) -> UInt8 {
        UInt8(max(0, min(255, value.rounded())))
    }
}
