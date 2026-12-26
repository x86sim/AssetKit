import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Whether an unfilled Icon Composer SVG layer is light, so that it takes
/// the light background's fill in dark (`automaticDarkFill`). actool 27.3
/// doesn't look at pixels: the layer is light when every color the SVG
/// paints has a lightness of 0.85 or more (`IconComposerCompiler.isLight`),
/// whatever its coverage, opacity or visibility. A white square with a black
/// one hidden under it, clipped away, at opacity 0, of size 0, with
/// `display="none"` or outside the canvas is not light; neither is 97 %
/// white beside 3 % black. An SVG that paints no color is light.
///
/// What counts (`Walk.colors`): the fill, black unless set, and the stroke in
/// force for every shape, `<text>` included, in the tree CoreSVG builds of
/// `<svg>`, `<g>` and `<symbol>` elements. A `<use>` gives way to the element it
/// names, a `<symbol>` too, and paints set around the use no longer count
/// there. Of a gradient every stop counts, also those from its `href`. Not
/// counted: the content of `<defs>`, `<a>`, `<switch>`, `<clipPath>`, `<mask>`,
/// `<pattern>` and `<marker>`, `<tspan>`s, `<image>`s, `currentColor` and what
/// CoreSVG can't read as a color: `transparent`, `rebeccapurple`, `#ffffff00`
/// or a `url()` to nothing. Properties come from the `style` attribute, then
/// the attribute, then the `<style>` sheet (`StyleSheet`): actool takes a
/// `fill="#fff"` over a class rule that says black, even an `!important` one.
enum SVGPaints {
    typealias Color = IconComposerCompiler.IconColor

    struct Layer {
        var light: Bool
        var raster: Data
        var size = SIMD2<Float>(1024, 1024)
        var tinted: Data?
        var drawing: Drawing?
        /// What the layer covers, for its glass and for a fill (`State.shaped`).
        var shape: Drawing?
        /// The same for librsvg, if there is no drawing.
        var mask: Data?
        var isTooDeep = false
    }

    /// Every walk over the tree recurses. librsvg draws no deeper trees either.
    static let maximumDepth = 256
    /// Every use can double the document.
    private static let maximumCount = 100_000

    static func isLight(_ data: Data) -> Bool { layer(data).light }

    /// Keep the vector source intact. Only the copy handed to librsvg needs
    /// Icon Composer's paint precedence and its sRGB representation of color().
    static func layer(_ data: Data) -> Layer {
        let tree = TreeBuilder()
        let parser = XMLParser(data: data)
        parser.delegate = tree
        // FoundationXML can return true after reporting a well-formedness error.
        guard parser.parse(), parser.parserError == nil, !tree.isTooDeep, let root = tree.root else {
            return Layer(light: false, raster: data, isTooDeep: tree.isTooDeep)
        }
        let walk = Walk(root)
        let light = walk.colors(root).allSatisfy { IconComposerCompiler.isLight(.solid($0)) }
        let shape = drawing(root, walk: walk, isShape: true)
        let drawing = shape == nil ? nil : drawing(root, walk: walk)
        var changes = false
        for symbol in root.children where symbol.name == "symbol" {
            // A top-level symbol draws in place even without a use.
            symbol.qualifiedName = "g"
            changes = true
        }
        var needsTint = false
        func prepare(_ node: Node, in parent: State) {
            let paint = walk.attributes(node), own = parent.entering(paint, walk)
            node.overrides = walk.overrides(node, paint: paint, hasCSS: !walk.sheet.isEmpty) + own.overrides(node, paint)
            if !node.overrides.isEmpty || node.normalized != node.attributes { changes = true }
            if node.name == "stop", let value = paint["stop-color"], let c = stopColor(value) {
                node.stop = c
                if c.x != c.y || c.y != c.z {
                    node.overrides += ";stop-color:\(rgb(c)) !important"
                    node.tint = rgb(SIMD4(repeating: c.w))
                    needsTint = true
                    changes = true
                }
            }
            node.children.forEach { prepare($0, in: own) }
            if node.name.hasSuffix("Gradient"), walk.premultiply(node) { changes = true }
        }
        prepare(root, in: State())
        var mask: Data?
        if drawing == nil {
            State.shape(root, walk)
            mask = root.svg(mask: true)
        }
        return Layer(light: light, raster: changes ? root.svg() : data, size: canvas(root, walk),
                     tinted: needsTint ? root.svg(tinted: true) : nil, drawing: drawing,
                     shape: drawing == nil ? nil : shape, mask: mask)
    }

    /// Preserve vector paint and coverage until the layer has been composited.
    /// Flattening to 8-bit straight RGBA here would quantize opacity twice.
    struct Drawing {
        let viewBox: SIMD4<Float>
        var elements: [Element]
        var includesReference = false
        /// Everything is white and stands for another paint.
        var isShape = false
        /// The only shape there is becomes a mask for the paint (`settled`).
        var isCut = false

        enum Element {
            case shape(Shape)
            case group([Element], opacity: Float)
            /// Like any clip, a mask applies to each of the elements on its own.
            case masked([Element], mask: IconMask)
        }

        struct Shape {
            var frame: SIMD4<Float>
            let ellipse: Bool
            var paint: Paint?
            var strokeWidth: Float = 0
            var path: IconPath?
            var stroke: IconStroke?
            var exact: Exact?
        }

        /// Where a box, a circle or an ellipse is, as CoreGraphics keeps it:
        /// a path by its points, anything else as a square and a transform.
        struct Exact {
            let low, size: SIMD2<Double>
            var isPath = false
        }

        enum Paint {
            case solid(SIMD4<Float>)
            case gradient(Gradient)
            case bitmap(Bitmap)
            case pattern(Pattern)
        }

        struct Pattern {
            let tile: SIMD4<Float>
            let rect: SIMD4<Float>
            let color: SIMD4<Float>
        }

        struct Bitmap {
            let frame: SIMD4<Float>
            let width, height: Int
            let pixels: [IconComposerCompiler.Pixel]
            let opacity: Float
        }

        struct Gradient {
            var start, end: SIMD2<Float>
            var stops: [Stop]
            var radial = false
            var units: SIMD2<Float> = .one
        }

        struct Stop {
            let offset: Float
            let linear: SIMD3<Float>
            let alpha: Float
        }
    }

    /// The number a text starts with, as strtod reads it, and what follows.
    private static func scan(_ text: Substring) -> (digits: Substring, rest: Substring)? {
        var rest = text
        func take(_ set: String) -> Bool {
            guard let c = rest.first, set.contains(c) else { return false }
            rest.removeFirst()
            return true
        }
        func digits() -> Bool {
            let start = rest.startIndex
            rest = rest.drop { ("0"..."9").contains($0) }
            return rest.startIndex != start
        }
        _ = take("+-")
        let whole = digits(), fraction = take(".") && digits()
        guard whole || fraction else { return nil }
        let mantissa = rest
        if take("eE") {
            _ = take("+-")
            if !digits() { rest = mantissa }
        }
        return (text[..<rest.startIndex], rest)
    }

    private static let units = ["in": 72, "cm": 72 / 2.54, "mm": 72 / 25.4]

    /// An attribute's number. CoreSVG knows three units and ignores anything
    /// else that follows, percent signs included: 20em is 20.
    private static func double(_ text: String?) -> Double? {
        guard let text = text?.drop(while: { $0 == "," || $0.isWhitespace }), let (digits, rest) = scan(text),
              let value = Double(digits) else { return nil }
        let unit = rest.isEmpty ? 1 : units[rest.drop(while: \.isWhitespace).lowercased()] ?? 1
        let limit = Double(Float.greatestFiniteMagnitude)
        return min(max(value * unit, -limit), limit)
    }

    private static func number(_ text: String?) -> Float? { double(text).map { Float($0) } }

    /// The size CoreSVG gives a document: the root's own, where a percentage is
    /// of the view box, or else for each side that of the view box.
    private static func canvas(_ root: Node, _ walk: Walk) -> SIMD2<Float> {
        let attributes = walk.attributes(root)
        let box = attributes["viewBox"]?.split { $0 == "," || $0.isWhitespace }.map { number(String($0)) ?? 0 } ?? []
        func side(_ key: String, _ whole: Float?) -> Float {
            let text = attributes[key] ?? "", value = number(text) ?? 0
            let size = text.contains("%") ? value * (whole ?? 0) / 100 : value
            return size >= 1 ? size : whole ?? 1024
        }
        let view = box.count >= 4 && box[2] > 0 && box[3] > 0 ? SIMD2(box[2], box[3]) : nil
        return SIMD2(side("width", view?.x), side("height", view?.y))
    }

    /// The box a closed path draws. CoreGraphics recognizes one by its corners.
    private static func closedBox(_ points: [SIMD2<Float>]) -> SIMD4<Float>? {
        guard points.count == 4 || (points.count == 5 && points[4] == points[0]) else { return nil }
        let (a, b, c, d) = (points[0], points[1], points[2], points[3])
        guard (a.x == b.x && b.y == c.y && c.x == d.x && d.y == a.y) || (a.y == b.y && b.x == c.x && c.y == d.y && d.x == a.x),
              points.allSatisfy({ max(-$0.min(), $0.max()) <= IconStroke.reach }) else { return nil }
        let low = pointwiseMin(a, c), size = pointwiseMax(a, c) - low
        return size.min() > 0 ? SIMD4(low.x, low.y, size.x, size.y) : nil
    }

    /// What a node passes on to its children in CoreSVG. A value it can't
    /// read leaves the parent's in place.
    private struct State {
        enum Paint {
            case none, solid(SIMD4<Float>), server(Node)

            var isNone: Bool { if case .none = self { true } else { false } }
        }

        var fill = Paint.solid(SIMD4(0, 0, 0, 1))
        var stroke = Paint.none
        /// A solid paint keeps the opacity in force where it was set. A
        /// gradient takes the product of all of them down to the shape.
        var fillAlpha: Float = 1, strokeAlpha: Float = 1
        var fillOpacity: Float = 1, strokeOpacity: Float = 1
        /// CoreSVG draws a translucent element with the product of all the
        /// opacities down to it, in the layers its ancestors have opened with
        /// theirs: 0.5 in 0.5 ends up at 0.125.
        var opacity: Float = 1
        /// The closest values set.
        private var lastOpacity: Float = 1, lastStrokeOpacity: Float = 1
        /// Whether the closest fill attribute names a color, not where to get
        /// one, and can be read.
        var hasFillColor = true
        private var color = SIMD4<Float>(0, 0, 0, 1)
        private var values: [String: String] = [:]

        private static let keywords: [String: Set<String>] = [
            "fill-rule": ["nonzero", "evenodd"], "stroke-linecap": ["butt", "round", "square"],
            "stroke-linejoin": ["miter", "round", "bevel"],
        ]
        private static let numbers = ["stroke-width", "stroke-dasharray", "stroke-miterlimit", "font-size",
                                      "font-weight", "letter-spacing"]

        subscript(_ key: String) -> String? { values[key] }
        func number(_ key: String, default value: Float) -> Float { SVGPaints.number(values[key]) ?? value }
        var isDashed: Bool {
            values["stroke-dasharray"]?.split { $0 == "," || $0.isWhitespace }
                .contains { SVGPaints.number(String($0)) ?? 0 != 0 } ?? false
        }

        func entering(_ attributes: [String: String], _ walk: Walk) -> State {
            var own = self
            if let a = SVGPaints.number(attributes["fill-opacity"]) { own.fillOpacity *= GlassRender.sat(a) }
            if let a = SVGPaints.number(attributes["stroke-opacity"]) {
                own.strokeOpacity *= GlassRender.sat(a)
                own.lastStrokeOpacity = a
            }
            if let a = SVGPaints.number(attributes["opacity"]) {
                own.opacity *= GlassRender.sat(a)
                own.lastOpacity = a
            }
            if let color = attributes["color"].flatMap(SVGPaints.drawnColor) { own.color = color }
            func paint(_ key: String, _ opacity: Float) -> (Paint, Float)? {
                guard let text = attributes[key] else { return nil }
                if text == "none" { return (.none, opacity) }
                if text == "currentColor" {
                    // A color on the same element is taken as it is, without
                    // the opacity. One that can't be read is black.
                    guard let value = attributes["color"] else { return (.solid(own.color), opacity) }
                    return (.solid(SVGPaints.drawnColor(value) ?? SIMD4(0, 0, 0, 1)), 1)
                }
                if let server = walk.server(text) { return (.server(server), opacity) }
                return SVGPaints.drawnColor(text).map { (.solid($0), opacity) }
            }
            if let paint = paint("fill", own.fillOpacity) { (own.fill, own.fillAlpha) = paint }
            if let fill = attributes["fill"] { own.hasFillColor = SVGPaints.drawnColor(fill) != nil }
            if let paint = paint("stroke", own.strokeOpacity) { (own.stroke, own.strokeAlpha) = paint }
            for (key, names) in Self.keywords {
                if let value = attributes[key], names.contains(value) { own.values[key] = value }
            }
            for key in Self.numbers where SVGPaints.number(attributes[key]) != nil { own.values[key] = attributes[key] }
            for key in ["font-family", "text-anchor"] {
                if let value = attributes[key] { own.values[key] = value }
            }
            return own
        }

        /// IconRendering takes what a layer covers from a copy of the document.
        /// Its root has no attributes. Every shape is filled with white, painted
        /// or not, and a stroke is white wherever there is one. Opacities are 1,
        /// but a group or a stroke at 0 stays that way. CoreSVG multiplies the
        /// opacities of a fill and a stroke down to the shape, so that those set
        /// on a group still count. Images and nested documents don't change.
        func shaped(_ node: Node, _ attributes: [String: String], _ walk: Walk) -> [String: String] {
            guard node.parent != nil else { return [:] }
            var result = attributes
            let own = entering(attributes, walk)
            if ["g", "symbol"].contains(node.name) {
                if own.lastOpacity > 0 { result["opacity"] = "1" }
            } else if shapes.contains(node.name) {
                result.merge(["opacity": "1", "fill": "white", "fill-opacity": "1"]) { $1 }
                if !own.stroke.isNone { result["stroke"] = "white" }
                if own.lastStrokeOpacity > 0 { result["stroke-opacity"] = "1" }
            }
            return result
        }

        /// What librsvg reads in another way. CoreSVG multiplies opacities and
        /// ignores units.
        func overrides(_ node: Node, _ attributes: [String: String]) -> String {
            var style = ""
            func write(_ key: String, _ value: Float) { style += ";\(key):\(value) !important" }
            if let text = attributes["opacity"], let value = SVGPaints.number(text), opacity != 1 || text.hasSuffix("%") {
                write("opacity", value < 1 ? opacity : 1)
            }
            guard shapes.contains(node.name) else { return style }
            func total(_ paint: Paint, _ alpha: Float, _ all: Float) -> Float { if case .server = paint { all } else { alpha } }
            if fillOpacity != 1 { write("fill-opacity", total(fill, fillAlpha, fillOpacity)) }
            if strokeOpacity != 1 { write("stroke-opacity", total(stroke, strokeAlpha, strokeOpacity)) }
            for key in ["stroke-width", "font-size"] {
                if let text = values[key], let value = SVGPaints.number(text), Float(text) == nil { write(key, value) }
            }
            return style
        }

        /// The copy as styles. librsvg doesn't multiply the opacities.
        static func shape(_ node: Node, _ walk: Walk, in parent: State = State()) {
            guard !["mask", "clipPath", "pattern"].contains(node.name) else { return }
            let attributes = parent.shaped(node, walk.attributes(node), walk)
            let own = parent.entering(attributes, walk)
            if shapes.contains(node.name) {
                node.shape = ";fill:white !important;fill-opacity:\(own.fillAlpha) !important;opacity:1 !important"
                    + ";stroke:\(own.stroke.isNone ? "none" : "white") !important;stroke-opacity:\(own.strokeAlpha) !important"
            } else if ["g", "symbol", "use"].contains(node.name), own.lastOpacity > 0 {
                node.shape = ";opacity:1 !important"
            }
            node.children.forEach { shape($0, walk, in: own) }
        }
    }

    /// The document as vectors, or nil for librsvg to draw it. CoreSVG's list
    /// of names decides which is which: what it knows and this doesn't goes to
    /// librsvg (transforms, filters, dashes, the even-odd rule). What it
    /// doesn't know has no effect in actool either, e.g. markers, paint-order
    /// and mix-blend-mode.
    private static func drawing(_ root: Node, walk: Walk, isShape: Bool = false) -> Drawing? {
        let view: SIMD4<Float>
        if let box = root.attributes["viewBox"] {
            let values = box.split { $0 == "," || $0.isWhitespace }.map { Float($0) ?? .nan }
            guard values.count == 4, values.allSatisfy(\.isFinite) else { return nil }
            view = SIMD4(values[0], values[1], values[2], values[3])
        } else {
            guard let w = number(root.attributes["width"]), let h = number(root.attributes["height"]) else { return nil }
            view = SIMD4(0, 0, w, h)
        }
        let fits = ["xMidYMid", "xMidYMid meet"]
        guard view.z > 0, view.w > 0, fits.contains(root.attributes["preserveAspectRatio"] ?? "xMidYMid") else { return nil }
        func fraction(_ raw: String) -> Float? {
            raw.hasSuffix("%") ? number(raw).map { $0 / 100 } : number(raw)
        }
        func gradient(_ node: Node, frame: SIMD4<Float>, alpha: Float) -> Drawing.Paint? {
            let (attributes, children) = walk.gradient(node)
            var stops = [Drawing.Stop]()
            var last: Float = 0
            for child in children {
                let style = walk.attributes(child)
                // A stop at 0 after another moves to that one's place.
                let own = fraction(style["offset"] ?? "0") ?? 0, offset = own == 0 ? last : own
                last = offset
                // CoreGraphics makes no gradient of a stop outside.
                guard (0...1).contains(offset) else { return .solid(.zero) }
                let color = linearStop(style["stop-color"] ?? "black") ?? .zero
                stops.insert(.init(offset: offset, linear: color, alpha: GlassRender.sat(number(style["stop-opacity"]) ?? 1) * alpha),
                             at: 1 + (stops.lastIndex { $0.offset <= offset } ?? -1))
            }
            guard attributes["gradientTransform"] == nil else { return nil }
            guard !stops.isEmpty else { return .solid(.zero) }
            // In user space, 100% is one unit. The spread method has no effect.
            let user = attributes["gradientUnits"]?.hasPrefix("u") ?? false
            let origin = user ? .zero : SIMD2(frame.x, frame.y), units = user ? .one : SIMD2(frame.z, frame.w)
            func point(_ x: String, _ y: String, _ fallback: SIMD2<Float>) -> SIMD2<Float> {
                let p = SIMD2(attributes[x].flatMap(fraction) ?? fallback.x, attributes[y].flatMap(fraction) ?? fallback.y)
                return origin + p * units
            }
            if node.name == "radialGradient" {
                guard attributes["fx"] == nil, attributes["fy"] == nil, attributes["fr"] == nil else { return nil }
                let center = point("cx", "cy", .init(repeating: 0.5))
                let radius = max(0, attributes["r"].flatMap(fraction) ?? 0.5)
                return .gradient(.init(start: center, end: center + units * radius, stops: stops, radial: true))
            }
            return .gradient(.init(start: point("x1", "y1", .zero), end: point("x2", "y2", SIMD2(1, 0)), stops: stops, units: units))
        }
        /// CoreSVG's box of an element. Strokes don't count, but every point of
        /// a path does, and what isn't painted. Anything that isn't a shape, a
        /// title for one, takes up no space at the origin.
        func box(_ node: Node, _ overrides: [String: String] = [:]) -> SIMD4<Double> {
            let attributes = walk.attributes(node, overrides)
            func value(_ key: String) -> Double { double(attributes[key]) ?? 0 }
            switch node.name {
            case "use":
                return walk.resolve(node, overrides).map { box($0.target, $0.changes) } ?? .zero
            case "svg", "g", "symbol":
                return node.children.filter { !definitions.contains($0.name) }.reduce(.zero) { union, child in
                    let next = box(child)
                    // A box without an area gives way to the next one.
                    guard union.z > 0, union.w > 0 else { return next }
                    let low = pointwiseMin(union.lowHalf, next.lowHalf)
                    let high = pointwiseMax(union.lowHalf + union.highHalf, next.lowHalf + next.highHalf)
                    return SIMD4(lowHalf: low, highHalf: high - low)
                }
            case "rect", "image":
                return SIMD4(value("x"), value("y"), value("width"), value("height"))
            case "circle", "ellipse":
                let r = node.name == "circle" ? SIMD2(value("r"), value("r")) : SIMD2(value("rx"), value("ry"))
                return SIMD4(lowHalf: SIMD2(value("cx"), value("cy")) - r, highHalf: r * 2)
            case "line":
                let a = SIMD2(value("x1"), value("y1")), b = SIMD2(value("x2"), value("y2")), low = pointwiseMin(a, b)
                return SIMD4(lowHalf: low, highHalf: pointwiseMax(a, b) - low)
            case "path", "polygon", "polyline":
                let isPath = node.name == "path"
                guard let text = attributes[isPath ? "d" : "points"],
                      let box = IconPath.parse(text, commands: isPath)?.box else { return .zero }
                // The largest point of a polygon is never below zero.
                let high = pointwiseMax(box.lowHalf + box.highHalf, isPath ? -.init(repeating: .infinity) : .zero)
                return SIMD4(lowHalf: box.lowHalf, highHalf: high - box.lowHalf)
            default: return .zero
            }
        }
        // The region of a mask defaults to the box of its element plus 10% on
        // each side.
        func masked(_ source: [Drawing.Element], by mask: Node, box: SIMD4<Double>,
                    content: [Drawing.Element]) -> [Drawing.Element]? {
            func value(_ key: String, _ fallback: Double) -> Double {
                guard let raw = mask.attributes[key], let v = double(raw) else { return fallback }
                return v / (raw.hasSuffix("%") ? 100 : 1)
            }
            var region = SIMD4(value("x", -0.1), value("y", -0.1), value("width", 1.2), value("height", 1.2))
            if mask.attributes["maskUnits"] != "userSpaceOnUse" {
                region = SIMD4(lowHalf: box.lowHalf + region.lowHalf * box.highHalf, highHalf: region.highHalf * box.highHalf)
            }
            // Without a region there is no mask.
            guard region.z > 0, region.w > 0 else { return source }
            let unit = mask.attributes["maskContentUnits"] == "objectBoundingBox" ? SIMD4<Float>(box) : nil
            return IconMask(content, region: region, unit: unit).map { [.masked(source, mask: $0)] }
        }
        func enter(_ node: Node, _ attributes: [String: String], from parent: State) -> State {
            var state = parent.entering(attributes, walk)
            // The defaults are attributes of the root.
            if node === root && attributes["fill"] == nil { state.fillAlpha = state.fillOpacity }
            return state
        }
        /// A definition takes over from the elements around it in the document,
        /// not from where it is used, with the layers they open. A <defs> isn't
        /// one of them, and in the copy for a shape there are none.
        func context(_ node: Node) -> (state: State, layers: Float)? {
            var parent = isShape ? nil : node.parent
            while parent?.name == "defs" { parent = parent?.parent }
            let attributes = walk.attributes(node)
            guard attributes["mask"] == nil, attributes["clip-path"] == nil,
                  let outer = parent.map(context) ?? (State(), 1) else { return nil }
            let state = enter(node, attributes, from: outer.state)
            return (state, outer.layers * (number(attributes["opacity"]) ?? 1 < 1 ? state.opacity : 1))
        }
        var elements = [Drawing.Element]()
        var includesReference = false
        var references = Set<ObjectIdentifier>()
        var depth = 0, visited = 0, texts = 0
        var isCopy = isShape
        /// The size of a unit in pixels, of which a mask has a bitmap of its own.
        let size = canvas(root, walk)
        var scale = min(size.x / view.z, size.y / view.w)
        func visit(_ node: Node, parent: State, overrides: [String: String] = [:], into output: inout [Drawing.Element],
                   insideMask: Bool = false) -> Bool {
            // Each group with an opacity or a mask holds a canvas of its own,
            // and a chain of uses can double the document at every step.
            depth += 1
            visited += 1
            defer { depth -= 1 }
            guard depth <= 64, visited <= SVGPaints.maximumCount else { return false }
            if node.name == "use" {
                guard let (target, changes) = walk.resolve(node, overrides) else { return true }
                if target.name == "svg" {
                    includesReference = true
                    return true
                }
                guard references.insert(ObjectIdentifier(node)).inserted else { return false }
                defer { references.remove(ObjectIdentifier(node)) }
                return visit(target, parent: parent, overrides: changes, into: &output, insideMask: insideMask)
            }
            var attributes = walk.attributes(node, overrides)
            func value(_ key: String) -> Float? { number(attributes[key]) }
            func exact(_ key: String) -> Double { double(attributes[key]) ?? 0 }
            if isCopy { attributes = parent.shaped(node, attributes, walk) }
            let own = enter(node, attributes, from: parent)
            guard attributes["transform"] ?? "" == "" else { return false }
            // CoreSVG filters shapes, not groups.
            if let filter = walk.reference(attributes["filter"]), !filter.children.isEmpty,
               !["g", "symbol"].contains(node.name) { return false }
            if !insideMask, node.name != "text", let target = walk.reference(attributes["mask"]) {
                guard target.name == "mask", let around = context(target), references.insert(ObjectIdentifier(target)).inserted else { return false }
                defer { references.remove(ObjectIdentifier(target)) }
                var source = [Drawing.Element](), content = [Drawing.Element]()
                let before = texts, outside = scale
                guard visit(node, parent: parent, overrides: overrides, into: &source, insideMask: true), texts == before
                else { return false }
                scale = 1
                isCopy = false
                defer { (scale, isCopy) = (outside, isShape) }
                guard target.children.allSatisfy({ visit($0, parent: around.state, into: &content) }) else { return false }
                if around.layers < 1 { content = [.group(content, opacity: around.layers)] }
                guard let result = masked(source, by: target, box: box(node, overrides), content: content) else { return false }
                output += result
                return true
            }
            let clip = walk.reference(attributes["clip-path"])
            if clip != nil && node.name != "rect" { return false }
            let opacity = value("opacity") ?? 1 < 1 ? own.opacity : 1
            switch node.name {
            case "svg", "g", "symbol":
                var group = [Drawing.Element]()
                guard node.children.allSatisfy({ visit($0, parent: own, into: &group) }) else { return false }
                if node !== root && node.name == "svg" {
                    guard attributes["viewBox"] == nil, value("x") ?? 0 == 0, value("y") ?? 0 == 0 else { return false }
                    let width = value("width") ?? 0, height = value("height") ?? 0
                    guard width >= 1, height >= 1 else { return true }
                    for child in group {
                        guard case .shape(let shape) = child else { return false }
                        let r = shape.frame, d = shape.strokeWidth / 2
                        guard r.x >= d, r.y >= d, r.x + r.z + d <= width, r.y + r.w + d <= height else { return false }
                    }
                }
                if opacity == 1 { output += group } else if !group.isEmpty { output.append(.group(group, opacity: opacity)) }
                return true
            case "image":
                guard let link = attributes["href"] ?? attributes["xlink:href"],
                      link.hasPrefix("data:image/png;base64,"), let w = value("width"), let h = value("height"),
                      let png = Data(base64Encoded: String(link.dropFirst("data:image/png;base64,".count))),
                      let image = try? IconComposerCompiler.decodePNG(png) else { return false }
                guard w > 0, h > 0 else { return true }
                let fit = attributes["preserveAspectRatio"] ?? "xMidYMid"
                guard fits.contains(fit) || fit == "none" else { return false }
                let scale = min(w / Float(image.width), h / Float(image.height))
                let dw = fit == "none" ? w : scale * Float(image.width)
                let dh = fit == "none" ? h : scale * Float(image.height)
                let r = SIMD4((value("x") ?? 0) + (w - dw) / 2, (value("y") ?? 0) + (h - dh) / 2, dw, dh)
                let texture = Drawing.Bitmap(frame: r, width: image.width, height: image.height, pixels: image.pixels, opacity: opacity)
                output.append(.shape(.init(frame: r, ellipse: false, paint: .bitmap(texture))))
                return true
            case "rect", "circle", "ellipse", "line", "text", "polygon", "polyline", "path": break
            default: return true // definitions and elements without a meaning in CoreSVG
            }
            let width = own.number("stroke-width", default: 1), limit = own.number("stroke-miterlimit", default: 4)
            // CoreSVG computes with four times the width in single precision.
            let isStroked = !own.stroke.isNone && width != 0 && (width * 4).isFinite
            guard !isStroked || (width > 0 && !own.isDashed) else { return false }
            let join = own["stroke-linejoin"].flatMap(IconStroke.Join.init) ?? .miter
            let cap = own["stroke-linecap"].flatMap(IconStroke.Cap.init) ?? .butt
            func line(_ points: [SIMD2<Float>], closed: Bool) -> IconStroke? {
                IconStroke(points: points, width: width, closed: closed, miterLimit: limit, join: join, cap: cap)
            }
            var frame: SIMD4<Float>
            var place: Drawing.Exact?
            var path: IconPath?
            var stroke: IconStroke?
            var hasArea = true, isBox = false
            /// What a gradient for the fill spans, if not the frame.
            var span: SIMD4<Float>?
            switch node.name {
            case "text":
                texts += 1
                let family = (own["font-family"] ?? "serif").prefix { $0 != "," }
                    .trimmingCharacters(in: CharacterSet(charactersIn: " '\"")).lowercased()
                let string = node.content.trimmingCharacters(in: .whitespacesAndNewlines).filter { !$0.isNewline }
                guard !string.isEmpty else { return true }
                let size = own.number("font-size", default: 16)
                guard own.stroke.isNone, !["middle", "end"].contains(own["text-anchor"]), !string.contains("\t"),
                      own.number("font-weight", default: 400) == 400, own.number("letter-spacing", default: 0) == 0,
                      ["serif", "times", "times new roman"].contains(family),
                      let outline = IconText.outline(string, origin: SIMD2(value("x") ?? 0, value("y") ?? 0), size: size,
                                                     newRoman: family == "times new roman"),
                      let r = outline.frame else { return false }
                if own.hasFillColor {
                    path = outline
                    frame = r
                } else {
                    // CoreText only gets text with a color of its own. The rest
                    // is drawn as a path, with what was in force before.
                    path = outline.unscaled
                    span = path?.box
                    frame = path?.fillFrame ?? r
                }
            case "line", "polygon", "polyline", "path":
                let points: [SIMD2<Float>]?
                var closed = node.name == "polygon", area = SIMD4<Double>.zero
                if node.name == "line" {
                    points = [.init(value("x1") ?? 0, value("y1") ?? 0), .init(value("x2") ?? 0, value("y2") ?? 0)]
                } else {
                    let isPath = node.name == "path"
                    guard let raw = attributes[isPath ? "d" : "points"],
                          let parsed = IconPath.parse(raw, commands: isPath), own["fill-rule"] != "evenodd" else { return false }
                    points = parsed.points
                    area = parsed.box
                    span = SIMD4<Float>(area)
                    closed = closed || parsed.closed
                    if parsed.points == nil || (parsed.points?.count ?? 0) > 2 { path = parsed.fill }
                }
                if isStroked {
                    // Round and square ends also draw a line without a length.
                    guard let points else { return false }
                    guard IconStroke.distinct(points).count > 1 else { return closed || cap == .butt }
                    guard let line = line(points, closed: closed) else { return false }
                    stroke = line
                }
                if closed, let box = points.flatMap(closedBox) {
                    path = nil
                    frame = box
                    place = .init(low: area.lowHalf, size: area.highHalf, isPath: true)
                    isBox = true
                } else if let bounds = path?.fillFrame, bounds.z > 0, bounds.w > 0 {
                    frame = bounds
                } else if let stroke {
                    path = nil
                    frame = stroke.frame
                    hasArea = false
                } else {
                    return true
                }
            case "rect":
                guard value("rx") ?? 0 <= 0, value("ry") ?? 0 <= 0 else { return false }
                frame = SIMD4(value("x") ?? 0, value("y") ?? 0, value("width") ?? 0, value("height") ?? 0)
                place = .init(low: SIMD2(exact("x"), exact("y")), size: SIMD2(exact("width"), exact("height")))
                if let clip {
                    guard clip.name == "clipPath", clip.attributes["transform"] == nil,
                          clip.attributes["clipPathUnits"] != "objectBoundingBox", clip.children.count == 1,
                          let box = clip.children.first, box.name == "rect", !isStroked else { return false }
                    if case .server = own.fill { return false }
                    let bounds = walk.attributes(box)
                    guard ["transform", "rx", "ry", "clip-path"].allSatisfy({ bounds[$0] == nil }) else { return false }
                    let left = max(frame.x, number(bounds["x"]) ?? 0), top = max(frame.y, number(bounds["y"]) ?? 0)
                    let right = min(frame.x + frame.z, (number(bounds["x"]) ?? 0) + (number(bounds["width"]) ?? 0))
                    let bottom = min(frame.y + frame.w, (number(bounds["y"]) ?? 0) + (number(bounds["height"]) ?? 0))
                    frame = SIMD4(left, top, right - left, bottom - top)
                    place = nil
                }
                if isStroked, frame.z > 0, frame.w > 0 {
                    let a = SIMD2(frame.x, frame.y), b = a + SIMD2(frame.z, frame.w)
                    guard let line = line([a, SIMD2(b.x, a.y), b, SIMD2(a.x, b.y)], closed: true) else { return false }
                    stroke = line
                    // CoreGraphics keeps a <rect> as a unit square and a
                    // transform. RenderBox draws the outline of a box as a
                    // box, but takes no transform that stretches it.
                    isBox = frame.z == frame.w
                }
            default:
                let isCircle = node.name == "circle"
                let rx = value(isCircle ? "r" : "rx") ?? 0, ry = value(isCircle ? "r" : "ry") ?? 0
                frame = SIMD4((value("cx") ?? 0) - rx, (value("cy") ?? 0) - ry, 2 * rx, 2 * ry)
                let radii = SIMD2(exact(isCircle ? "r" : "rx"), exact(isCircle ? "r" : "ry"))
                place = .init(low: SIMD2(exact("cx"), exact("cy")) - radii, size: 2 * radii)
                guard !isStroked || rx == ry else { return false }
            }
            guard frame.z > 0, frame.w > 0 else { return true }
            // Fill and stroke share the shape's opacity: the fill doesn't show
            // through a translucent stroke.
            func isGradient(_ paint: State.Paint) -> Bool {
                if case .server(let target) = paint { target.name != "pattern" } else { false }
            }
            let shared = opacity < 1 && (isStroked && !own.fill.isNone || isGradient(own.fill) || isStroked && isGradient(own.stroke))
            let shapeOpacity = shared ? 1 : opacity
            func paint(_ source: State.Paint, alpha: Float, total: Float, box: SIMD4<Float>) -> Drawing.Paint? {
                switch source {
                case .none: return nil
                case .solid(let c):
                    let h = IconColorPipeline.half
                    return .solid(SIMD4(h(c.x), h(c.y), h(c.z), h(shapeOpacity * alpha * c.w)))
                case .server(let target) where target.name == "pattern":
                    let tile = target.attributes
                    guard tile["patternUnits"] == "userSpaceOnUse", tile["patternTransform"] == nil,
                          (tile["patternContentUnits"] ?? "userSpaceOnUse") == "userSpaceOnUse",
                          tile["viewBox"] == nil, target.children.count == 1, target.children[0].name == "rect",
                          let w = number(tile["width"]), w > 0, let h = number(tile["height"]), h > 0,
                          references.insert(ObjectIdentifier(target)).inserted else { return nil }
                    defer { references.remove(ObjectIdentifier(target)) }
                    var items = [Drawing.Element]()
                    guard let around = context(target), visit(target.children[0], parent: around.state, into: &items),
                          items.count == 1, case .shape(let cell) = items[0],
                          case .solid(var color) = cell.paint else { return nil }
                    color.w *= shapeOpacity * total
                    return .pattern(.init(tile: SIMD4(number(tile["x"]) ?? 0, number(tile["y"]) ?? 0, w, h),
                                          rect: cell.frame, color: color))
                case .server(let target): return gradient(target, frame: box, alpha: total)
                }
            }
            // CoreText draws with the color alone, without the fill's opacity.
            let isGlyphs = path?.fontSize != nil
            let fill = paint(own.fill, alpha: isGlyphs ? 1 : own.fillAlpha, total: own.fillOpacity, box: span ?? frame)
            guard own.fill.isNone || fill != nil else { return false }
            let ellipse = node.name == "circle" || node.name == "ellipse"
            var shapes = [Drawing.Element]()
            if hasArea, fill != nil { shapes.append(.shape(.init(frame: frame, ellipse: ellipse, paint: fill, path: path, exact: place))) }
            if isStroked {
                var line = Drawing.Shape(frame: frame, ellipse: ellipse, paint: nil, strokeWidth: width), span = frame
                let outline = stroke.map { $0.outline(scale:) } ?? line.outline(scale:)
                if let stroke, !isBox || (width >= 1.5 && (join != .miter || limit < 1.4142135)) {
                    line = .init(frame: stroke.frame, ellipse: false, paint: nil, stroke: stroke)
                }
                if case .server = own.stroke {
                    // A gradient fills the outline and spans its box, not the shape's.
                    guard let path = outline(SIMD2(repeating: scale)), let box = path.box else { return false }
                    span = box
                    line = .init(frame: path.fillFrame ?? box, ellipse: false, paint: nil,
                                 path: stroke?.isBox == true ? nil : path)
                }
                line.paint = paint(own.stroke, alpha: own.strokeAlpha, total: own.strokeOpacity, box: span)
                guard line.paint != nil else { return false }
                shapes.append(.shape(line))
            }
            if shared { output.append(.group(shapes, opacity: opacity)) } else { output += shapes }
            return true
        }
        guard visit(root, parent: State(), into: &elements) else { return nil }
        return Drawing(viewBox: view, elements: elements, includesReference: includesReference, isShape: isShape)
    }

    // MARK: - Document

    final class Node {
        let name: String
        var qualifiedName: String
        let attributes: [String: String]
        private(set) weak var parent: Node?
        /// The position in the document, counted by start tags.
        private(set) var order = 0
        var children: [Node] = []
        var text = ""
        var tail = ""
        var overrides = ""
        var shape = ""
        var tint: String?
        var stop: SIMD4<Double>?

        init(name: String, attributes: [String: String]) {
            qualifiedName = name
            self.name = name.split(separator: ":").last.map(String.init) ?? name
            self.attributes = attributes
        }

        fileprivate func append(_ child: Node, order: Int) {
            child.parent = self
            child.order = order
            children.append(child)
        }

        /// The attributes for librsvg, with lengths as CoreSVG reads them. The
        /// spread method of a gradient has no effect there.
        var normalized: [String: String] {
            var result = attributes
            if name.hasSuffix("Gradient") { result["spreadMethod"] = nil }
            if shapes.contains(name) || name == "use" || name == "image" {
                for key in ["x", "y", "width", "height", "cx", "cy", "r", "rx", "ry", "x1", "y1", "x2", "y2"] {
                    if let text = result[key], Float(text) == nil, let value = double(text) { result[key] = "\(value)" }
                }
            }
            return result
        }

        /// Preserve mixed text, namespaces and non-paint styles when passing
        /// an adjusted copy to librsvg. XMLParser has already decoded entities.
        func svg(mask: Bool = false, tinted: Bool = false) -> Data {
            var xml = ""
            func escape(_ value: String) -> String {
                value.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;")
                    .replacingOccurrences(of: "\"", with: "&quot;")
            }
            func write(_ node: Node) {
                xml += "<" + node.qualifiedName
                var attributes = node.normalized
                var style = node.overrides
                if mask {
                    style += node.shape
                    if node.parent == nil {
                        style = ""
                        let kept = ["width", "height", "viewBox", "preserveAspectRatio"]
                        attributes = attributes.filter { $0.key.hasPrefix("xmlns") || kept.contains($0.key) }
                    }
                }
                if tinted, let gray = node.tint { style += ";stop-color:\(gray) !important" }
                if !style.isEmpty { attributes["style", default: ""] += style }
                for (key, value) in attributes { xml += " \(key)=\"\(escape(value))\"" }
                xml += ">" + escape(node.text)
                node.children.forEach(write)
                xml += "</" + node.qualifiedName + ">" + escape(node.tail)
            }
            write(self)
            return Data(xml.utf8)
        }

        /// All of the text inside, as CoreSVG draws it: spans have no effect.
        var content: String { children.reduce(text) { $0 + $1.content + $1.tail } }

        var classes: [Substring] { attributes["class"]?.split { $0 == "," || $0.isWhitespace } ?? [] }
    }

    private final class TreeBuilder: NSObject, XMLParserDelegate {
        var root: Node?
        private(set) var isTooDeep = false
        private var stack: [Node] = []
        private var count = 0

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            guard stack.count < SVGPaints.maximumDepth, !isTooDeep else {
                isTooDeep = true
                parser.abortParsing()
                return
            }
            let node = Node(name: name, attributes: attributes)
            count += 1
            if let parent = stack.last { parent.append(node, order: count) } else { root = node }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard !isTooDeep else { return }
            stack.removeLast()
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if let last = stack.last?.children.last { last.tail += string }
            else { stack.last?.text += string }
        }

        func parser(_ parser: XMLParser, foundCDATA data: Data) {
            self.parser(parser, foundCharacters: String(decoding: data, as: UTF8.self))
        }
    }

    // MARK: - Walk

    /// `text` paints its own fill; its `tspan`s don't count.
    private static let shapes: Set = ["rect", "circle", "ellipse", "line", "polyline", "polygon", "path", "text"]
    /// What doesn't take part in the tree in CoreSVG.
    private static let definitions: Set = ["defs", "style", "clipPath", "mask", "linearGradient", "radialGradient", "pattern",
                                           "filter"]

    private struct Walk {
        /// By their exact ids. The last one with an id counts.
        private var definitions: [String: Node] = [:]
        /// What else a use can stand for. The first element with an id counts,
        /// in any case, but the children of an element come before theirs.
        private var elements: [String: Node] = [:]
        private(set) var sheet = StyleSheet()
        private var gradients: [ObjectIdentifier: (attributes: [String: String], stops: [Node])] = [:]

        init(_ root: Node) {
            index(root, isDefinition: false)
            var seen = Set<ObjectIdentifier>()
            link(root, seen: &seen)
            for (_, node) in definitions.sorted(by: { $0.key < $1.key }) {
                for child in node.children { link(child, seen: &seen) }
            }
        }

        /// Looks up the gradients in the order CoreSVG does.
        private mutating func link(_ node: Node, seen: inout Set<ObjectIdentifier>) {
            guard !SVGPaints.definitions.contains(node.name), seen.insert(ObjectIdentifier(node)).inserted else { return }
            let own = attributes(node)
            for key in ["fill", "stroke"] {
                if let server = server(own[key]) { link(gradient: server) }
            }
            if node.name == "use", let target = target(of: node) { link(target, seen: &seen) }
            for child in node.children { link(child, seen: &seen) }
        }

        private mutating func link(gradient node: Node) {
            let id = ObjectIdentifier(node)
            guard node.name.hasSuffix("Gradient"), gradients[id] == nil else { return }
            var own = gradient(node)
            gradients[id] = own
            guard let other = reference(node.attributes["href"] ?? node.attributes["xlink:href"]), other !== node,
                  other.name.hasSuffix("Gradient") else { return }
            let more = gradient(other)
            own.attributes.merge(more.attributes) { own, _ in own }
            own.stops += more.stops
            gradients[id] = own
            link(gradient: other)
        }

        /// A gradient gets the attributes it lacks and all of the stops from
        /// the one its href names. What that one gets from another it only has
        /// to give if something before has used it.
        func gradient(_ node: Node) -> (attributes: [String: String], stops: [Node]) {
            gradients[ObjectIdentifier(node)] ?? (node.attributes, node.children.filter { $0.name == "stop" })
        }

        /// The gradient or pattern a paint names.
        func server(_ paint: String?) -> Node? {
            guard paint?.lowercased().hasPrefix("url(") ?? false, let node = reference(paint),
                  node.name == "pattern" || node.name.hasSuffix("Gradient") else { return nil }
            return node
        }

        /// CoreSVG finds no element inside of a definition, but does read the
        /// style sheets and definitions there.
        private mutating func index(_ node: Node, isDefinition: Bool) {
            if !isDefinition {
                for child in node.children where !SVGPaints.definitions.contains(child.name) {
                    if let id = child.attributes["id"]?.lowercased(), elements[id] == nil { elements[id] = child }
                }
            }
            for child in node.children {
                let isDefined = node.name == "defs" || SVGPaints.definitions.contains(child.name)
                switch child.name {
                case "svg", "g", "symbol", "defs", "clipPath", "mask", "pattern":
                    index(child, isDefinition: isDefinition || isDefined)
                case "style": sheet.add(child.text, order: child.order)
                default: break
                }
                if isDefined, child.name != "defs", child.name != "style", let id = child.attributes["id"] { definitions[id] = child }
            }
        }

        /// The colors of every fill and stroke in the tree, drawn or not. A
        /// paint counts if CoreSVG can read it as it is: `currentColor` and
        /// `inherit` don't. What takes the place of a use only has the paints
        /// from there on.
        func colors(_ root: Node) -> [Color] {
            var out: [Color] = []
            var visited = 0
            func collect(_ node: Node, _ parent: [String: String], _ changes: [String: String] = [:]) {
                visited += 1
                guard visited < SVGPaints.maximumCount else { return }
                if node.name == "use" {
                    if let (target, changes) = resolve(node, changes) { collect(target, [:], changes) }
                    return
                }
                let own = attributes(node, changes).filter { ["fill", "stroke"].contains($0.key) }
                let paints = parent.merging(own) { $1 }
                if shapes.contains(node.name) {
                    for paint in paints.values {
                        if let server = server(paint) {
                            out += server.name == "pattern" ? [] : gradient(server).stops.map {
                                attributes($0)["stop-color"].flatMap(renderedColor)?.color
                                    ?? Color(colorSpaceID: 1, components: [0, 0, 0, 1])
                            }
                        } else if paint != "none", let color = renderedColor(paint)?.color {
                            out.append(color)
                        }
                    }
                } else if ["svg", "g", "symbol"].contains(node.name) {
                    node.children.forEach { collect($0, paints) }
                }
            }
            collect(root, ["fill": "black"])
            return out
        }

        /// The definition "#id" or "url(#id)" names.
        func reference(_ link: String?) -> Node? {
            guard var link = link?[...] else { return nil }
            if link.lowercased().hasPrefix("url(") { link = link.dropFirst(4).prefix { $0 != ")" } }
            return link.first == "#" ? definitions[String(link.dropFirst())] : nil
        }

        /// The element a use stands for, unless the use is inside of it.
        func target(of use: Node) -> Node? {
            guard var id = (use.attributes["href"] ?? use.attributes["xlink:href"])?
                .trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            if id.first == "#" { id.removeFirst() }
            guard let target = definitions[id] ?? elements[id.lowercased()] else { return nil }
            // An earlier use outside of <defs> has already been replaced by its
            // target and lost its id.
            if target.name == "use", target !== definitions[id], target.order < use.order { return nil }
            var node: Node? = use
            while let inner = node, inner !== target { node = inner.parent }
            return node == nil ? target : nil
        }

        /// The element a use stands for. CoreSVG puts it in place of the use,
        /// with the attributes of the use over its own.
        func resolve(_ use: Node, _ outer: [String: String]) -> (target: Node, changes: [String: String])? {
            guard let target = target(of: use) else { return nil }
            var changes = attributes(use, outer)
            // A position or a size turns into a transform that replaces the target's.
            let frame = ["x", "y", "width", "height"].map { number(changes[$0]) }
            if frame.contains(where: { $0 != nil }) {
                changes["transform"] = frame[0] ?? 0 == 0 && frame[1] ?? 0 == 0 && frame[2] == nil && frame[3] == nil ? "" : "moved"
            }
            for key in ["id", "href", "xlink:href", "x", "y", "width", "height", "class", "style"] { changes[key] = nil }
            return (target, changes)
        }

        /// Everything set on a node: the style sheet, its attributes, its style
        /// and the attributes of a use it takes the place of, in that order. A
        /// stop doesn't read the style sheet and a symbol no style at all. A
        /// use reads the whole sheet, by the name of its target.
        func attributes(_ node: Node, _ changes: [String: String] = [:]) -> [String: String] {
            let isUse = node.name == "use"
            var out = isUse ? node.attributes.merging(changes) { $1 } : node.attributes
            if node.name != "symbol" {
                if node.name != "stop" {
                    let rules = isUse ? sheet.declarations(for: node, as: target(of: node)?.name ?? "", before: .max)
                        : sheet.declarations(for: node, as: node.name, before: node.order)
                    out.merge(rules) { own, _ in own }
                }
                if let style = out["style"] { out.merge(StyleSheet.declarations(style)) { $1 } }
                if node.name != "stop" { sheet.replaceVariables(in: &out, before: isUse ? .max : node.order) }
            }
            return isUse ? out : out.merging(changes) { $1 }
        }

        private static let unread = ["display": "inline", "visibility": "visible", "paint-order": "normal", "mix-blend-mode": "normal",
                                     "isolation": "auto", "vector-effect": "none", "clip-rule": "nonzero", "mask-type": "luminance"]

        /// A sheet cannot override a presentation attribute in Icon Composer.
        /// Pin the resolved paint inline so librsvg cannot reapply its own
        /// selector ordering. Leave geometry, opacity and line styles alone.
        func overrides(_ node: Node, paint: [String: String], hasCSS: Bool) -> String {
            if node.name == "a" || node.name == "switch" { return ";display:none !important" }
            if node.name == "use", target(of: node)?.name ?? "svg" == "svg" { return ";display:none !important" }
            if node.name == "tspan" { return ";fill:inherit !important;stroke:inherit !important" }
            var style = ""
            // CoreSVG doesn't know these.
            for key in paint.keys.sorted() {
                if key.hasPrefix("marker") { style += ";marker-start:none !important;marker-mid:none !important;marker-end:none !important" }
                if let value = Self.unread[key] { style += ";\(key):\(value) !important" }
            }
            if ["svg", "g", "symbol"].contains(node.name), paint["filter"] != nil { style += ";filter:none !important" }
            for key in ["color", "fill", "stroke", "stop-color"] {
                let stop = key == "stop-color"
                if stop && node.name != "stop" { continue }
                let value = paint[key] ?? (stop ? "black" : "inherit")
                let lower = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let draw: String
                if !stop, lower.hasPrefix("none") {
                    draw = "none"
                } else if !stop, value == "inherit" || value == "currentColor" || server(value) != nil {
                    draw = value
                } else if let color = SVGPaints.rasterColor(lower) {
                    draw = lower.contains("(") ? color : value
                } else {
                    // What CoreSVG can't read, #ffffff00 for one, leaves the parent's.
                    draw = stop ? "black" : "inherit"
                }
                if hasCSS || draw != value { style += ";\(key):\(draw) !important" }
            }
            return style
        }

        /// Interpolate premultiplied stop colors. librsvg interpolates straight
        /// RGB and alpha separately. Subdivide only where those curves diverge.
        func premultiply(_ gradient: Node) -> Bool {
            struct Stop {
                var t, a: Double
                var color: SIMD4<Double> // RGB and the gray for the tinted appearance
            }
            func fraction(_ text: String) -> Double? {
                let v = text.hasSuffix("%") ? Double(text.dropLast()).map { $0 / 100 } : Double(text)
                guard let v, v.isFinite else { return nil }
                return min(1, max(0, v))
            }
            func read(_ node: Node) -> Stop? {
                guard let t = fraction(node.attributes["offset"] ?? "0"),
                      let a = fraction(attributes(node)["stop-opacity"] ?? "1") else { return nil }
                return Stop(t: t, a: a, color: node.stop ?? .zero)
            }
            var children: [Node] = []
            func insert(_ stop: Stop, name: String) {
                let c = stop.color
                let node = Node(name: name, attributes: ["offset": String(stop.t)])
                node.overrides = ";stop-opacity:\(stop.a) !important;stop-color:\(rgb(c)) !important"
                node.tint = rgb(SIMD4(repeating: c.w))
                children.append(node)
            }
            func between(_ l: Stop, _ r: Stop, _ name: String) {
                guard l.a != r.a, l.color != r.color, l.t < r.t else { return }
                if l.a == 0 { insert(Stop(t: l.t, a: 0, color: r.color), name: name); return }
                if r.a == 0 { insert(Stop(t: r.t, a: 0, color: l.color), name: name); return }
                // Error is t(1-t) Δalpha Δcolor, maximal at the midpoint.
                // Keep it below a quarter of one 8-bit level before rasterization.
                let difference = (l.color - r.color) * (l.a - r.a)
                guard max(difference.max(), -difference.min()) * 255 > 1 else { return }
                let color = (l.color * l.a + r.color * r.a) / (l.a + r.a)
                let m = Stop(t: (l.t + r.t) / 2, a: (l.a + r.a) / 2, color: color)
                between(l, m, name)
                insert(m, name: name)
                between(m, r, name)
            }
            var last: Stop?
            for node in gradient.children {
                if node.name == "stop" {
                    let stop = read(node)
                    if let last, let stop { between(last, stop, node.qualifiedName) }
                    last = stop
                }
                children.append(node)
            }
            guard children.count != gradient.children.count else { return false }
            gradient.children = children
            return true
        }
    }

    // MARK: - Style sheet

    /// The rules of the SVG's `<style>` elements as CoreSVG reads them. It
    /// splits what comes before a `{` at spaces and commas and takes each part
    /// for a selector of its own: a tag, `.class` or `#id`, in any case. `g .a`
    /// is a rule for every `g` and one for every `.a`. Compounds (`rect.a`,
    /// `g>.a`), `*` and pseudo-classes match nothing, and there are no comments.
    /// Unlike CSS, a tag rule wins over an id rule, which wins over a class
    /// rule; of class rules the one for the class written last in the `class`
    /// attribute wins, and of rules for one selector the later. Only what
    /// comes after a `<style>` gets its rules.
    private struct StyleSheet {
        private var rules: [String: [(order: Int, declarations: [String: String])]] = [:]

        var isEmpty: Bool { rules.isEmpty }

        mutating func add(_ css: String, order: Int) {
            for block in css.split(separator: "}") {
                let parts = block.split(separator: "{", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2 else { continue }
                let declarations = Self.declarations(String(parts[1]))
                for selector in parts[0].split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
                    rules[selector.lowercased(), default: []].append((order, declarations))
                }
            }
        }

        /// An empty declaration or one without a colon ends the list.
        static func declarations(_ text: String) -> [String: String] {
            var out: [String: String] = [:]
            for item in text.split(separator: ";", omittingEmptySubsequences: false) {
                let parts = item.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2 else { break }
                let name = parts[0].split(whereSeparator: \.isWhitespace).first?.lowercased() ?? ""
                let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty, !value.isEmpty { out[name] = value }
            }
            return out
        }

        private func declarations(_ selector: String, before order: Int) -> [String: String] {
            (rules[selector.lowercased()] ?? []).filter { $0.order < order }
                .reduce(into: [:]) { $0.merge($1.declarations) { $1 } }
        }

        func declarations(for node: Node, as name: String, before order: Int) -> [String: String] {
            guard !rules.isEmpty else { return [:] }
            var selectors = node.classes.map { "." + $0 }
            if let id = node.attributes["id"] { selectors.append("#" + id) }
            return (selectors + [name]).reduce(into: [:]) { $0.merge(declarations($1, before: order)) { $1 } }
        }

        /// `var(--name, other)` works once the sheet has a rule for `:root`.
        func replaceVariables(in attributes: inout [String: String], before order: Int) {
            let variables = declarations(":root", before: order)
            guard variables.keys.contains(where: { $0.hasPrefix("--") }) else { return }
            for (key, value) in attributes where value.lowercased().hasPrefix("var(") {
                let parts = value.split { $0 == "(" || $0 == ")" }
                guard parts.count == 2 else { continue }
                let choices = parts[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                attributes[key] = choices.lazy.compactMap { $0.hasPrefix("--") ? variables[$0.lowercased()] : $0 }.first ?? value
            }
        }
    }

    // MARK: - Colors

    private static func rgb(_ c: SIMD4<Double>) -> String {
        func byte(_ v: Double) -> Int { Int((v * 255).rounded()) }
        return "rgb(\(byte(c.x)),\(byte(c.y)),\(byte(c.z)))"
    }

    /// A stop has no alpha but its stop-opacity.
    private static func linearStop(_ value: String) -> SIMD3<Float>? {
        guard let c = renderedColor(value)?.color else { return nil }
        let v = c.components.map(Float.init)
        return IconColorPipeline.gradientStop(.init(v[0], v[1], v[2]), displayP3: c.colorSpaceID == 3)
    }

    private static func stopColor(_ value: String) -> SIMD4<Double>? {
        guard let c = linearStop(value) else { return nil }
        let y = 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
        func gamma(_ x: Float) -> Double { Double(GlassRender.toGamma(GlassRender.sat(x))) }
        return SIMD4(gamma(c.x), gamma(c.y), gamma(c.z), gamma(y))
    }

    /// The color for librsvg, which reads functions as CSS does.
    private static func rasterColor(_ value: String) -> String? {
        guard let c = drawnColor(value) else { return nil }
        let bytes = [c.x, c.y, c.z].map { Int((min(max($0, 0), 1) * 255).rounded()) }
        return "rgb\(c.w < 1 ? "a" : "")(\(bytes[0]),\(bytes[1]),\(bytes[2])\(c.w < 1 ? ",\(c.w)" : ""))"
    }

    /// A color as the renderer draws it, in extended sRGB with its alpha.
    private static func drawnColor(_ value: String) -> SIMD4<Float>? {
        guard let (color, alpha) = renderedColor(value) else { return nil }
        let c = color.components.map(Float.init)
        var rgb = (c[0], c[1], c[2])
        if color.colorSpaceID == 3 { rgb = GlassRender.convert(rgb, GlassRender.p3ToSRGB) }
        return SIMD4(rgb.0, rgb.1, rgb.2, alpha)
    }

    /// CoreSVG's reading of a color. In a function every number without a
    /// decimal point is in 255ths, even the hue of hsl() and the alpha:
    /// hsl(120, …) draws (0, 255, 210) and rgba(0, 0, 0, 1) next to nothing.
    static func renderedColor(_ value: String) -> (color: Color, alpha: Float)? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard text.utf8.count < 64 else { return nil }
        guard let name = ["rgb(", "rgba(", "hsl(", "hsla(", "color("].first(where: text.hasPrefix) else {
            if text.hasPrefix("none") { return (Color(colorSpaceID: 1, components: [0, 0, 0, 1]), 0) }
            let digits = namedColors[text] ?? (text.hasPrefix("#") ? String(text.dropFirst()) : "")
            guard digits.count == 3 || digits.count == 6 else { return nil }
            // strtoul stops at what isn't a digit: #20g040 is #000020.
            let number = Int(digits.prefix(while: \.isHexDigit), radix: 16) ?? 0, bits = digits.count == 3 ? 4 : 8
            let components = [2, 1, 0].map { Double(number >> ($0 * bits) & (1 << bits - 1)) / Double(1 << bits - 1) }
            return (Color(colorSpaceID: 1, components: components + [1]), 1)
        }
        var list = text.dropFirst(name.count)
        var space: UInt8 = 1
        if name == "color(" {
            if list.hasPrefix("display-p3") { space = 3 }
            list = list.dropFirst(space == 3 ? 10 : list.hasPrefix("srgb") ? 4 : 0)
        }
        var values: [Double] = []
        for item in list.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
            guard let (digits, rest) = scan(item), let number = Double(digits) else { return nil }
            let isFraction = (0...1).contains(number) && digits.contains(".")
            let scale: Double = isFraction || name == "color(" ? 1 : 255
            values.append(min(max(number / (rest.hasPrefix("%") && !isFraction ? 100 : scale), 0), 1))
        }
        guard [3, 4].contains(values.count) else { return nil }
        if name.hasPrefix("hsl") {
            let (hue, s, l) = (values[0] * 12, values[1], values[2])
            values.replaceSubrange(0..<3, with: [0, 8, 4].map { n in
                let k = (n + hue).truncatingRemainder(dividingBy: 12)
                return min(max(l - s * min(l, 1 - l) * max(-1, min(k - 3, 9 - k, 1)), 0), 1)
            })
        }
        return (Color(colorSpaceID: space, components: values[..<3] + [1]), values.count == 4 ? Float(values[3]) : 1)
    }

    /// The CSS named colors, but `rebeccapurple`, which actool 27.3 doesn't know.
    static let namedColors: [String: String] = {
        let table = """
        aliceblue f0f8ff antiquewhite faebd7 aqua 00ffff aquamarine 7fffd4 azure f0ffff beige f5f5dc
        bisque ffe4c4 black 000000 blanchedalmond ffebcd blue 0000ff blueviolet 8a2be2 brown a52a2a
        burlywood deb887 cadetblue 5f9ea0 chartreuse 7fff00 chocolate d2691e coral ff7f50 cornflowerblue 6495ed
        cornsilk fff8dc crimson dc143c cyan 00ffff darkblue 00008b darkcyan 008b8b darkgoldenrod b8860b
        darkgray a9a9a9 darkgreen 006400 darkgrey a9a9a9 darkkhaki bdb76b darkmagenta 8b008b
        darkolivegreen 556b2f darkorange ff8c00 darkorchid 9932cc darkred 8b0000 darksalmon e9967a
        darkseagreen 8fbc8f darkslateblue 483d8b darkslategray 2f4f4f darkslategrey 2f4f4f darkturquoise 00ced1
        darkviolet 9400d3 deeppink ff1493 deepskyblue 00bfff dimgray 696969 dimgrey 696969 dodgerblue 1e90ff
        firebrick b22222 floralwhite fffaf0 forestgreen 228b22 fuchsia ff00ff gainsboro dcdcdc
        ghostwhite f8f8ff gold ffd700 goldenrod daa520 gray 808080 green 008000 greenyellow adff2f grey 808080
        honeydew f0fff0 hotpink ff69b4 indianred cd5c5c indigo 4b0082 ivory fffff0 khaki f0e68c lavender e6e6fa
        lavenderblush fff0f5 lawngreen 7cfc00 lemonchiffon fffacd lightblue add8e6 lightcoral f08080
        lightcyan e0ffff lightgoldenrodyellow fafad2 lightgray d3d3d3 lightgreen 90ee90 lightgrey d3d3d3
        lightpink ffb6c1 lightsalmon ffa07a lightseagreen 20b2aa lightskyblue 87cefa lightslategray 778899
        lightslategrey 778899 lightsteelblue b0c4de lightyellow ffffe0 lime 00ff00 limegreen 32cd32
        linen faf0e6 magenta ff00ff maroon 800000 mediumaquamarine 66cdaa mediumblue 0000cd mediumorchid ba55d3
        mediumpurple 9370db mediumseagreen 3cb371 mediumslateblue 7b68ee mediumspringgreen 00fa9a
        mediumturquoise 48d1cc mediumvioletred c71585 midnightblue 191970 mintcream f5fffa mistyrose ffe4e1
        moccasin ffe4b5 navajowhite ffdead navy 000080 oldlace fdf5e6 olive 808000 olivedrab 6b8e23
        orange ffa500 orangered ff4500 orchid da70d6 palegoldenrod eee8aa palegreen 98fb98 paleturquoise afeeee
        palevioletred db7093 papayawhip ffefd5 peachpuff ffdab9 peru cd853f pink ffc0cb plum dda0dd
        powderblue b0e0e6 purple 800080 red ff0000 rosybrown bc8f8f royalblue 4169e1
        saddlebrown 8b4513 salmon fa8072 sandybrown f4a460 seagreen 2e8b57 seashell fff5ee sienna a0522d
        silver c0c0c0 skyblue 87ceeb slateblue 6a5acd slategray 708090 slategrey 708090 snow fffafa
        springgreen 00ff7f steelblue 4682b4 tan d2b48c teal 008080 thistle d8bfd8 tomato ff6347
        turquoise 40e0d0 violet ee82ee wheat f5deb3 white ffffff whitesmoke f5f5f5 yellow ffff00
        yellowgreen 9acd32
        """
        let tokens = table.split(whereSeparator: \.isWhitespace)
        return Dictionary(uniqueKeysWithValues: stride(from: 0, to: tokens.count, by: 2).map {
            (String(tokens[$0]), String(tokens[$0 + 1]))
        })
    }()
}
