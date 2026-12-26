import Foundation
#if canImport(CoreText)
import CoreText
#elseif os(Linux)
import Glibc
#endif

/// SVG text uses the same path renderer as geometric shapes. Request outlines
/// in font units so there is no intervening hinted bitmap or 8-bit mask.
enum IconText {
    static func outline(_ text: String, origin: SIMD2<Float>, size: Float, newRoman: Bool = false) -> IconPath? {
        guard size > 0, !text.isEmpty else { return nil }
        #if canImport(CoreText)
        let name = (newRoman ? "TimesNewRomanPSMT" : "Times-Roman") as CFString
        let units = CGFloat(CTFontGetUnitsPerEm(CTFontCreateWithName(name, 0, nil)))
        let font = CTFontCreateWithName(name, units, nil)
        // CoreSVG passes its letter spacing as the kern. A zero turns off the
        // font's own kerning pairs.
        let attr = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTKernAttributeName as String): 0
        ])
        let line = CTLineCreateWithAttributedString(attr)
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return nil }
        var result = IconPath()
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            var glyphs = Array(repeating: CGGlyph(), count: count)
            var positions = Array(repeating: CGPoint.zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            for (glyph, position) in zip(glyphs, positions) {
                guard let path = CTFontCreatePathForGlyph(font, glyph, nil) else { continue }
                path.applyWithBlock { item in
                    let element = item.pointee
                    func point(_ i: Int) -> IconPath.Point {
                        let p = element.points[i]
                        return .init(Float(p.x + position.x), Float(p.y + position.y))
                    }
                    switch element.type {
                    case .moveToPoint: result.move(point(0))
                    case .addLineToPoint: result.line(point(0))
                    case .addQuadCurveToPoint: result.quadratic(point(0), point(1))
                    case .addCurveToPoint: result.cubic(point(0), point(1), point(2))
                    case .closeSubpath: result.close()
                    @unknown default: break
                    }
                }
            }
        }
        let scale = size / Float(units)
        #elseif os(Linux)
        guard let face = newRoman ? timesNewRoman : times ?? timesNewRoman,
              let (outline, units) = shape(text, font: face) else { return nil }
        var result = outline
        let scale = size / units
        #else
        return nil
        #endif
        #if canImport(CoreText) || os(Linux)
        result.scale = SIMD2(scale, -scale)
        result.translation = origin
        result.fontSize = size
        return result
        #endif
    }

    #if os(Linux)
    private struct Face {
        let path: String
        let index: UInt32
    }

    // macOS resolves the default serif to Times-Roman. The iOS runtime
    // substitutes Times New Roman when the original family is unavailable.
    private static let times = installed("Times", postscript: "Times-Roman")
    private static let timesNewRoman: Face? = {
        let fm = FileManager.default
        let env = ProcessInfo.processInfo.environment
        var roots = [env["SIMULATOR_ROOT"], env["IPHONE_SIMULATOR_ROOT"]].compactMap { $0 }
        let data = env["XDG_DATA_HOME"] ?? fm.homeDirectoryForCurrentUser.path + "/.local/share"
        let runtimes = data + "/x86sim/runtimes"
        if let installed = try? fm.contentsOfDirectory(atPath: runtimes) {
            for name in installed.sorted(by: { $0.localizedStandardCompare($1) == .orderedDescending })
                where name.hasPrefix("ios-") {
                roots.append(runtimes + "/" + name + "/RuntimeRoot")
            }
        }
        for root in roots {
            let path = root + "/System/Library/Fonts/Core/TimesNewRoman.ttf"
            if fm.isReadableFile(atPath: path) { return Face(path: path, index: 0) }
        }
        return installed("Times New Roman", postscript: "TimesNewRomanPSMT")
    }()

    private static func installed(_ family: String, postscript: String) -> Face? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/fc-match")
        process.arguments = ["-f", "%{postscriptname}\\n%{index}\\n%{file}", family]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let dataOut = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let names = String(decoding: dataOut, as: UTF8.self).split(separator: "\n")
        guard names.count == 3, names[0] == postscript, let index = UInt32(names[1]) else { return nil }
        return Face(path: String(names[2]), index: index)
    }

    private final class Builder {
        var path = IconPath()
        var offset = IconPath.Point.zero

        static func get(_ raw: UnsafeMutableRawPointer) -> Builder {
            Unmanaged<Builder>.fromOpaque(raw).takeUnretainedValue()
        }
    }

    // HarfBuzz is already a runtime dependency of librsvg. Loading its draw
    // API conditionally also accommodates hosts with an older HarfBuzz.
    private static func shape(_ text: String, font file: Face) -> (IconPath, Float)? {
        typealias Handle = OpaquePointer
        typealias DataPointer = UnsafeMutableRawPointer
        typealias Release = @convention(c) (Handle) -> Void
        typealias Begin = @convention(c) (Handle, DataPointer, Handle, Float, Float, DataPointer?) -> Void
        typealias Quad = @convention(c) (Handle, DataPointer, Handle, Float, Float, Float, Float, DataPointer?) -> Void
        typealias Cubic = @convention(c) (Handle, DataPointer, Handle, Float, Float, Float, Float, Float, Float, DataPointer?) -> Void
        typealias End = @convention(c) (Handle, DataPointer, Handle, DataPointer?) -> Void
        typealias Draw = @convention(c) (Handle, UInt32, Handle, DataPointer) -> Void
        guard let library = dlopen("libharfbuzz.so.0", RTLD_LOCAL | RTLD_LAZY) else { return nil }
        defer { dlclose(library) }
        func symbol<T>(_ name: String, _ type: T.Type) -> T? {
            guard let p = dlsym(library, name) else { return nil }
            return unsafeBitCast(p, to: T.self)
        }
        guard let openFile = symbol("hb_blob_create_from_file_or_fail", (@convention(c) (UnsafePointer<CChar>) -> Handle?).self),
              let destroyBlob = symbol("hb_blob_destroy", Release.self),
              let makeFace = symbol("hb_face_create", (@convention(c) (Handle, UInt32) -> Handle).self),
              let destroyFace = symbol("hb_face_destroy", Release.self),
              let units = symbol("hb_face_get_upem", (@convention(c) (Handle) -> UInt32).self),
              let makeFont = symbol("hb_font_create", (@convention(c) (Handle) -> Handle).self),
              let destroyFont = symbol("hb_font_destroy", Release.self),
              let makeDraw = symbol("hb_draw_funcs_create", (@convention(c) () -> Handle).self),
              let destroyDraw = symbol("hb_draw_funcs_destroy", Release.self),
              let move = symbol("hb_draw_funcs_set_move_to_func", (@convention(c) (Handle, Begin, DataPointer?, DataPointer?) -> Void).self),
              let line = symbol("hb_draw_funcs_set_line_to_func", (@convention(c) (Handle, Begin, DataPointer?, DataPointer?) -> Void).self),
              let quad = symbol("hb_draw_funcs_set_quadratic_to_func", (@convention(c) (Handle, Quad, DataPointer?, DataPointer?) -> Void).self),
              let cubic = symbol("hb_draw_funcs_set_cubic_to_func", (@convention(c) (Handle, Cubic, DataPointer?, DataPointer?) -> Void).self),
              let close = symbol("hb_draw_funcs_set_close_path_func", (@convention(c) (Handle, End, DataPointer?, DataPointer?) -> Void).self),
              let draw = symbol("hb_font_draw_glyph", Draw.self) ?? symbol("hb_font_get_glyph_shape", Draw.self),
              let makeBuffer = symbol("hb_buffer_create", (@convention(c) () -> Handle).self),
              let destroyBuffer = symbol("hb_buffer_destroy", Release.self),
              let add = symbol("hb_buffer_add_utf8", (@convention(c) (Handle, UnsafePointer<CChar>, Int32, UInt32, Int32) -> Void).self),
              let guess = symbol("hb_buffer_guess_segment_properties", Release.self),
              let shape = symbol("hb_shape", (@convention(c) (Handle, Handle, DataPointer?, UInt32) -> Void).self),
              let infos = symbol("hb_buffer_get_glyph_infos", (@convention(c) (Handle, UnsafeMutablePointer<UInt32>) -> UnsafePointer<UInt32>?).self),
              let positions = symbol("hb_buffer_get_glyph_positions", (@convention(c) (Handle, UnsafeMutablePointer<UInt32>) -> UnsafePointer<Int32>?).self),
              let blob = openFile(file.path) else { return nil }
        defer { destroyBlob(blob) }
        let face = makeFace(blob, file.index)
        defer { destroyFace(face) }
        let font = makeFont(face), funcs = makeDraw(), buffer = makeBuffer()
        defer { destroyBuffer(buffer); destroyDraw(funcs); destroyFont(font) }
        move(funcs, { _, raw, _, x, y, _ in
            let b = Builder.get(raw)
            b.path.move(b.offset + .init(x, y))
        }, nil, nil)
        line(funcs, { _, raw, _, x, y, _ in
            let b = Builder.get(raw)
            b.path.line(b.offset + .init(x, y))
        }, nil, nil)
        quad(funcs, { _, raw, _, x, y, u, v, _ in
            let b = Builder.get(raw)
            b.path.quadratic(b.offset + .init(x, y), b.offset + .init(u, v))
        }, nil, nil)
        cubic(funcs, { _, raw, _, x, y, u, v, s, t, _ in
            let b = Builder.get(raw)
            b.path.cubic(b.offset + .init(x, y), b.offset + .init(u, v), b.offset + .init(s, t))
        }, nil, nil)
        close(funcs, { _, raw, _, _ in Builder.get(raw).path.close() }, nil, nil)
        add(buffer, text, -1, 0, -1)
        guess(buffer)
        // hb_feature_t is a tag, a value and a range. CoreSVG draws without
        // the font's kerning pairs.
        var kern: [UInt32] = [0x6b65726e, 0, 0, .max]
        shape(font, buffer, &kern, 1)
        var count: UInt32 = 0, positionCount: UInt32 = 0
        guard let glyphs = infos(buffer, &count), let layout = positions(buffer, &positionCount),
              count == positionCount, count > 0, units(face) > 0 else { return nil }
        let builder = Builder()
        var pen = IconPath.Point.zero
        // hb_glyph_info_t and hb_glyph_position_t both have a fixed
        // five-word ABI, with advances followed by offsets in the latter.
        for i in stride(from: 0, to: Int(count) * 5, by: 5) {
            guard glyphs[i] != 0 else { return nil }
            builder.offset = pen + .init(Float(layout[i + 2]), Float(layout[i + 3]))
            draw(font, glyphs[i], funcs, Unmanaged.passUnretained(builder).toOpaque())
            pen += .init(Float(layout[i]), Float(layout[i + 1]))
        }
        return (builder.path, Float(units(face)))
    }
    #endif
}
