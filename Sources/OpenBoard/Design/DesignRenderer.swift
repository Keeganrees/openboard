import AppKit

/// One step of drawing an element, in canvas coordinates (y down).
enum DrawOp {
    case fill(CGPath, NSColor)
    case stroke(CGPath, NSColor, width: CGFloat, dash: [CGFloat])
    /// Lines clipped to a shape: hachure and cross-hatch fills.
    case hatch(clip: CGPath, lines: CGPath, NSColor, width: CGFloat)
    /// One line of text; `origin` is its top-left.
    case text(String, origin: CGPoint, font: NSFont, color: NSColor)
    case image(fileID: String, CGRect)
}

/// An element as drawing steps, turned by `angle` around `center` and faded by `opacity`.
struct ElementDrawing {
    var ops: [DrawOp] = []
    var center: CGPoint = .zero
    var angle: CGFloat = 0
    var opacity: CGFloat = 1
}

/// Turns elements into drawing steps: clean or hand-drawn lines, fills, arrowheads, labels. The
/// canvas, the PNG and SVG exports, and the thumbnails all draw from these.
enum DesignRenderer {
    static func drawing(for element: DesignElement, background: NSColor) -> ElementDrawing {
        var drawing = ElementDrawing(center: element.center, angle: element.kind.isPath ? 0 : CGFloat(element.angle),
                                     opacity: CGFloat(max(0, min(1, element.opacity))))
        let stroke = DesignColor.stroke(element.strokeColor)
        let width = CGFloat(element.strokeWidth)
        let dash = dashPattern(element.strokeStyle, width: width)
        let rough = element.roughness > 0 && element.kind != .freedraw

        func addStroke(_ path: CGPath, pass seedOffset: Int = 0) {
            if rough {
                drawing.ops.append(.stroke(Rough.path(path, roughness: element.roughness, seed: element.seed &+ seedOffset), stroke, width: width, dash: dash))
                // The second, offset pass of a hand-drawn line; dashed lines take one.
                if dash.isEmpty {
                    drawing.ops.append(.stroke(Rough.path(path, roughness: element.roughness, seed: element.seed &+ seedOffset &+ 7919), stroke,
                                               width: width, dash: dash))
                }
            } else {
                drawing.ops.append(.stroke(path, stroke, width: width, dash: dash))
            }
        }

        switch element.kind {
        case .rectangle, .diamond, .ellipse, .cylinder:
            let outline = shapePath(element)
            addFill(element, outline: outline, rough: rough, into: &drawing)
            addStroke(outline)
            if element.kind == .cylinder {
                addStroke(cylinderLip(element), pass: 13)
            }
            addLabel(element, background: nil, into: &drawing)
        case .arrow, .line:
            let points = DesignGeometry.pathPoints(element)
            guard points.count >= 2 else { break }
            let line = polyline(points, cornerRadius: element.arrowStyle == .elbow && element.rounded ? 10 : 0)
            addStroke(line)
            for (head, isStart) in [(element.startArrowhead, true), (element.endArrowhead, false)] where head != .none {
                let tip = isStart ? points[0] : points[points.count - 1]
                let size = arrowheadSize(width)
                let back = point(along: isStart ? points : points.reversed(), atDistance: size)
                let parts = arrowheadPaths(head, tip: tip, direction: (tip - back).normalized, size: size)
                for path in parts.filled { drawing.ops.append(.fill(path, stroke)) }
                for path in parts.knockedOut { drawing.ops.append(.fill(path, background)) }
                for path in parts.stroked { addStroke(path, pass: isStart ? 31 : 37) }
            }
            addLabel(element, background: background, into: &drawing)
        case .freedraw:
            let points = element.worldPoints
            if points.count == 1 {
                let r = width * 0.8
                drawing.ops.append(.fill(CGPath(ellipseIn: CGRect(x: points[0].x - r, y: points[0].y - r, width: r * 2, height: r * 2), transform: nil), stroke))
            } else {
                if element.backgroundColor != "transparent", let fill = DesignColor.fill(element.backgroundColor) {
                    drawing.ops.append(.fill(smoothPath(points, closed: true), fill))
                }
                drawing.ops.append(.stroke(smoothPath(points, closed: false), stroke, width: width * 1.5, dash: []))
            }
        case .text:
            addText(element.text, in: element.rect, element: element, into: &drawing)
        case .image:
            if let fileID = element.fileId {
                drawing.ops.append(.image(fileID: fileID, element.rect))
            }
        }
        return drawing
    }

    // MARK: Shapes

    static func cornerRadius(_ element: DesignElement) -> CGFloat {
        guard element.rounded else { return 0 }
        return min(16, min(abs(element.width), abs(element.height)) * 0.2)
    }

    /// The outline of a shape, unturned.
    static func shapePath(_ element: DesignElement) -> CGPath {
        let rect = element.rect.standardized
        switch element.kind {
        case .ellipse:
            return CGPath(ellipseIn: rect, transform: nil)
        case .diamond:
            let top = CGPoint(x: rect.midX, y: rect.minY), right = CGPoint(x: rect.maxX, y: rect.midY)
            let bottom = CGPoint(x: rect.midX, y: rect.maxY), left = CGPoint(x: rect.minX, y: rect.midY)
            let path = CGMutablePath()
            let radius = element.rounded ? min(12, min(rect.width, rect.height) * 0.12) : 0
            if radius > 0 {
                path.move(to: CGPoint(x: (top.x + left.x) / 2, y: (top.y + left.y) / 2))
                path.addArc(tangent1End: top, tangent2End: right, radius: radius)
                path.addArc(tangent1End: right, tangent2End: bottom, radius: radius)
                path.addArc(tangent1End: bottom, tangent2End: left, radius: radius)
                path.addArc(tangent1End: left, tangent2End: top, radius: radius)
            } else {
                path.addLines(between: [top, right, bottom, left])
            }
            path.closeSubpath()
            return path
        case .cylinder:
            let ry = cylinderCap(rect)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + ry))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - ry))
            addHalfEllipse(path, center: CGPoint(x: rect.midX, y: rect.maxY - ry), rx: rect.width / 2, ry: ry, lower: true)
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + ry))
            addHalfEllipse(path, center: CGPoint(x: rect.midX, y: rect.minY + ry), rx: rect.width / 2, ry: ry, lower: false)
            path.closeSubpath()
            return path
        default:
            let radius = min(cornerRadius(element), rect.width / 2, rect.height / 2)
            return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
    }

    static func cylinderCap(_ rect: CGRect) -> CGFloat {
        min(rect.height * 0.18, max(5, rect.width * 0.12))
    }

    /// The front edge of a cylinder's top.
    private static func cylinderLip(_ element: DesignElement) -> CGPath {
        let rect = element.rect.standardized
        let ry = cylinderCap(rect)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + ry))
        addHalfEllipse(path, center: CGPoint(x: rect.midX, y: rect.minY + ry), rx: rect.width / 2, ry: ry, lower: true)
        return path
    }

    /// Half an ellipse, left to right through the bottom (`lower`) or right to left through the top.
    private static func addHalfEllipse(_ path: CGMutablePath, center: CGPoint, rx: CGFloat, ry: CGFloat, lower: Bool) {
        let transform = CGAffineTransform(translationX: center.x, y: center.y).scaledBy(x: max(rx, 0.01), y: max(ry, 0.01))
        // y points down: angle π (left) to 0 (right) through π/2 (bottom) is counterclockwise in these terms.
        if lower {
            path.addArc(center: .zero, radius: 1, startAngle: .pi, endAngle: 0, clockwise: true, transform: transform)
        } else {
            path.addArc(center: .zero, radius: 1, startAngle: 0, endAngle: .pi, clockwise: true, transform: transform)
        }
    }

    private static func addFill(_ element: DesignElement, outline: CGPath, rough: Bool, into drawing: inout ElementDrawing) {
        switch element.fillStyle {
        case .solid:
            if let fill = DesignColor.fill(element.backgroundColor) { drawing.ops.append(.fill(outline, fill)) }
        case .hachure, .crossHatch:
            guard let color = DesignColor.hatch(element.backgroundColor) else { return }
            let rect = element.rect.standardized
            let gap = max(7, CGFloat(element.strokeWidth) * 4)
            var lines = hatchLines(in: rect, angle: -.pi * 0.23, gap: gap)
            if element.fillStyle == .crossHatch {
                let cross = CGMutablePath()
                cross.addPath(lines)
                cross.addPath(hatchLines(in: rect, angle: .pi * 0.27, gap: gap))
                lines = cross
            }
            if rough { lines = Rough.path(lines, roughness: element.roughness, seed: element.seed &+ 101) }
            drawing.ops.append(.hatch(clip: outline, lines: lines, color, width: max(1, CGFloat(element.strokeWidth) * 0.6)))
        }
    }

    private static func hatchLines(in rect: CGRect, angle: CGFloat, gap: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let diagonal = hypot(rect.width, rect.height)
        let direction = CGPoint(x: cos(angle), y: sin(angle))
        let normal = CGPoint(x: -direction.y, y: direction.x)
        var offset = -diagonal / 2
        while offset <= diagonal / 2 {
            let mid = rect.center + normal * offset
            path.move(to: mid - direction * diagonal)
            path.addLine(to: mid + direction * diagonal)
            offset += gap
        }
        return path
    }

    static func dashPattern(_ style: DesignStrokeStyle, width: CGFloat) -> [CGFloat] {
        switch style {
        case .solid: []
        case .dashed: [8 + width, 6 + width * 1.5]
        case .dotted: [0.01, 4 + width * 2]
        }
    }

    // MARK: Lines

    /// A polyline, its corners rounded by `cornerRadius` (elbow arrows).
    static func polyline(_ points: [CGPoint], cornerRadius: CGFloat = 0) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        if cornerRadius > 0, points.count > 2 {
            for i in 1..<(points.count - 1) {
                let before = points[i].distance(to: points[i - 1]), after = points[i].distance(to: points[i + 1])
                path.addArc(tangent1End: points[i], tangent2End: points[i + 1], radius: min(cornerRadius, before / 2, after / 2))
            }
            path.addLine(to: points[points.count - 1])
        } else {
            for point in points.dropFirst() { path.addLine(to: point) }
        }
        return path
    }

    /// A drawn line through its points, smoothed with curves through their midpoints.
    static func smoothPath(_ points: [CGPoint], closed: Bool) -> CGPath {
        let path = CGMutablePath()
        guard points.count > 2 else { return polyline(points) }
        path.move(to: points[0])
        for i in 1..<(points.count - 1) {
            let mid = CGPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2)
            path.addQuadCurve(to: mid, control: points[i])
        }
        path.addLine(to: points[points.count - 1])
        if closed { path.closeSubpath() }
        return path
    }

    /// The point `distance` along the polyline from its first point.
    private static func point(along points: [CGPoint], atDistance distance: CGFloat) -> CGPoint {
        var remaining = distance
        for (a, b) in zip(points, points.dropFirst()) {
            let length = a.distance(to: b)
            if remaining <= length, length > 0 { return a + (b - a) * (remaining / length) }
            remaining -= length
        }
        // Shorter than the head: aim along the whole line.
        return points.last ?? .zero
    }

    static func arrowheadSize(_ width: CGFloat) -> CGFloat {
        10 + width * 3
    }

    /// An arrowhead's parts: filled in the line's color, filled with the canvas, and drawn as lines.
    static func arrowheadPaths(_ head: Arrowhead, tip: CGPoint, direction: CGPoint, size: CGFloat)
        -> (filled: [CGPath], knockedOut: [CGPath], stroked: [CGPath]) {
        let normal = CGPoint(x: -direction.y, y: direction.x)
        func at(_ back: CGFloat, _ side: CGFloat) -> CGPoint { tip - direction * back + normal * side }
        func closed(_ points: [CGPoint]) -> CGPath {
            let path = CGMutablePath()
            path.addLines(between: points)
            path.closeSubpath()
            return path
        }
        func line(_ a: CGPoint, _ b: CGPoint) -> CGPath {
            let path = CGMutablePath()
            path.addLines(between: [a, b])
            return path
        }
        func circle(_ center: CGPoint, _ r: CGFloat) -> CGPath {
            CGPath(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2), transform: nil)
        }
        let spread = size * 0.45
        let crow = [line(at(size, 0), at(0, spread)), line(at(size, 0), at(0, -spread)), line(at(size, 0), tip)]
        switch head {
        case .none:
            return ([], [], [])
        case .arrow:
            let path = CGMutablePath()
            path.addLines(between: [at(size, spread), tip, at(size, -spread)])
            return ([], [], [path])
        case .triangle:
            return ([closed([tip, at(size, spread), at(size, -spread)])], [], [])
        case .triangleOutline:
            let triangle = closed([tip, at(size, spread), at(size, -spread)])
            return ([], [triangle], [triangle])
        case .diamond:
            return ([closed([tip, at(size * 0.7, spread * 0.8), at(size * 1.4, 0), at(size * 0.7, -spread * 0.8)])], [], [])
        case .diamondOutline:
            let diamond = closed([tip, at(size * 0.7, spread * 0.8), at(size * 1.4, 0), at(size * 0.7, -spread * 0.8)])
            return ([], [diamond], [diamond])
        case .dot:
            return ([circle(at(size * 0.3, 0), size * 0.3)], [], [])
        case .circle:
            let ring = circle(at(size * 0.3, 0), size * 0.3)
            return ([], [ring], [ring])
        case .bar:
            return ([], [], [line(at(0, spread), at(0, -spread))])
        case .one:
            return ([], [], [line(at(size * 0.45, spread), at(size * 0.45, -spread)), line(at(size * 0.8, spread), at(size * 0.8, -spread))])
        case .many:
            return ([], [], crow)
        case .oneOrMany:
            return ([], [], crow + [line(at(size * 1.3, spread), at(size * 1.3, -spread))])
        case .zeroOrOne:
            let ring = circle(at(size * 1.15, 0), size * 0.3)
            return ([], [ring], [line(at(size * 0.45, spread), at(size * 0.45, -spread)), ring])
        case .zeroOrMany:
            let ring = circle(at(size * 1.45, 0), size * 0.3)
            return ([], [ring], crow + [ring])
        }
    }

    // MARK: Text

    private static func addLabel(_ element: DesignElement, background: NSColor?, into drawing: inout ElementDrawing) {
        guard element.hasLabel else { return }
        let rect = DesignGeometry.labelRect(element)
        if let background {
            drawing.ops.append(.fill(CGPath(roundedRect: rect.insetBy(dx: -4, dy: -1), cornerWidth: 4, cornerHeight: 4, transform: nil), background))
        }
        // Left and right align across the shape's text area, not just the text.
        var box = rect
        if !element.kind.isLinear {
            let width = DesignText.labelWidth(for: element)
            box = CGRect(x: element.center.x - width / 2, y: rect.minY, width: width, height: rect.height)
        }
        addText(element.text, in: box, element: element, into: &drawing, wraps: true)
    }

    private static func addText(_ text: String, in box: CGRect, element: DesignElement, into drawing: inout ElementDrawing, wraps: Bool = false) {
        let font = DesignText.font(element.fontFamily, size: element.fontSize)
        let color = DesignColor.stroke(element.strokeColor)
        let lineHeight = DesignText.lineHeight(element.fontSize)
        let lines = DesignText.lines(text, font: font, maxWidth: wraps ? box.width + 1 : nil)
        // Centers the glyphs in the taller line box.
        let inset = (lineHeight - (font.ascender - font.descender)) / 2
        for (index, line) in lines.enumerated() where !line.isEmpty {
            let width = DesignText.width(of: line, font: font)
            let x: CGFloat = switch element.textAlign {
            case .left: box.minX
            case .center: box.midX - width / 2
            case .right: box.maxX - width
            }
            drawing.ops.append(.text(line, origin: CGPoint(x: x, y: box.minY + CGFloat(index) * lineHeight + inset), font: font, color: color))
        }
    }

    // MARK: Core Graphics

    /// Draws into the current graphics context, which must be flipped (y down).
    static func draw(_ drawing: ElementDrawing, in context: CGContext, images: DesignImages) {
        context.saveGState()
        defer { context.restoreGState() }
        if drawing.angle != 0 {
            context.translateBy(x: drawing.center.x, y: drawing.center.y)
            context.rotate(by: drawing.angle)
            context.translateBy(x: -drawing.center.x, y: -drawing.center.y)
        }
        let layered = drawing.opacity < 1
        if layered {
            context.setAlpha(drawing.opacity)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for op in drawing.ops {
            switch op {
            case .fill(let path, let color):
                context.addPath(path)
                context.setFillColor(color.cgColor)
                context.fillPath()
            case .stroke(let path, let color, let width, let dash):
                context.addPath(path)
                context.setStrokeColor(color.cgColor)
                context.setLineWidth(width)
                context.setLineDash(phase: 0, lengths: dash)
                context.strokePath()
                context.setLineDash(phase: 0, lengths: [])
            case .hatch(let clip, let lines, let color, let width):
                context.saveGState()
                context.addPath(clip)
                context.clip()
                context.addPath(lines)
                context.setStrokeColor(color.cgColor)
                context.setLineWidth(width)
                context.strokePath()
                context.restoreGState()
            case .text(let string, let origin, let font, let color):
                NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color]).draw(at: origin)
            case .image(let fileID, let rect):
                if let image = images.image(fileID) {
                    image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                } else {
                    context.setFillColor(NSColor.quaternaryLabelColor.cgColor)
                    context.fill(rect)
                }
            }
        }
        if layered { context.endTransparencyLayer() }
    }

    // MARK: Export

    /// The elements drawn on a white (or clear) page with a margin, at `scale`, in the light look.
    static func pngData(of elements: [DesignElement], images: DesignImages, scale: CGFloat = 2, background: Bool = true) -> Data? {
        guard let image = bitmap(of: elements, images: images, scale: scale, margin: 24, background: background) else { return nil }
        return image.representation(using: .png, properties: [:])
    }

    static func bitmap(of elements: [DesignElement], images: DesignImages, scale: CGFloat, margin: CGFloat,
                       background: Bool, appearance: NSAppearance? = NSAppearance(named: .aqua),
                       fitting maxSize: CGSize? = nil) -> NSBitmapImageRep? {
        guard let bounds = DesignGeometry.bounds(of: elements)?.insetBy(dx: -margin, dy: -margin) else { return nil }
        var scale = scale
        if let maxSize { scale = min(maxSize.width / max(bounds.width, 1), maxSize.height / max(bounds.height, 1), scale) }
        let pixelsWide = max(1, Int((bounds.width * scale).rounded(.up))), pixelsHigh = max(1, Int((bounds.height * scale).rounded(.up)))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixelsWide, pixelsHigh: pixelsHigh, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        rep.size = NSSize(width: CGFloat(pixelsWide) / max(scale, 1), height: CGFloat(pixelsHigh) / max(scale, 1))
        let context = graphics.cgContext
        // Flip to y down, like the canvas.
        context.translateBy(x: 0, y: CGFloat(pixelsHigh))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        let flipped = NSGraphicsContext(cgContext: context, flipped: true)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = flipped
        let draw = {
            let page = NSColor.white
            if background {
                context.setFillColor(page.cgColor)
                context.fill(bounds)
            }
            for element in elements {
                Self.draw(Self.drawing(for: element, background: background ? page : .white), in: context, images: images)
            }
        }
        if let appearance { appearance.performAsCurrentDrawingAppearance(draw) } else { draw() }
        NSGraphicsContext.current = previous
        return rep
    }

    /// A small picture of the elements for cards and the library, in the current look.
    static func thumbnail(of elements: [DesignElement], images: DesignImages, size: CGSize, appearance: NSAppearance?) -> NSImage? {
        guard let rep = bitmap(of: elements, images: images, scale: 2, margin: 12, background: false, appearance: appearance,
                               fitting: CGSize(width: size.width * 2, height: size.height * 2)) else { return nil }
        let image = NSImage(size: NSSize(width: CGFloat(rep.pixelsWide) / 2, height: CGFloat(rep.pixelsHigh) / 2))
        image.addRepresentation(rep)
        return image
    }

    // MARK: SVG

    static func svg(of elements: [DesignElement], images: DesignImages, background: Bool = true) -> String? {
        guard let bounds = DesignGeometry.bounds(of: elements)?.insetBy(dx: -24, dy: -24) else { return nil }
        var out = """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="\(n(bounds.minX)) \(n(bounds.minY)) \(n(bounds.width)) \(n(bounds.height))" \
            width="\(n(bounds.width))" height="\(n(bounds.height))">

            """
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            if background {
                out += "<rect x=\"\(n(bounds.minX))\" y=\"\(n(bounds.minY))\" width=\"\(n(bounds.width))\" height=\"\(n(bounds.height))\" fill=\"#ffffff\"/>\n"
            }
            var clipCount = 0
            for element in elements {
                let drawing = drawing(for: element, background: .white)
                var attributes = ""
                if drawing.angle != 0 {
                    attributes += " transform=\"rotate(\(n(drawing.angle * 180 / .pi)) \(n(drawing.center.x)) \(n(drawing.center.y)))\""
                }
                if drawing.opacity < 1 { attributes += " opacity=\"\(n(drawing.opacity))\"" }
                out += "<g\(attributes)>\n"
                for op in drawing.ops {
                    switch op {
                    case .fill(let path, let color):
                        out += "<path d=\"\(svgPath(path))\" fill=\"\(svgColor(color))\"\(svgOpacity(color, "fill-opacity"))/>\n"
                    case .stroke(let path, let color, let width, let dash):
                        let dashes = dash.isEmpty ? "" : " stroke-dasharray=\"\(dash.map { n($0) }.joined(separator: " "))\""
                        out += "<path d=\"\(svgPath(path))\" fill=\"none\" stroke=\"\(svgColor(color))\"\(svgOpacity(color, "stroke-opacity")) "
                            + "stroke-width=\"\(n(width))\" stroke-linecap=\"round\" stroke-linejoin=\"round\"\(dashes)/>\n"
                    case .hatch(let clip, let lines, let color, let width):
                        clipCount += 1
                        out += "<clipPath id=\"c\(clipCount)\"><path d=\"\(svgPath(clip))\"/></clipPath>\n"
                        out += "<path clip-path=\"url(#c\(clipCount))\" d=\"\(svgPath(lines))\" fill=\"none\" stroke=\"\(svgColor(color))\""
                            + "\(svgOpacity(color, "stroke-opacity")) stroke-width=\"\(n(width))\"/>\n"
                    case .text(let string, let origin, let font, let color):
                        let family = switch element.fontFamily {
                        case .sans: "-apple-system, Helvetica, Arial, sans-serif"
                        case .hand: "Noteworthy, 'Comic Sans MS', cursive"
                        case .serif: "ui-serif, 'New York', Georgia, serif"
                        case .mono: "ui-monospace, Menlo, monospace"
                        }
                        out += "<text x=\"\(n(origin.x))\" y=\"\(n(origin.y + font.ascender))\" font-family=\"\(family)\" "
                            + "font-size=\"\(n(font.pointSize))\" fill=\"\(svgColor(color))\" xml:space=\"preserve\">\(escape(string))</text>\n"
                    case .image(let fileID, let rect):
                        if let data = images.base64(fileID) {
                            out += "<image x=\"\(n(rect.minX))\" y=\"\(n(rect.minY))\" width=\"\(n(rect.width))\" height=\"\(n(rect.height))\" "
                                + "preserveAspectRatio=\"none\" href=\"data:\(DesignImages.mimeType(data));base64,\(data)\"/>\n"
                        }
                    }
                }
                out += "</g>\n"
            }
        }
        return out + "</svg>\n"
    }

    private static func n(_ value: CGFloat) -> String {
        let rounded = (value * 100).rounded() / 100
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.2f", rounded)
    }

    private static func svgColor(_ color: NSColor) -> String {
        DesignColor.hexString(color)
    }

    private static func svgOpacity(_ color: NSColor, _ attribute: String) -> String {
        let alpha = color.usingColorSpace(.sRGB)?.alphaComponent ?? 1
        return alpha < 0.999 ? " \(attribute)=\"\(n(alpha))\"" : ""
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func svgPath(_ path: CGPath) -> String {
        var parts: [String] = []
        path.applyWithBlock { element in
            let p = element.pointee.points
            switch element.pointee.type {
            case .moveToPoint: parts.append("M\(n(p[0].x)) \(n(p[0].y))")
            case .addLineToPoint: parts.append("L\(n(p[0].x)) \(n(p[0].y))")
            case .addQuadCurveToPoint: parts.append("Q\(n(p[0].x)) \(n(p[0].y)) \(n(p[1].x)) \(n(p[1].y))")
            case .addCurveToPoint: parts.append("C\(n(p[0].x)) \(n(p[0].y)) \(n(p[1].x)) \(n(p[1].y)) \(n(p[2].x)) \(n(p[2].y))")
            case .closeSubpath: parts.append("Z")
            @unknown default: break
            }
        }
        return parts.joined(separator: " ")
    }
}

// MARK: Hand-drawn lines

/// Hand-drawn versions of clean paths: each line wanders a little, the same way every time for the
/// same seed. Drawn twice with two seeds, like a pencil going over a line again.
enum Rough {
    static func path(_ path: CGPath, roughness: Int, seed: Int) -> CGPath {
        var random = SeededRandom(seed: seed)
        let amplitude = CGFloat(roughness) * 1.3
        let wavelength: CGFloat = 46
        let result = CGMutablePath()
        for (points, closed) in flatten(path, step: 5) where points.count > 1 {
            var lengths: [CGFloat] = [0]
            for (a, b) in zip(points, points.dropFirst()) { lengths.append(lengths[lengths.count - 1] + a.distance(to: b)) }
            let total = lengths[lengths.count - 1]
            let knotCount = Int(total / wavelength) + 2
            let knots = (0..<knotCount).map { _ in CGPoint(x: random.signed() * amplitude, y: random.signed() * amplitude) }
            func offset(at distance: CGFloat) -> CGPoint {
                let position = distance / wavelength
                let index = min(Int(position), knotCount - 2)
                let t = position - CGFloat(index)
                let smooth = t * t * (3 - 2 * t)
                return knots[index] + (knots[index + 1] - knots[index]) * smooth
            }
            var moved = zip(points, lengths).map { $0 + offset(at: $1) }
            if closed {
                // Overshoot the start a little, as a pen does.
                moved.append(contentsOf: moved.prefix(3).map { $0 + CGPoint(x: random.signed(), y: random.signed()) })
            }
            result.move(to: moved[0])
            for point in moved.dropFirst() { result.addLine(to: point) }
        }
        return result
    }

    /// The path's subpaths as points about `step` apart.
    static func flatten(_ path: CGPath, step: CGFloat) -> [(points: [CGPoint], closed: Bool)] {
        var subpaths: [(points: [CGPoint], closed: Bool)] = []
        var current: [CGPoint] = []
        var start = CGPoint.zero
        func finish(closed: Bool) {
            if current.count > 1 { subpaths.append((current, closed)) }
            current = []
        }
        func lineTo(_ end: CGPoint) {
            guard let last = current.last else { current = [end]; return }
            let count = max(1, Int(last.distance(to: end) / step))
            for i in 1...count { current.append(last + (end - last) * (CGFloat(i) / CGFloat(count))) }
        }
        func curve(_ count: Int, _ point: (CGFloat) -> CGPoint) {
            for i in 1...count { current.append(point(CGFloat(i) / CGFloat(count))) }
        }
        path.applyWithBlock { element in
            let p = element.pointee.points
            switch element.pointee.type {
            case .moveToPoint:
                finish(closed: false)
                start = p[0]
                current = [p[0]]
            case .addLineToPoint:
                lineTo(p[0])
            case .addQuadCurveToPoint:
                let from = current.last ?? start, control = p[0], to = p[1]
                let count = max(4, Int((from.distance(to: control) + control.distance(to: to)) / step))
                curve(count) { t in
                    let u = 1 - t
                    return from * (u * u) + control * (2 * u * t) + to * (t * t)
                }
            case .addCurveToPoint:
                let from = current.last ?? start, c1 = p[0], c2 = p[1], to = p[2]
                let count = max(4, Int((from.distance(to: c1) + c1.distance(to: c2) + c2.distance(to: to)) / step))
                curve(count) { t in
                    let u = 1 - t
                    return from * (u * u * u) + c1 * (3 * u * u * t) + c2 * (3 * u * t * t) + to * (t * t * t)
                }
            case .closeSubpath:
                lineTo(start)
                finish(closed: true)
                current = [start]
            @unknown default:
                break
            }
        }
        finish(closed: false)
        return subpaths
    }
}

/// xorshift: the same numbers for the same seed.
struct SeededRandom {
    private var state: UInt64

    init(seed: Int) {
        state = UInt64(truncatingIfNeeded: seed) &* 0x9E37_79B9_7F4A_7C15 | 1
    }

    mutating func next() -> CGFloat {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return CGFloat(state % 1_000_000) / 1_000_000
    }

    /// From -1 to 1.
    mutating func signed() -> CGFloat { next() * 2 - 1 }
}

// MARK: Pictures

/// Decoded pictures of a scene, by file id, kept while their data is unchanged.
final class DesignImages {
    private var files: [String: String] = [:]
    private var cache: [String: NSImage] = [:]

    init(files: [String: String] = [:]) {
        self.files = files
    }

    func update(_ files: [String: String]) {
        guard files != self.files else { return }
        for (id, data) in self.files where files[id] != data { cache[id] = nil }
        self.files = files
    }

    func base64(_ id: String) -> String? { files[id] }

    func image(_ id: String) -> NSImage? {
        if let image = cache[id] { return image }
        guard let base64 = files[id], let data = Data(base64Encoded: base64), let image = NSImage(data: data) else { return nil }
        cache[id] = image
        return image
    }

    static func mimeType(_ base64: String) -> String {
        base64.hasPrefix("/9j/") ? "image/jpeg" : "image/png"
    }

    /// A picture shrunk to at most `maxSide` points, as base64 PNG (JPEG when it has no transparency and PNG is large).
    static func encode(_ image: NSImage, maxSide: CGFloat = 1600) -> (base64: String, size: CGSize)? {
        var size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, maxSide / max(size.width, size.height))
        size = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        guard var data = rep.representation(using: .png, properties: [:]) else { return nil }
        if data.count > 600_000, let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]), jpeg.count < data.count,
           !hasTransparency(rep) {
            data = jpeg
        }
        return (data.base64EncodedString(), size)
    }

    private static func hasTransparency(_ rep: NSBitmapImageRep) -> Bool {
        let stepX = max(1, rep.pixelsWide / 40), stepY = max(1, rep.pixelsHigh / 40)
        for x in stride(from: 0, to: rep.pixelsWide, by: stepX) {
            for y in stride(from: 0, to: rep.pixelsHigh, by: stepY) where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 1) < 0.99 {
                return true
            }
        }
        return false
    }
}
