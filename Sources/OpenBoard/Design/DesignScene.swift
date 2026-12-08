import AppKit

/// A design's content: shapes, arrows, lines, drawings, text, and pictures, back to front. Stored as
/// JSON in the design's `scene`; the core keeps it as it comes. Fields decode leniently, so a scene
/// written by a newer version still opens.
struct DesignScene: Codable, Equatable {
    var elements: [DesignElement] = []
    /// Pictures, base64 PNG or JPEG, by file id.
    var files: [String: String] = [:]

    init(elements: [DesignElement] = [], files: [String: String] = [:]) {
        self.elements = elements
        self.files = files
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        elements = (try? container.decodeIfPresent([Lenient<DesignElement>].self, forKey: .elements))?.compactMap(\.value) ?? []
        files = container.value(.files, [:])
    }

    static func decode(_ json: String) -> DesignScene {
        guard !json.isEmpty, let data = json.data(using: .utf8) else { return DesignScene() }
        return (try? JSONDecoder().decode(DesignScene.self, from: data)) ?? DesignScene()
    }

    func encoded() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    func element(_ id: String) -> DesignElement? {
        elements.first { $0.id == id }
    }

    func index(of id: String) -> Int? {
        elements.firstIndex { $0.id == id }
    }
}

/// Skips one element that fails to decode instead of the whole scene.
private struct Lenient<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

extension KeyedDecodingContainer {
    /// The value for `key`, or `fallback` when it is missing or of another shape.
    func value<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
    }
}

// MARK: Element

struct DesignPoint: Codable, Equatable {
    var x: Double
    var y: Double

    init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    init(_ point: CGPoint) {
        self.init(x: point.x, y: point.y)
    }

    var cgPoint: CGPoint { CGPoint(x: x, y: y) }

    // Stored as `[x, y]`, which keeps long drawings small.
    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        x = try container.decode(Double.self)
        y = try container.decode(Double.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode((x * 100).rounded() / 100)
        try container.encode((y * 100).rounded() / 100)
    }
}

enum DesignFillStyle: String, Codable, CaseIterable {
    case hachure, crossHatch, solid
}

enum DesignStrokeStyle: String, Codable, CaseIterable {
    case solid, dashed, dotted
}

enum ArrowStyle: String, Codable, CaseIterable {
    case straight, curved, elbow
}

enum FontFamily: String, Codable, CaseIterable {
    case sans, hand, serif, mono
}

enum TextAlign: String, Codable, CaseIterable {
    case left, center, right
}

/// The ends of arrows and lines, UML's and crow's foot (entity relation) included.
enum Arrowhead: String, Codable, CaseIterable {
    case none, arrow, triangle, triangleOutline, diamond, diamondOutline, dot, circle, bar
    case one, many, oneOrMany, zeroOrOne, zeroOrMany
}

struct DesignElement: Codable, Equatable, Identifiable {
    enum Kind: String, Codable {
        case rectangle, diamond, ellipse, cylinder, arrow, line, freedraw, text, image

        /// Arrows and lines: points you can move one by one.
        var isLinear: Bool { self == .arrow || self == .line }
        var isPath: Bool { isLinear || self == .freedraw }
        /// Shapes that hold a label in their middle (arrows and lines hold one on their middle).
        var holdsLabel: Bool { self != .freedraw && self != .text && self != .image }
        /// What an arrow's end can stick to.
        var isBindable: Bool { !isPath }
    }

    var id: String
    var kind: Kind
    /// The box: top-left and size. A path's points are relative to its top-left.
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    /// Radians, clockwise, around the box's center. Paths stay at 0 and turn their points instead.
    var angle: Double = 0
    /// A palette name ("primary", "red", …) or `#rrggbb`.
    var strokeColor = "primary"
    /// A palette name, `#rrggbb`, or "transparent".
    var backgroundColor = "transparent"
    var fillStyle: DesignFillStyle = .solid
    var strokeWidth: Double = 2
    var strokeStyle: DesignStrokeStyle = .solid
    /// 0 clean, 1 hand-drawn, 2 sketchy.
    var roughness = 0
    /// 0 to 1.
    var opacity: Double = 1
    var rounded = true
    var points: [DesignPoint] = []
    /// The elements an arrow's ends stick to.
    var startBinding: String?
    var endBinding: String?
    var startArrowhead: Arrowhead = .none
    var endArrowhead: Arrowhead = .arrow
    var arrowStyle: ArrowStyle = .straight
    /// A text element's text, or a shape's or arrow's label.
    var text = ""
    var fontSize: Double = 20
    var fontFamily: FontFamily = .sans
    var textAlign: TextAlign = .center
    var fileId: String?
    /// Innermost group first.
    var groupIds: [String] = []
    var locked = false
    /// Keeps a hand-drawn line the same each time it draws.
    var seed = Int.random(in: 1...2_000_000)
    /// `openboard://task/<id>` or a web address; ⌘-click opens it.
    var link: String?

    init(id: String = UUID().uuidString, kind: Kind, x: Double, y: Double, width: Double = 0, height: Double = 0) {
        self.id = id
        self.kind = kind
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        if kind == .line { endArrowhead = .none }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(Kind.self, forKey: .kind)
        x = c.value(.x, 0)
        y = c.value(.y, 0)
        width = c.value(.width, 0)
        height = c.value(.height, 0)
        angle = c.value(.angle, 0)
        strokeColor = c.value(.strokeColor, "primary")
        backgroundColor = c.value(.backgroundColor, "transparent")
        fillStyle = c.value(.fillStyle, .solid)
        strokeWidth = c.value(.strokeWidth, 2)
        strokeStyle = c.value(.strokeStyle, .solid)
        roughness = c.value(.roughness, 0)
        opacity = c.value(.opacity, 1)
        rounded = c.value(.rounded, true)
        points = c.value(.points, [])
        startBinding = c.value(.startBinding, nil)
        endBinding = c.value(.endBinding, nil)
        startArrowhead = c.value(.startArrowhead, .none)
        endArrowhead = c.value(.endArrowhead, kind == .arrow ? .arrow : .none)
        arrowStyle = c.value(.arrowStyle, .straight)
        text = c.value(.text, "")
        fontSize = c.value(.fontSize, 20)
        fontFamily = c.value(.fontFamily, .sans)
        textAlign = c.value(.textAlign, .center)
        fileId = c.value(.fileId, nil)
        groupIds = c.value(.groupIds, [])
        locked = c.value(.locked, false)
        seed = c.value(.seed, 1)
        link = c.value(.link, nil)
    }

    var rect: CGRect {
        get { CGRect(x: x, y: y, width: width, height: height) }
        set {
            x = newValue.minX
            y = newValue.minY
            width = newValue.width
            height = newValue.height
        }
    }

    var center: CGPoint { CGPoint(x: x + width / 2, y: y + height / 2) }

    /// A path's points on the canvas.
    var worldPoints: [CGPoint] {
        points.map { CGPoint(x: x + $0.x, y: y + $0.y) }
    }

    /// Sets a path's points from canvas positions; its box becomes their bounds.
    mutating func setWorldPoints(_ world: [CGPoint]) {
        guard let first = world.first else { return }
        var minX = first.x, minY = first.y, maxX = first.x, maxY = first.y
        for point in world {
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        x = minX
        y = minY
        width = maxX - minX
        height = maxY - minY
        points = world.map { DesignPoint(x: $0.x - minX, y: $0.y - minY) }
    }

    mutating func move(by delta: CGSize) {
        x += delta.width
        y += delta.height
    }

    var outermostGroup: String? { groupIds.last }
    var hasLabel: Bool { kind.holdsLabel && !text.isEmpty }
}

// MARK: Style

/// The look new elements get, and what the style panel changes.
struct DesignStyle: Codable, Equatable {
    var strokeColor = "primary"
    var backgroundColor = "transparent"
    var fillStyle: DesignFillStyle = .solid
    var strokeWidth: Double = 2
    var strokeStyle: DesignStrokeStyle = .solid
    var roughness = 0
    var opacity: Double = 1
    var rounded = true
    var startArrowhead: Arrowhead = .none
    var endArrowhead: Arrowhead = .arrow
    var arrowStyle: ArrowStyle = .straight
    var fontSize: Double = 20
    var fontFamily: FontFamily = .sans
    var textAlign: TextAlign = .center

    func apply(to element: inout DesignElement) {
        element.strokeColor = strokeColor
        element.backgroundColor = element.kind.isPath && element.kind != .freedraw ? "transparent" : backgroundColor
        element.fillStyle = fillStyle
        element.strokeWidth = strokeWidth
        element.strokeStyle = element.kind == .freedraw ? .solid : strokeStyle
        element.roughness = roughness
        element.opacity = opacity
        element.rounded = rounded
        element.fontSize = fontSize
        element.fontFamily = fontFamily
        element.textAlign = textAlign
        if element.kind == .arrow {
            element.startArrowhead = startArrowhead
            element.endArrowhead = endArrowhead
            element.arrowStyle = arrowStyle
        } else if element.kind == .line {
            element.startArrowhead = .none
            element.endArrowhead = .none
            element.arrowStyle = arrowStyle == .elbow ? .straight : arrowStyle
        }
    }
}

// MARK: Colors

/// Element colors: palette names drawn in the system colors, so they follow light and dark, or
/// fixed `#rrggbb` colors.
enum DesignColor {
    static let strokes = ["primary", "gray", "red", "orange", "green", "blue", "purple"]
    static let backgrounds = ["transparent", "gray", "red", "yellow", "green", "blue", "purple"]

    static func base(_ token: String) -> NSColor {
        switch token {
        case "primary": .labelColor
        case "gray": .systemGray
        case "red": .systemRed
        case "orange": .systemOrange
        case "yellow": .systemYellow
        case "green": .systemGreen
        case "teal": .systemTeal
        case "blue": .systemBlue
        case "indigo": .systemIndigo
        case "purple": .systemPurple
        case "pink": .systemPink
        default: hex(token) ?? .labelColor
        }
    }

    static func stroke(_ token: String) -> NSColor {
        base(token)
    }

    /// A solid fill: palette colors as a light wash, fixed colors as they are.
    static func fill(_ token: String) -> NSColor? {
        if token == "transparent" || token.isEmpty { return nil }
        if token.hasPrefix("#") { return hex(token) }
        return base(token).withAlphaComponent(token == "primary" ? 0.12 : 0.22)
    }

    /// Hachure and cross-hatch lines.
    static func hatch(_ token: String) -> NSColor? {
        if token == "transparent" || token.isEmpty { return nil }
        if token.hasPrefix("#") { return hex(token) }
        return base(token).withAlphaComponent(0.7)
    }

    static func hex(_ string: String) -> NSColor? {
        var text = string.trimmingCharacters(in: .whitespaces)
        guard text.hasPrefix("#") else { return nil }
        text.removeFirst()
        if text.count == 3 { text = text.map { "\($0)\($0)" }.joined() }
        guard text.count == 6 || text.count == 8, let value = UInt64(text, radix: 16) else { return nil }
        let hasAlpha = text.count == 8
        let r = Double((value >> (hasAlpha ? 24 : 16)) & 0xFF) / 255
        let g = Double((value >> (hasAlpha ? 16 : 8)) & 0xFF) / 255
        let b = Double((value >> (hasAlpha ? 8 : 0)) & 0xFF) / 255
        let a = hasAlpha ? Double(value & 0xFF) / 255 : 1
        return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    static func hexString(_ color: NSColor) -> String {
        guard let rgb = color.usingColorSpace(.sRGB) else { return "#000000" }
        let r = Int((rgb.redComponent * 255).rounded()), g = Int((rgb.greenComponent * 255).rounded())
        let b = Int((rgb.blueComponent * 255).rounded())
        return String(format: "#%02x%02x%02x", r, g, b)
    }
}

// MARK: Text

enum DesignText {
    static let padding: CGFloat = 10

    static func font(_ family: FontFamily, size: Double) -> NSFont {
        let size = CGFloat(max(4, size))
        switch family {
        case .sans: return .systemFont(ofSize: size)
        case .hand: return NSFont(name: "Noteworthy-Light", size: size) ?? .systemFont(ofSize: size)
        case .mono: return .monospacedSystemFont(ofSize: size, weight: .regular)
        case .serif:
            let descriptor = NSFont.systemFont(ofSize: size).fontDescriptor.withDesign(.serif)
            return descriptor.flatMap { NSFont(descriptor: $0, size: size) } ?? NSFont(name: "Georgia", size: size) ?? .systemFont(ofSize: size)
        }
    }

    static func lineHeight(_ size: Double) -> CGFloat {
        (CGFloat(size) * 1.25).rounded(.up)
    }

    static func width(of line: String, font: NSFont) -> CGFloat {
        (line as NSString).size(withAttributes: [.font: font]).width
    }

    /// The text's lines, wrapped at `maxWidth` when given.
    static func lines(_ text: String, font: NSFont, maxWidth: CGFloat?) -> [String] {
        var result: [String] = []
        for paragraph in text.components(separatedBy: "\n") {
            guard let maxWidth, maxWidth > font.pointSize, width(of: paragraph, font: font) > maxWidth else {
                result.append(paragraph)
                continue
            }
            var line = ""
            for word in paragraph.split(separator: " ", omittingEmptySubsequences: false).map(String.init) {
                let candidate = line.isEmpty ? word : line + " " + word
                if width(of: candidate, font: font) <= maxWidth {
                    line = candidate
                    continue
                }
                if !line.isEmpty { result.append(line) }
                // A word wider than the line breaks between characters.
                line = ""
                for character in word {
                    if !line.isEmpty, width(of: line + String(character), font: font) > maxWidth {
                        result.append(line)
                        line = ""
                    }
                    line.append(character)
                }
            }
            result.append(line)
        }
        return result
    }

    static func size(_ text: String, family: FontFamily, fontSize: Double, maxWidth: CGFloat? = nil) -> CGSize {
        let font = Self.font(family, size: fontSize)
        let wrapped = Self.lines(text.isEmpty ? " " : text, font: font, maxWidth: maxWidth)
        let widest = wrapped.map { Self.width(of: $0, font: font) }.max() ?? 0
        return CGSize(width: ceil(widest) + 2, height: CGFloat(wrapped.count) * Self.lineHeight(fontSize))
    }

    /// Where a shape's label wraps: narrower in a diamond or an ellipse.
    static func labelWidth(for element: DesignElement) -> CGFloat {
        let inner: CGFloat = switch element.kind {
        case .diamond: element.width * 0.55
        case .ellipse: element.width * 0.72
        case .arrow, .line: max(element.width, 220)
        default: element.width
        }
        return max(20, inner - padding * 2)
    }
}

// MARK: Geometry

extension CGPoint {
    static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: CGPoint, s: CGFloat) -> CGPoint { CGPoint(x: a.x * s, y: a.y * s) }
    var length: CGFloat { hypot(x, y) }

    var normalized: CGPoint {
        let length = length
        return length > 0.0001 ? CGPoint(x: x / length, y: y / length) : CGPoint(x: 1, y: 0)
    }

    func rotated(by angle: CGFloat, around center: CGPoint = .zero) -> CGPoint {
        guard angle != 0 else { return self }
        let dx = x - center.x, dy = y - center.y
        let c = cos(angle), s = sin(angle)
        return CGPoint(x: center.x + dx * c - dy * s, y: center.y + dx * s + dy * c)
    }

    func distance(to other: CGPoint) -> CGFloat { (self - other).length }

    func distance(toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let ab = b - a
        let lengthSquared = ab.x * ab.x + ab.y * ab.y
        guard lengthSquared > 0 else { return distance(to: a) }
        let t = max(0, min(1, ((x - a.x) * ab.x + (y - a.y) * ab.y) / lengthSquared))
        return distance(to: a + ab * t)
    }
}

extension CGRect {
    init(corners a: CGPoint, _ b: CGPoint) {
        self.init(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    var center: CGPoint { CGPoint(x: midX, y: midY) }

    static func union(_ rects: [CGRect]) -> CGRect? {
        guard let first = rects.first else { return nil }
        return rects.dropFirst().reduce(first) { $0.union($1) }
    }
}

enum DesignGeometry {
    /// A path element's line as drawn: curved paths sampled, elbow arrows routed at right angles.
    static func pathPoints(_ element: DesignElement) -> [CGPoint] {
        let points = element.worldPoints
        guard element.kind.isLinear, points.count >= 2 else { return points }
        switch element.arrowStyle {
        case .straight: return points
        case .curved: return catmullRom(points)
        case .elbow: return elbowRoute(from: points[0], to: points[points.count - 1])
        }
    }

    /// Right angles between two points: across, along, and across again on the longer axis.
    static func elbowRoute(from a: CGPoint, to b: CGPoint) -> [CGPoint] {
        let dx = b.x - a.x, dy = b.y - a.y
        if abs(dx) < 0.5 || abs(dy) < 0.5 { return [a, b] }
        if abs(dx) >= abs(dy) {
            let midX = a.x + dx / 2
            return [a, CGPoint(x: midX, y: a.y), CGPoint(x: midX, y: b.y), b]
        }
        let midY = a.y + dy / 2
        return [a, CGPoint(x: a.x, y: midY), CGPoint(x: b.x, y: midY), b]
    }

    static func catmullRom(_ points: [CGPoint], samples: Int = 14) -> [CGPoint] {
        guard points.count > 2 else { return points }
        var result: [CGPoint] = [points[0]]
        for i in 0..<(points.count - 1) {
            let p0 = points[max(0, i - 1)], p1 = points[i], p2 = points[i + 1], p3 = points[min(points.count - 1, i + 2)]
            for step in 1...samples {
                let t = CGFloat(step) / CGFloat(samples), t2 = t * t, t3 = t2 * t
                let x = 0.5 * ((2 * p1.x) + (-p0.x + p2.x) * t + (2 * p0.x - 5 * p1.x + 4 * p2.x - p3.x) * t2 + (-p0.x + 3 * p1.x - 3 * p2.x + p3.x) * t3)
                let y = 0.5 * ((2 * p1.y) + (-p0.y + p2.y) * t + (2 * p0.y - 5 * p1.y + 4 * p2.y - p3.y) * t2 + (-p0.y + 3 * p1.y - 3 * p2.y + p3.y) * t3)
                result.append(CGPoint(x: x, y: y))
            }
        }
        return result
    }

    /// The point halfway along a polyline, for an arrow's label.
    static func midpoint(of points: [CGPoint]) -> CGPoint {
        guard points.count > 1 else { return points.first ?? .zero }
        let total = zip(points, points.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
        var remaining = total / 2
        for (a, b) in zip(points, points.dropFirst()) {
            let length = a.distance(to: b)
            if remaining <= length, length > 0 { return a + (b - a) * (remaining / length) }
            remaining -= length
        }
        return points[points.count - 1]
    }

    /// The box around an element as it shows, turned with it.
    static func bounds(_ element: DesignElement) -> CGRect {
        if element.kind.isPath {
            let points = pathPoints(element)
            guard let first = points.first else { return element.rect }
            var rect = CGRect(origin: first, size: .zero)
            for point in points { rect = rect.union(CGRect(origin: point, size: .zero)) }
            return rect
        }
        guard element.angle != 0 else { return element.rect }
        let corners = rotatedCorners(element)
        var rect = CGRect(origin: corners[0], size: .zero)
        for corner in corners { rect = rect.union(CGRect(origin: corner, size: .zero)) }
        return rect
    }

    /// Top-left, top-right, bottom-right, bottom-left, turned with the element.
    static func rotatedCorners(_ element: DesignElement) -> [CGPoint] {
        let r = element.rect, c = element.center, a = CGFloat(element.angle)
        return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
            .map { $0.rotated(by: a, around: c) }
    }

    static func bounds(of elements: [DesignElement]) -> CGRect? {
        CGRect.union(elements.map(bounds))
    }

    /// Whether `point` (on the canvas) touches the element: on a line, or inside a shape.
    static func hits(_ element: DesignElement, at point: CGPoint, tolerance: CGFloat) -> Bool {
        if element.kind.isPath {
            let points = pathPoints(element)
            let reach = tolerance + CGFloat(element.strokeWidth) / 2
            if points.count == 1 { return point.distance(to: points[0]) <= reach }
            if zip(points, points.dropFirst()).contains(where: { point.distance(toSegment: $0.0, $0.1) <= reach }) { return true }
            if element.hasLabel { return labelRect(element).insetBy(dx: -4, dy: -4).contains(point) }
            return false
        }
        let local = point.rotated(by: -CGFloat(element.angle), around: element.center) - element.center
        let a = max(element.width / 2, 0.5), b = max(element.height / 2, 0.5)
        let reach = tolerance + CGFloat(element.strokeWidth) / 2
        switch element.kind {
        case .text, .image:
            return abs(local.x) <= a + tolerance && abs(local.y) <= b + tolerance
        default:
            break
        }
        // Inside counts, empty or not: elements drawn on top of a shape come first, so they stay clickable.
        switch element.kind {
        case .ellipse:
            let r = hypot(local.x / a, local.y / b)
            return r <= 1 || abs(r - 1) * min(a, b) <= reach
        case .diamond:
            let v = abs(local.x) / a + abs(local.y) / b
            return v <= 1 || abs(v - 1) * min(a, b) / 1.4 <= reach
        default:
            return abs(local.x) <= a + reach && abs(local.y) <= b + reach
        }
    }

    /// Where a label sits: a shape's middle, or an arrow's halfway point.
    static func labelRect(_ element: DesignElement) -> CGRect {
        let size = DesignText.size(element.text, family: element.fontFamily, fontSize: element.fontSize, maxWidth: DesignText.labelWidth(for: element))
        let center = element.kind.isLinear ? midpoint(of: pathPoints(element)) : element.center
        return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }

    // MARK: Arrow ends

    /// Where an arrow aimed from `toward` meets the element's outline, a small gap outside it.
    static func outlinePoint(of element: DesignElement, toward target: CGPoint, gap: CGFloat = 5) -> CGPoint {
        let center = element.center, angle = CGFloat(element.angle)
        let direction = (target.rotated(by: -angle, around: center) - center).normalized
        let a = max(element.width / 2, 1), b = max(element.height / 2, 1)
        let dx = abs(direction.x), dy = abs(direction.y)
        let t: CGFloat = switch element.kind {
        case .ellipse: 1 / max(hypot(dx / a, dy / b), 0.0001)
        case .diamond: 1 / max(dx / a + dy / b, 0.0001)
        default: min(dx > 0.0001 ? a / dx : .infinity, dy > 0.0001 ? b / dy : .infinity)
        }
        return (center + direction * (t + gap)).rotated(by: angle, around: center)
    }

    /// The middle of the side that faces `target`, for elbow arrows.
    static func sidePoint(of element: DesignElement, toward target: CGPoint, gap: CGFloat = 5) -> CGPoint {
        let center = element.center, angle = CGFloat(element.angle)
        let local = target.rotated(by: -angle, around: center) - center
        let a = element.width / 2, b = element.height / 2
        let point: CGPoint = abs(local.x) / max(a, 1) >= abs(local.y) / max(b, 1)
            ? CGPoint(x: center.x + (local.x >= 0 ? a + gap : -a - gap), y: center.y)
            : CGPoint(x: center.x, y: center.y + (local.y >= 0 ? b + gap : -b - gap))
        return point.rotated(by: angle, around: center)
    }
}

extension DesignScene {
    /// Moves bound arrow ends onto the outlines of what they stick to, after anything moved.
    /// Ends whose element is gone come loose.
    mutating func updateBindings() {
        var byID: [String: DesignElement] = [:]
        for element in elements where element.kind.isBindable { byID[element.id] = element }
        for i in elements.indices where elements[i].kind == .arrow {
            var arrow = elements[i]
            guard arrow.startBinding != nil || arrow.endBinding != nil else { continue }
            let start = arrow.startBinding.flatMap { byID[$0] }
            let end = arrow.endBinding.flatMap { byID[$0] }
            if start == nil { arrow.startBinding = nil }
            if end == nil { arrow.endBinding = nil }
            var points = arrow.worldPoints
            guard points.count >= 2 else { continue }
            let last = points.count - 1
            if arrow.arrowStyle == .elbow {
                let from = start?.center ?? points[0], to = end?.center ?? points[last]
                if let start { points[0] = DesignGeometry.sidePoint(of: start, toward: to) }
                if let end { points[last] = DesignGeometry.sidePoint(of: end, toward: from) }
                points = [points[0], points[last]]
            } else {
                if let start {
                    let toward = points.count > 2 ? points[1] : (end?.center ?? points[last])
                    points[0] = DesignGeometry.outlinePoint(of: start, toward: toward)
                }
                if let end {
                    let toward = points.count > 2 ? points[last - 1] : (start?.center ?? points[0])
                    points[last] = DesignGeometry.outlinePoint(of: end, toward: toward)
                }
            }
            arrow.setWorldPoints(points)
            if arrow != elements[i] { elements[i] = arrow }
        }
    }

    /// Ids of `ids` plus every element that shares an outermost group with one of them.
    func expandingGroups(_ ids: Set<String>, inside group: String? = nil) -> Set<String> {
        var result = ids
        let groups = Set(elements.filter { ids.contains($0.id) }.compactMap { element -> String? in
            guard let group else { return element.outermostGroup }
            // Inside an entered group, the next group in from it.
            guard let index = element.groupIds.firstIndex(of: group), index > 0 else { return nil }
            return element.groupIds[index - 1]
        })
        guard !groups.isEmpty else { return result }
        for element in elements where element.groupIds.contains(where: groups.contains) {
            result.insert(element.id)
        }
        return result
    }
}
