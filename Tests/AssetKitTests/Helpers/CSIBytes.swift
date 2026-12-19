import Foundation

/// A TVL payload of a CSI blob, by tag.
func tvl(_ tag: UInt32, in csi: Data) -> [UInt8]? {
    let bytes = [UInt8](csi)
    func le32(_ o: Int) -> UInt32 {
        UInt32(bytes[o]) | UInt32(bytes[o + 1]) << 8 | UInt32(bytes[o + 2]) << 16 | UInt32(bytes[o + 3]) << 24
    }
    let tvlLength = Int(le32(168))
    var p = 184
    while p < 184 + tvlLength {
        let kind = le32(p), length = Int(le32(p + 4))
        if kind == tag { return Array(bytes[p + 8..<p + 8 + length]) }
        p += 8 + length
    }
    return nil
}

func hex(_ s: String) -> [UInt8] {
    var out: [UInt8] = []
    var i = s.startIndex
    while i < s.endIndex {
        let j = s.index(i, offsetBy: 2)
        out.append(UInt8(s[i..<j], radix: 16)!)
        i = j
    }
    return out
}
