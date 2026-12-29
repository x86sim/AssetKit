import Foundation

extension SVGSource {
    /// Cairo can map 5% coverage to 12/255 instead of the nearest 13/255.
    /// Quantize explicit fill alpha once for the 8-bit raster fallbacks.
    /// Keep the original SVG in the vector slot, including its precision.
    static func rasterFillOpacity(_ bytes: Data) -> Data {
        guard bytes.range(of: Data("fill-opacity".utf8)) != nil,
              let xml = String(data: bytes, encoding: .utf8),
              !xml.contains("<!DOCTYPE") else { return bytes }

        // Match complete start tags, skipping comments and CDATA. Consume
        // quoted values atomically so embedded text is never an attribute.
        let tags = #/<!--(?s:.*?)-->|<!\[CDATA\[(?s:.*?)\]\]>|<(?:rect|circle|ellipse|path|polygon|polyline)\s(?:[^"'<>]|"[^"]*"|'[^']*')*>/#
        let attributes = #/\sfill-opacity\s*=\s*(?:"([0-9]*\.[0-9]+)"|'([0-9]*\.[0-9]+)')|"[^"]*"|'[^']*'/#
        let result = xml.replacing(tags) { tag in
            guard !tag.output.hasPrefix("<!") else { return String(tag.output) }
            return String(tag.output).replacing(attributes) { match in
                guard let number = match.1 ?? match.2, let alpha = Double(number),
                      alpha > 0, alpha < 1 else { return String(match.0) }
                let rounded = (alpha * 255).rounded() / 255
                guard rounded != alpha else { return String(match.0) }
                return match.0.replacingOccurrences(of: number, with: String(rounded))
            }
        }
        return Data(result.utf8)
    }
}
