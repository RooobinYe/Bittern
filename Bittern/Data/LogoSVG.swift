//
//  LogoSVG.swift
//  Bittern
//
//  Draws TradingView's symbol logos: flat shapes and gradients, a small part
//  of SVG. Anything outside that part (an unknown element, attribute, unit or
//  color) fails the whole image rather than being skipped, so a logo is drawn
//  right or its placeholder shows.
//

import CoreGraphics
import Foundation

nonisolated enum LogoSVGError: Error, Equatable {
    case malformed(String)
    case unsupported(String)
}

nonisolated struct LogoSVG {
    /// The image's own size, in its units.
    let size: CGSize

    private let viewBox: CGRect
    private let root: SVGNode
    private let definitions: [String: SVGNode]

    init(data: Data) throws {
        let builder = SVGTreeBuilder()
        let parser = XMLParser(data: data)
        parser.delegate = builder
        guard parser.parse(), let root = builder.root, root.name == "svg" else {
            throw LogoSVGError.malformed("Not an SVG document.")
        }

        let viewBox = try root.attributes["viewBox"].map { text in
            let values = try SVGScanner.numbers(in: text)
            guard values.count == 4 else { throw LogoSVGError.malformed("viewBox \(text)") }
            return CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
        }
        func length(_ name: String, viewBoxLength: CGFloat?) throws -> CGFloat {
            if let text = root.attributes[name], !text.hasSuffix("%") {
                return try SVGScanner.length(text)
            }
            guard let viewBoxLength else { throw LogoSVGError.malformed("Missing \(name).") }
            return viewBoxLength
        }
        let size = CGSize(
            width: try length("width", viewBoxLength: viewBox?.width),
            height: try length("height", viewBoxLength: viewBox?.height)
        )
        let box = viewBox ?? CGRect(origin: .zero, size: size)
        guard [size.width, size.height, box.width, box.height].allSatisfy({ $0.isFinite && $0 > 0 }) else {
            throw LogoSVGError.malformed("Empty image.")
        }

        self.root = root
        self.size = size
        self.viewBox = box
        definitions = builder.definitions
    }

    /// The image with its longer side `longestSide` pixels.
    func image(longestSide: CGFloat) throws -> CGImage {
        let scale = longestSide / max(size.width, size.height)
        let width = max((size.width * scale).rounded(), 1)
        let height = max((size.height * scale).rounded(), 1)
        guard let context = CGContext(
            data: nil,
            width: Int(width),
            height: Int(height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: SVGColor.space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            throw LogoSVGError.malformed("No bitmap of \(width) by \(height).")
        }

        // SVG's y axis points down. The view box keeps its proportions and
        // sits in the middle, SVG's default.
        context.translateBy(x: 0, y: height)
        context.scaleBy(x: 1, y: -1)
        let fit = min(width / viewBox.width, height / viewBox.height)
        context.translateBy(
            x: (width - viewBox.width * fit) / 2,
            y: (height - viewBox.height * fit) / 2
        )
        context.scaleBy(x: fit, y: fit)
        context.translateBy(x: -viewBox.minX, y: -viewBox.minY)
        context.clip(to: viewBox)

        try SVGRenderer(context: context, viewBox: viewBox, definitions: definitions)
            .draw(root, inheriting: SVGStyle())
        guard let image = context.makeImage() else {
            throw LogoSVGError.malformed("No image.")
        }
        return image
    }
}

// MARK: - Document

private nonisolated final class SVGNode {
    let name: String
    let attributes: [String: String]
    var children: [SVGNode] = []

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }
}

private nonisolated final class SVGTreeBuilder: NSObject, XMLParserDelegate {
    private(set) var root: SVGNode?
    private(set) var definitions: [String: SVGNode] = [:]
    private var open: [SVGNode] = []

    func parser(
        _ parser: XMLParser,
        didStartElement name: String,
        namespaceURI: String?,
        qualifiedName: String?,
        attributes: [String: String]
    ) {
        let node = SVGNode(name: name, attributes: attributes)
        if let parent = open.last {
            parent.children.append(node)
        } else {
            root = node
        }
        if let id = attributes["id"] {
            definitions[id] = node
        }
        open.append(node)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement name: String,
        namespaceURI: String?,
        qualifiedName: String?
    ) {
        open.removeLast()
    }
}

// MARK: - Style

private nonisolated enum SVGPaint {
    case none
    case color(SVGColor)
    case reference(String)

    init(_ text: String) throws {
        if text == "none" {
            self = .none
        } else if let id = try Self.referencedID(in: text) {
            self = .reference(id)
        } else {
            self = .color(try SVGColor(text))
        }
    }

    /// The `id` in `url(#id)`, or nil for text that isn't a reference.
    static func referencedID(in text: String) throws -> String? {
        guard text.hasPrefix("url(") else { return nil }
        guard text.hasPrefix("url(#"), text.hasSuffix(")") else {
            throw LogoSVGError.unsupported("reference \(text)")
        }
        return String(text.dropFirst(5).dropLast())
    }
}

/// What a shape inherits from the groups around it.
private nonisolated struct SVGStyle {
    var fill = SVGPaint.color(.black)
    var fillOpacity: CGFloat = 1
    var fillRule = CGPathFillRule.winding
    var clipRule = CGPathFillRule.winding
    var stroke = SVGPaint.none
    var strokeOpacity: CGFloat = 1
    var strokeWidth: CGFloat = 1
    var lineCap = CGLineCap.butt
    var lineJoin = CGLineJoin.miter
    var miterLimit: CGFloat = 4

    /// Attributes that say nothing about how the element is drawn, or that
    /// its own shape reads.
    private static let ignored: Set<String> = [
        "id", "xmlns", "xmlns:xlink", "version", "width", "height", "viewBox",
        "d", "x", "y", "rx", "ry", "cx", "cy", "r", "points",
        "transform", "opacity", "clip-path"
    ]

    func applying(_ node: SVGNode) throws -> SVGStyle {
        var style = self
        for (name, value) in node.attributes {
            switch name {
            case "fill": style.fill = try SVGPaint(value)
            case "fill-opacity": style.fillOpacity = try SVGScanner.fraction(value)
            case "fill-rule": style.fillRule = try Self.rule(value)
            case "clip-rule": style.clipRule = try Self.rule(value)
            case "stroke": style.stroke = try SVGPaint(value)
            case "stroke-opacity": style.strokeOpacity = try SVGScanner.fraction(value)
            case "stroke-width": style.strokeWidth = try SVGScanner.length(value)
            case "stroke-miterlimit": style.miterLimit = try SVGScanner.length(value)
            case "stroke-linecap":
                switch value {
                case "butt": style.lineCap = .butt
                case "round": style.lineCap = .round
                case "square": style.lineCap = .square
                default: throw LogoSVGError.unsupported("\(name)=\(value)")
                }
            case "stroke-linejoin":
                switch value {
                case "miter": style.lineJoin = .miter
                case "round": style.lineJoin = .round
                case "bevel": style.lineJoin = .bevel
                default: throw LogoSVGError.unsupported("\(name)=\(value)")
                }
            default:
                guard Self.ignored.contains(name) else {
                    throw LogoSVGError.unsupported("attribute \(name) on \(node.name)")
                }
            }
        }
        return style
    }

    private static func rule(_ text: String) throws -> CGPathFillRule {
        switch text {
        case "nonzero": .winding
        case "evenodd": .evenOdd
        default: throw LogoSVGError.unsupported("fill rule \(text)")
        }
    }
}

private nonisolated struct SVGColor {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    static let black = SVGColor(red: 0, green: 0, blue: 0)

    var red: CGFloat
    var green: CGFloat
    var blue: CGFloat
    var alpha: CGFloat = 1

    private init(red: CGFloat, green: CGFloat, blue: CGFloat) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// `#rgb`, `#rrggbb` or a basic color name.
    init(_ text: String) throws {
        let names: [String: UInt32] = [
            "black": 0x000000, "white": 0xFFFFFF, "red": 0xFF0000, "lime": 0x00FF00,
            "blue": 0x0000FF, "yellow": 0xFFFF00, "aqua": 0x00FFFF, "fuchsia": 0xFF00FF,
            "green": 0x008000, "maroon": 0x800000, "navy": 0x000080, "olive": 0x808000,
            "purple": 0x800080, "teal": 0x008080, "gray": 0x808080, "silver": 0xC0C0C0,
            "gold": 0xFFD700, "orange": 0xFFA500
        ]
        let digits = text.dropFirst()
        let value: UInt32
        if let named = names[text.lowercased()] {
            value = named
        } else if text.hasPrefix("#"), digits.allSatisfy(\.isHexDigit), let number = UInt32(digits, radix: 16) {
            switch digits.count {
            case 6:
                value = number
            case 3:
                value = (number >> 8 & 0xF) * 0x110000 + (number >> 4 & 0xF) * 0x1100 + (number & 0xF) * 0x11
            default:
                throw LogoSVGError.unsupported("color \(text)")
            }
        } else {
            throw LogoSVGError.unsupported("color \(text)")
        }
        self.init(
            red: CGFloat(value >> 16 & 0xFF) / 255,
            green: CGFloat(value >> 8 & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255
        )
    }

    func cgColor(opacity: CGFloat) -> CGColor {
        CGColor(colorSpace: Self.space, components: [red, green, blue, alpha * opacity])!
    }
}

// MARK: - Drawing

private nonisolated struct SVGRenderer {
    let context: CGContext
    let viewBox: CGRect
    let definitions: [String: SVGNode]

    func draw(_ node: SVGNode, inheriting inherited: SVGStyle) throws {
        switch node.name {
        case "defs", "linearGradient", "radialGradient", "clipPath", "title", "desc", "metadata":
            // Drawn only where something refers to it, or never.
            return
        case "svg" where node.children.isEmpty:
            throw LogoSVGError.malformed("Nothing to draw.")
        default:
            break
        }

        let style = try inherited.applying(node)
        context.saveGState()
        defer { context.restoreGState() }

        if let transform = node.attributes["transform"] {
            context.concatenate(try SVGScanner.transform(transform))
        }
        if let clip = try node.attributes["clip-path"].flatMap(SVGPaint.referencedID(in:)) {
            try applyClip(clip)
        }
        let opacity = try node.attributes["opacity"].map(SVGScanner.fraction) ?? 1
        if opacity < 1 {
            context.setAlpha(opacity)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        defer {
            if opacity < 1 { context.endTransparencyLayer() }
        }

        if node.name == "svg" || node.name == "g" {
            for child in node.children {
                guard child.name != "svg" else { throw LogoSVGError.unsupported("nested svg") }
                try draw(child, inheriting: style)
            }
        } else {
            try draw(try path(of: node), style: style)
        }
    }

    private func path(of node: SVGNode) throws -> CGPath {
        func value(_ name: String) throws -> CGFloat {
            try node.attributes[name].map(SVGScanner.length) ?? 0
        }

        switch node.name {
        case "path":
            return try SVGPathParser.path(from: node.attributes["d"] ?? "")
        case "rect":
            let rect = CGRect(
                x: try value("x"), y: try value("y"),
                width: try value("width"), height: try value("height")
            )
            guard rect.width > 0, rect.height > 0 else { return CGMutablePath() }
            // Either radius stands in for the other when only one is given.
            let rx = try value(node.attributes["rx"] == nil ? "ry" : "rx")
            let ry = try value(node.attributes["ry"] == nil ? "rx" : "ry")
            return CGPath(
                roundedRect: rect,
                cornerWidth: min(max(rx, 0), rect.width / 2),
                cornerHeight: min(max(ry, 0), rect.height / 2),
                transform: nil
            )
        case "circle", "ellipse":
            let rx = try value(node.name == "circle" ? "r" : "rx")
            let ry = try value(node.name == "circle" ? "r" : "ry")
            guard rx > 0, ry > 0 else { return CGMutablePath() }
            return CGPath(
                ellipseIn: CGRect(
                    x: try value("cx") - rx, y: try value("cy") - ry,
                    width: rx * 2, height: ry * 2
                ),
                transform: nil
            )
        case "polygon", "polyline":
            let values = try SVGScanner.numbers(in: node.attributes["points"] ?? "")
            guard values.count.isMultiple(of: 2) else { throw LogoSVGError.malformed("points") }
            let path = CGMutablePath()
            path.addLines(between: stride(from: 0, to: values.count, by: 2).map {
                CGPoint(x: values[$0], y: values[$0 + 1])
            })
            if node.name == "polygon", !path.isEmpty { path.closeSubpath() }
            return path
        default:
            throw LogoSVGError.unsupported("element \(node.name)")
        }
    }

    private func draw(_ path: CGPath, style: SVGStyle) throws {
        guard !path.isEmpty else { return }

        try paint(style.fill, opacity: style.fillOpacity, bounds: path.boundingBoxOfPath) { color in
            context.addPath(path)
            if let color {
                context.setFillColor(color)
                context.fillPath(using: style.fillRule)
            } else {
                context.clip(using: style.fillRule)
            }
        }

        guard style.strokeWidth > 0 else { return }
        context.setLineWidth(style.strokeWidth)
        context.setLineCap(style.lineCap)
        context.setLineJoin(style.lineJoin)
        context.setMiterLimit(style.miterLimit)
        try paint(style.stroke, opacity: style.strokeOpacity, bounds: path.boundingBoxOfPath) { color in
            context.addPath(path)
            if let color {
                context.setStrokeColor(color)
                context.strokePath()
            } else {
                context.replacePathWithStrokedPath()
                context.clip()
            }
        }
    }

    /// Calls `cover` with a color to fill the shape with, or with nil to clip
    /// to the shape before a gradient is drawn over it.
    private func paint(
        _ paint: SVGPaint,
        opacity: CGFloat,
        bounds: CGRect,
        cover: (CGColor?) -> Void
    ) throws {
        switch paint {
        case .none:
            return
        case .color(let color):
            cover(color.cgColor(opacity: opacity))
        case .reference(let id):
            guard let node = definitions[id] else { throw LogoSVGError.malformed("Missing #\(id).") }
            let gradient = try SVGGradient(node, viewBox: viewBox)
            if let color = gradient.solidColor {
                cover(color.cgColor(opacity: opacity))
                return
            }
            context.saveGState()
            defer { context.restoreGState() }
            cover(nil)
            gradient.draw(in: context, opacity: opacity, bounds: bounds)
        }
    }

    private func applyClip(_ id: String) throws {
        guard let node = definitions[id], node.name == "clipPath" else {
            throw LogoSVGError.malformed("Missing clip path #\(id).")
        }
        guard node.attributes.keys.allSatisfy({ $0 == "id" }) else {
            throw LogoSVGError.unsupported("clipPath attributes")
        }
        // One shape is what the logos use; more would have to be united.
        guard let shape = node.children.first, node.children.count == 1 else {
            throw LogoSVGError.unsupported("clipPath with \(node.children.count) shapes")
        }
        let style = try SVGStyle().applying(shape)
        let outline = try path(of: shape)
        var transform = try shape.attributes["transform"].map(SVGScanner.transform) ?? .identity
        context.addPath(outline.copy(using: &transform) ?? outline)
        context.clip(using: style.clipRule)
    }
}

private nonisolated struct SVGGradient {
    private enum Shape {
        case linear(start: CGPoint, end: CGPoint)
        case radial(focus: CGPoint, center: CGPoint, radius: CGFloat)
    }

    /// Set when the gradient comes out as a single color.
    let solidColor: SVGColor?
    private let stops: [(offset: CGFloat, color: SVGColor)]
    private let shape: Shape
    private let transform: CGAffineTransform
    private let usesBounds: Bool

    private static let attributes: Set<String> = [
        "id", "x1", "y1", "x2", "y2", "cx", "cy", "r", "fx", "fy", "gradientUnits", "gradientTransform"
    ]

    init(_ node: SVGNode, viewBox: CGRect) throws {
        if let unknown = node.attributes.keys.first(where: { !Self.attributes.contains($0) }) {
            throw LogoSVGError.unsupported("attribute \(unknown) on \(node.name)")
        }
        let units = node.attributes["gradientUnits"] ?? "objectBoundingBox"
        guard units == "objectBoundingBox" || units == "userSpaceOnUse" else {
            throw LogoSVGError.unsupported("gradientUnits=\(units)")
        }
        let usesBounds = units == "objectBoundingBox"

        /// Percentages, and defaults, are of the shape's bounds or of the
        /// view box, whichever the gradient is laid out in.
        func value(_ name: String, default fraction: CGFloat, of whole: CGFloat, from origin: CGFloat) throws -> CGFloat {
            guard let text = node.attributes[name] else {
                return usesBounds ? fraction : origin + fraction * whole
            }
            guard text.hasSuffix("%") else { return try SVGScanner.length(text) }
            let part = try SVGScanner.fraction(text)
            return usesBounds ? part : origin + part * whole
        }
        func point(_ x: String, _ y: String, default defaults: (CGFloat, CGFloat)) throws -> CGPoint {
            CGPoint(
                x: try value(x, default: defaults.0, of: viewBox.width, from: viewBox.minX),
                y: try value(y, default: defaults.1, of: viewBox.height, from: viewBox.minY)
            )
        }

        var isPoint = false
        switch node.name {
        case "linearGradient":
            let start = try point("x1", "y1", default: (0, 0))
            let end = try point("x2", "y2", default: (1, 0))
            shape = .linear(start: start, end: end)
            isPoint = start == end
        case "radialGradient":
            let center = try point("cx", "cy", default: (0.5, 0.5))
            let diagonal = (viewBox.width * viewBox.width + viewBox.height * viewBox.height).squareRoot() / 2.0.squareRoot()
            let radius = try value("r", default: 0.5, of: diagonal, from: 0)
            let focus = CGPoint(
                x: node.attributes["fx"] == nil ? center.x : try point("fx", "fy", default: (0.5, 0.5)).x,
                y: node.attributes["fy"] == nil ? center.y : try point("fx", "fy", default: (0.5, 0.5)).y
            )
            shape = .radial(focus: focus, center: center, radius: radius)
            isPoint = radius <= 0
        default:
            throw LogoSVGError.unsupported("paint \(node.name)")
        }

        var stops: [(offset: CGFloat, color: SVGColor)] = []
        for child in node.children {
            guard child.name == "stop" else { throw LogoSVGError.unsupported("\(child.name) in \(node.name)") }
            var offset: CGFloat = 0
            var color = SVGColor.black
            var opacity: CGFloat = 1
            for (name, text) in child.attributes {
                switch name {
                case "offset": offset = try SVGScanner.fraction(text)
                case "stop-color": color = try SVGColor(text)
                case "stop-opacity": opacity = try SVGScanner.fraction(text)
                case "id": break
                default: throw LogoSVGError.unsupported("attribute \(name) on stop")
                }
            }
            color.alpha = opacity
            // Offsets never go back.
            stops.append((max(offset, stops.last?.offset ?? 0), color))
        }
        guard let last = stops.last else { throw LogoSVGError.unsupported("gradient without stops") }

        self.stops = stops
        self.usesBounds = usesBounds
        transform = try node.attributes["gradientTransform"].map(SVGScanner.transform) ?? .identity
        solidColor = stops.count == 1 || isPoint ? last.color : nil
    }

    func draw(in context: CGContext, opacity: CGFloat, bounds: CGRect) {
        let colors = stops.map { $0.color.cgColor(opacity: opacity) }
        guard let gradient = CGGradient(
            colorsSpace: SVGColor.space,
            colors: colors as CFArray,
            locations: stops.map(\.offset)
        ) else { return }

        if usesBounds {
            context.translateBy(x: bounds.minX, y: bounds.minY)
            context.scaleBy(x: bounds.width, y: bounds.height)
        }
        context.concatenate(transform)
        let options: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        switch shape {
        case .linear(let start, let end):
            context.drawLinearGradient(gradient, start: start, end: end, options: options)
        case .radial(let focus, let center, let radius):
            context.drawRadialGradient(
                gradient,
                startCenter: focus, startRadius: 0,
                endCenter: center, endRadius: radius,
                options: options
            )
        }
    }
}

// MARK: - Text

/// Reads SVG's number lists, in which separators are optional wherever the
/// next number is unmistakable: `1.5.5-2` is 1.5, 0.5 and -2.
private nonisolated struct SVGScanner {
    private let bytes: [UInt8]
    private var index = 0

    init(_ text: String) {
        bytes = Array(text.utf8)
    }

    var next: UInt8? {
        index < bytes.count ? bytes[index] : nil
    }

    mutating func skipSeparators() {
        while let byte = next, byte == 0x20 || byte == 0x2C || (0x09...0x0D).contains(byte) {
            index += 1
        }
    }

    mutating func take() -> UInt8? {
        guard let byte = next else { return nil }
        index += 1
        return byte
    }

    /// Whether a number starts here.
    var isAtNumber: Bool {
        guard let next else { return false }
        return Self.isDigit(next) || next == UInt8(ascii: ".") || next == UInt8(ascii: "-") || next == UInt8(ascii: "+")
    }

    mutating func number() throws -> CGFloat {
        skipSeparators()
        let start = index
        if next == UInt8(ascii: "-") || next == UInt8(ascii: "+") { index += 1 }
        skipDigits()
        if next == UInt8(ascii: ".") {
            index += 1
            skipDigits()
        }
        if next == UInt8(ascii: "e") || next == UInt8(ascii: "E") {
            index += 1
            if next == UInt8(ascii: "-") || next == UInt8(ascii: "+") { index += 1 }
            skipDigits()
        }
        let text = String(decoding: bytes[start..<index], as: UTF8.self)
        guard let value = Double(text), value.isFinite else {
            throw LogoSVGError.malformed("number \(text)")
        }
        return value
    }

    /// An arc's flag: a single 0 or 1, which may touch the next number.
    mutating func flag() throws -> Bool {
        skipSeparators()
        switch take() {
        case UInt8(ascii: "0"): return false
        case UInt8(ascii: "1"): return true
        default: throw LogoSVGError.malformed("arc flag")
        }
    }

    private mutating func skipDigits() {
        while let next, Self.isDigit(next) { index += 1 }
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

    static func numbers(in text: String) throws -> [CGFloat] {
        var scanner = SVGScanner(text)
        var values: [CGFloat] = []
        scanner.skipSeparators()
        while scanner.next != nil {
            values.append(try scanner.number())
            scanner.skipSeparators()
        }
        return values
    }

    /// A plain number, with or without `px`.
    static func length(_ text: String) throws -> CGFloat {
        let digits = text.hasSuffix("px") ? String(text.dropLast(2)) : text
        let values = try numbers(in: digits)
        guard values.count == 1 else { throw LogoSVGError.unsupported("length \(text)") }
        return values[0]
    }

    /// A number or percentage, kept between 0 and 1.
    static func fraction(_ text: String) throws -> CGFloat {
        let value = text.hasSuffix("%") ? try length(String(text.dropLast())) / 100 : try length(text)
        return min(max(value, 0), 1)
    }

    static func transform(_ text: String) throws -> CGAffineTransform {
        var result = CGAffineTransform.identity
        for call in text.split(separator: ")") {
            let parts = call.split(separator: "(", omittingEmptySubsequences: false)
            let name = (parts.first ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " ,\n\t\r"))
            if name.isEmpty, parts.count == 1 { continue }
            guard parts.count == 2 else { throw LogoSVGError.malformed("transform \(text)") }

            let values = try numbers(in: String(parts[1]))
            let step: CGAffineTransform
            switch (name, values.count) {
            case ("matrix", 6):
                step = CGAffineTransform(
                    a: values[0], b: values[1], c: values[2], d: values[3], tx: values[4], ty: values[5]
                )
            case ("translate", 1), ("translate", 2):
                step = CGAffineTransform(translationX: values[0], y: values.count > 1 ? values[1] : 0)
            case ("scale", 1), ("scale", 2):
                step = CGAffineTransform(scaleX: values[0], y: values.count > 1 ? values[1] : values[0])
            case ("rotate", 1):
                step = CGAffineTransform(rotationAngle: values[0] * .pi / 180)
            case ("rotate", 3):
                step = CGAffineTransform(translationX: values[1], y: values[2])
                    .rotated(by: values[0] * .pi / 180)
                    .translatedBy(x: -values[1], y: -values[2])
            default:
                throw LogoSVGError.unsupported("transform \(text)")
            }
            // The first one listed is the outermost.
            result = step.concatenating(result)
        }
        return result
    }
}

private nonisolated enum SVGPathParser {
    static func path(from text: String) throws -> CGPath {
        let path = CGMutablePath()
        var scanner = SVGScanner(text)
        var command: UInt8?
        var current = CGPoint.zero
        var start = CGPoint.zero
        // The last curve's second control point, which a smooth curve of
        // the same degree mirrors.
        var cubicControl: CGPoint?
        var quadControl: CGPoint?

        scanner.skipSeparators()
        while let next = scanner.next {
            if scanner.isAtNumber {
                // Numbers after a complete command repeat it; after a move
                // they are lines.
                switch command {
                case UInt8(ascii: "M"): command = UInt8(ascii: "L")
                case UInt8(ascii: "m"): command = UInt8(ascii: "l")
                case nil, UInt8(ascii: "Z"), UInt8(ascii: "z"): throw LogoSVGError.malformed("path data")
                default: break
                }
            } else {
                command = next
                _ = scanner.take()
            }
            guard let command else { throw LogoSVGError.malformed("path data") }
            let isRelative = command >= UInt8(ascii: "a")
            let origin = isRelative ? current : .zero
            func point() throws -> CGPoint {
                CGPoint(x: try scanner.number() + origin.x, y: try scanner.number() + origin.y)
            }

            var nextCubicControl: CGPoint?
            var nextQuadControl: CGPoint?
            guard command == UInt8(ascii: "M") || command == UInt8(ascii: "m") || !path.isEmpty else {
                throw LogoSVGError.malformed("path data")
            }

            switch command & ~0x20 {
            case UInt8(ascii: "M"):
                current = try point()
                start = current
                path.move(to: current)
            case UInt8(ascii: "L"):
                current = try point()
                path.addLine(to: current)
            case UInt8(ascii: "H"):
                current.x = try scanner.number() + origin.x
                path.addLine(to: current)
            case UInt8(ascii: "V"):
                current.y = try scanner.number() + origin.y
                path.addLine(to: current)
            case UInt8(ascii: "C"):
                let control1 = try point()
                let control2 = try point()
                current = try point()
                path.addCurve(to: current, control1: control1, control2: control2)
                nextCubicControl = control2
            case UInt8(ascii: "S"):
                let control1 = mirrored(cubicControl, around: current)
                let control2 = try point()
                current = try point()
                path.addCurve(to: current, control1: control1, control2: control2)
                nextCubicControl = control2
            case UInt8(ascii: "Q"):
                let control = try point()
                current = try point()
                path.addQuadCurve(to: current, control: control)
                nextQuadControl = control
            case UInt8(ascii: "T"):
                let control = mirrored(quadControl, around: current)
                current = try point()
                path.addQuadCurve(to: current, control: control)
                nextQuadControl = control
            case UInt8(ascii: "A"):
                let rx = try scanner.number()
                let ry = try scanner.number()
                let rotation = try scanner.number()
                let isLarge = try scanner.flag()
                let isSweep = try scanner.flag()
                let end = try point()
                addArc(
                    to: path, from: current, end: end, rx: abs(rx), ry: abs(ry),
                    rotation: rotation * .pi / 180, isLarge: isLarge, isSweep: isSweep
                )
                current = end
            case UInt8(ascii: "Z"):
                path.closeSubpath()
                current = start
            default:
                throw LogoSVGError.malformed("path command")
            }
            cubicControl = nextCubicControl
            quadControl = nextQuadControl
            scanner.skipSeparators()
        }
        return path
    }

    private static func mirrored(_ control: CGPoint?, around point: CGPoint) -> CGPoint {
        guard let control else { return point }
        return CGPoint(x: 2 * point.x - control.x, y: 2 * point.y - control.y)
    }

    /// SVG gives an arc by its ends; Core Graphics wants its center. The
    /// conversion is the one in the SVG specification, appendix B.2.4.
    private static func addArc(
        to path: CGMutablePath,
        from start: CGPoint,
        end: CGPoint,
        rx: CGFloat,
        ry: CGFloat,
        rotation: CGFloat,
        isLarge: Bool,
        isSweep: Bool
    ) {
        guard start != end else { return }
        guard rx > 0, ry > 0 else {
            path.addLine(to: end)
            return
        }

        let (sine, cosine) = (sin(rotation), cos(rotation))
        let dx = (start.x - end.x) / 2
        let dy = (start.y - end.y) / 2
        let x = cosine * dx + sine * dy
        let y = cosine * dy - sine * dx

        // Radii too small to reach both ends grow until they do.
        let reach = (x * x) / (rx * rx) + (y * y) / (ry * ry)
        let growth = max(reach.squareRoot(), 1)
        let rx = rx * growth
        let ry = ry * growth

        let denominator = rx * rx * y * y + ry * ry * x * x
        let factor = max((rx * rx * ry * ry - denominator) / denominator, 0).squareRoot()
            * (isLarge == isSweep ? -1 : 1)
        let centerX = factor * rx * y / ry
        let centerY = -factor * ry * x / rx

        let startAngle = atan2((y - centerY) / ry, (x - centerX) / rx)
        let endAngle = atan2((-y - centerY) / ry, (-x - centerX) / rx)

        // A circle of radius 1 around the origin, stretched, turned and moved
        // onto the ellipse.
        let ellipse = CGAffineTransform(
            translationX: cosine * centerX - sine * centerY + (start.x + end.x) / 2,
            y: sine * centerX + cosine * centerY + (start.y + end.y) / 2
        )
        .rotated(by: rotation)
        .scaledBy(x: rx, y: ry)
        path.addArc(
            center: .zero, radius: 1,
            startAngle: startAngle, endAngle: endAngle,
            clockwise: !isSweep, transform: ellipse
        )
    }
}
