import AppKit
import SwiftUI

/// The design's canvas in SwiftUI.
struct DesignCanvas: NSViewRepresentable {
    let editor: DesignEditor

    func makeNSView(context: Context) -> DesignCanvasView {
        DesignCanvasView(editor: editor)
    }

    func updateNSView(_ view: DesignCanvasView, context: Context) {}

    static func dismantleNSView(_ view: DesignCanvasView, coordinator: ()) {
        view.finishTextEditing()
        view.editor.onRedraw = nil
    }
}

/// Draws a design and turns the pointer and keys into changes: drawing with the tools, picking,
/// moving, resizing, and turning, point editing on arrows and lines, typing text in place, panning
/// and zooming, the right-click menu, and pictures dropped or pasted in.
final class DesignCanvasView: NSView, NSTextViewDelegate, NSMenuItemValidation {
    let editor: DesignEditor
    private var drag: Drag = .none
    /// The shape an arrow's end would stick to, outlined while dragging.
    private var bindTarget: String?
    private var erasing: Set<String> = []
    private var textView: DesignTextView?
    private var isFinishingText = false
    private var isSpaceDown = false
    private var lastPointer: CGPoint?
    private var drawings: [String: (element: DesignElement, drawing: ElementDrawing)] = [:]
    private static weak var lastActive: DesignCanvasView?

    /// The canvas the Design menu acts on: the one with the keyboard, or the last one used while it's on screen.
    static var current: DesignCanvasView? {
        if let focused = NSApp.keyWindow?.firstResponder as? DesignCanvasView { return focused }
        guard let last = lastActive, last.window?.isVisible == true else { return nil }
        return last
    }

    private enum Handle: CaseIterable {
        case nw, n, ne, e, se, s, sw, w, rotate

        /// -1 left, 0 middle, 1 right; and the same down the side.
        var sides: (x: Int, y: Int) {
            switch self {
            case .nw: (-1, -1)
            case .n: (0, -1)
            case .ne: (1, -1)
            case .e: (1, 0)
            case .se: (1, 1)
            case .s: (0, 1)
            case .sw: (-1, 1)
            case .w: (-1, 0)
            case .rotate: (0, 0)
            }
        }

        var isCorner: Bool { sides.x != 0 && sides.y != 0 }
    }

    private enum Drag {
        case none
        case pan(last: CGPoint)
        case marquee(start: CGPoint, current: CGPoint, base: Set<String>)
        case move(start: CGPoint, originals: [DesignElement])
        case resize(Handle, originals: [DesignElement], frame: CGRect)
        case rotate(center: CGPoint, start: CGFloat, originals: [DesignElement])
        case create(id: String, start: CGPoint)
        case point(id: String, index: Int)
        case freedraw(id: String)
        case erase(last: CGPoint)
    }

    init(editor: DesignEditor) {
        self.editor = editor
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL, .png, .tiff])
        editor.onRedraw = { [weak self] in
            self?.needsDisplay = true
            self?.layoutTextView()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func becomeFirstResponder() -> Bool {
        Self.lastActive = self
        return super.becomeFirstResponder()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        Self.lastActive = self
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window === window, !(window.firstResponder is NSTextView) else { return }
            window.makeFirstResponder(self)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        editor.viewDidResize(newSize)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }

    private var tolerance: CGFloat { 6 / editor.zoom }

    private func viewPoint(_ event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let scene = editor.scene
        if editor.showsGrid { drawGrid(in: context) }

        context.saveGState()
        context.scaleBy(x: editor.zoom, y: editor.zoom)
        context.translateBy(x: -editor.offset.x, y: -editor.offset.y)
        let visible = CGRect(origin: editor.toCanvas(.zero), size: CGSize(width: bounds.width / editor.zoom, height: bounds.height / editor.zoom))
            .insetBy(dx: -60, dy: -60)
        let background = NSColor.windowBackgroundColor
        for element in scene.elements {
            guard DesignGeometry.bounds(element).insetBy(dx: -20, dy: -20).intersects(visible) else { continue }
            var shown = element
            if shown.id == editor.editingTextID { shown.text = "" }
            var drawing = drawing(for: shown, background: background)
            if erasing.contains(element.id) { drawing.opacity *= 0.25 }
            DesignRenderer.draw(drawing, in: context, images: editor.images)
        }
        context.restoreGState()
        if drawings.count > scene.elements.count * 2 + 50 {
            let ids = Set(scene.elements.map(\.id))
            drawings = drawings.filter { ids.contains($0.key) }
        }
        drawLinks(in: context)
        drawOverlays(in: context)
    }

    private func drawing(for element: DesignElement, background: NSColor) -> ElementDrawing {
        if let cached = drawings[element.id], cached.element == element { return cached.drawing }
        let drawing = DesignRenderer.drawing(for: element, background: background)
        drawings[element.id] = (element, drawing)
        return drawing
    }

    private func drawGrid(in context: CGContext) {
        var step = DesignEditor.gridSize * editor.zoom
        var every = 5
        while step < 8 {
            step *= 5
            every = 1
        }
        let origin = editor.toView(.zero)
        let startX = origin.x.truncatingRemainder(dividingBy: step) - step
        let startY = origin.y.truncatingRemainder(dividingBy: step) - step
        let major = Int((-origin.x / step).rounded(.down)), majorY = Int((-origin.y / step).rounded(.down))
        context.setLineWidth(1)
        var x = startX, column = major - 1
        while x <= bounds.width {
            context.setStrokeColor(NSColor.separatorColor.withAlphaComponent(column % every == 0 ? 0.55 : 0.22).cgColor)
            context.strokeLineSegments(between: [CGPoint(x: x.rounded() + 0.5, y: 0), CGPoint(x: x.rounded() + 0.5, y: bounds.height)])
            x += step
            column += 1
        }
        var y = startY, row = majorY - 1
        while y <= bounds.height {
            context.setStrokeColor(NSColor.separatorColor.withAlphaComponent(row % every == 0 ? 0.55 : 0.22).cgColor)
            context.strokeLineSegments(between: [CGPoint(x: 0, y: y.rounded() + 0.5), CGPoint(x: bounds.width, y: y.rounded() + 0.5)])
            y += step
            row += 1
        }
    }

    /// A small link badge at the top-right of linked elements.
    private func drawLinks(in context: CGContext) {
        let accent = NSColor.controlAccentColor
        for element in editor.scene.elements where element.link != nil {
            let corner = editor.toView(CGPoint(x: DesignGeometry.bounds(element).maxX, y: DesignGeometry.bounds(element).minY))
            let badge = CGRect(x: corner.x - 2, y: corner.y - 16, width: 18, height: 18)
            context.setFillColor(accent.cgColor)
            context.fillEllipse(in: badge)
            if let symbol = NSImage(systemSymbolName: "link", accessibilityDescription: "Link")?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .bold).applying(.init(paletteColors: [.white]))) {
                symbol.draw(in: badge.insetBy(dx: 4, dy: 4.5), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
    }

    private var viewTransform: CGAffineTransform {
        CGAffineTransform(scaleX: editor.zoom, y: editor.zoom).translatedBy(x: -editor.offset.x, y: -editor.offset.y)
    }

    private func drawOverlays(in context: CGContext) {
        let accent = NSColor.controlAccentColor
        let scene = editor.scene
        context.setLineCap(.butt)
        context.setLineJoin(.miter)

        if let bindTarget, let target = scene.element(bindTarget) {
            let rotation = CGAffineTransform(translationX: target.center.x, y: target.center.y).rotated(by: target.angle)
                .translatedBy(x: -target.center.x, y: -target.center.y)
            var transform = rotation.concatenating(viewTransform)
            let outline = target.kind == .text || target.kind == .image ? CGPath(rect: target.rect, transform: nil) : DesignRenderer.shapePath(target)
            if let path = outline.copy(using: &transform) {
                context.addPath(path)
                context.setStrokeColor(accent.withAlphaComponent(0.45).cgColor)
                context.setLineWidth(5)
                context.strokePath()
            }
        }

        let selected = editor.selectedElements.filter { $0.id != editor.editingTextID || $0.kind != .text }
        if !selected.isEmpty && editor.tool == .selection || editor.tool == .hand && !selected.isEmpty {
            if selected.count > 1 {
                // Each element's own outline, then the box around them all.
                context.setStrokeColor(accent.withAlphaComponent(0.6).cgColor)
                context.setLineWidth(1)
                context.setLineDash(phase: 0, lengths: [4, 3])
                for element in selected {
                    context.addLines(between: corners(of: element).map(editor.toView))
                    context.closePath()
                    context.strokePath()
                }
                context.setLineDash(phase: 0, lengths: [])
            }
            if let single = selected.first, selected.count == 1, single.kind.isLinear {
                drawPointHandles(of: single, in: context)
            } else if let frame = selectionFrame() {
                drawFrame(frame, in: context)
            }
        }

        if case .marquee(let start, let current, _) = drag {
            let rect = CGRect(corners: editor.toView(start), editor.toView(current))
            context.setFillColor(accent.withAlphaComponent(0.08).cgColor)
            context.fill(rect)
            context.setStrokeColor(accent.withAlphaComponent(0.7).cgColor)
            context.setLineWidth(1)
            context.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
        }
    }

    private func corners(of element: DesignElement) -> [CGPoint] {
        if element.kind.isPath {
            let r = DesignGeometry.bounds(element)
            return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
        }
        return DesignGeometry.rotatedCorners(element)
    }

    /// The selection's frame on the canvas: one element's own (turned) box, or the box around several.
    private func selectionFrame() -> (rect: CGRect, angle: CGFloat)? {
        let selected = editor.selectedElements
        guard !selected.isEmpty, !selected.contains(where: \.locked) else { return nil }
        // A lone arrow or line shows its points instead.
        if selected.count == 1, let element = selected.first, element.kind.isLinear { return nil }
        if selected.count == 1, let element = selected.first, !element.kind.isPath {
            return (element.rect, CGFloat(element.angle))
        }
        guard let bounds = DesignGeometry.bounds(of: selected) else { return nil }
        return (bounds, 0)
    }

    /// Handle positions in the view.
    private func handlePositions(_ frame: (rect: CGRect, angle: CGFloat)) -> [(Handle, CGPoint)] {
        let r = frame.rect, c = r.center
        let showsEdges = r.width * editor.zoom > 40 && r.height * editor.zoom > 40
        var result: [(Handle, CGPoint)] = []
        for handle in Handle.allCases where handle != .rotate {
            if !handle.isCorner && !showsEdges { continue }
            let point = CGPoint(x: c.x + CGFloat(handle.sides.x) * r.width / 2, y: c.y + CGFloat(handle.sides.y) * r.height / 2)
            result.append((handle, editor.toView(point.rotated(by: frame.angle, around: c))))
        }
        let top = CGPoint(x: c.x, y: r.minY - 22 / editor.zoom).rotated(by: frame.angle, around: c)
        result.append((.rotate, editor.toView(top)))
        return result
    }

    private func drawFrame(_ frame: (rect: CGRect, angle: CGFloat), in context: CGContext) {
        let accent = NSColor.controlAccentColor
        let r = frame.rect.insetBy(dx: -4 / editor.zoom, dy: -4 / editor.zoom), c = frame.rect.center
        let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
            .map { editor.toView($0.rotated(by: frame.angle, around: c)) }
        context.setStrokeColor(accent.cgColor)
        context.setLineWidth(1)
        context.addLines(between: corners)
        context.closePath()
        context.strokePath()
        for (handle, point) in handlePositions(frame) {
            let size: CGFloat = handle == .rotate ? 9 : 8
            let box = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
            context.setFillColor(NSColor.white.cgColor)
            context.setStrokeColor(accent.cgColor)
            context.setLineWidth(1.25)
            if handle == .rotate {
                context.fillEllipse(in: box)
                context.strokeEllipse(in: box)
            } else {
                let path = CGPath(roundedRect: box, cornerWidth: 2, cornerHeight: 2, transform: nil)
                context.addPath(path)
                context.fillPath()
                context.addPath(path)
                context.strokePath()
            }
        }
    }

    private func drawPointHandles(of element: DesignElement, in context: CGContext) {
        let accent = NSColor.controlAccentColor
        let points = element.worldPoints.map(editor.toView)
        if element.arrowStyle != .elbow {
            for (a, b) in zip(points, points.dropFirst()) where a.distance(to: b) > 28 {
                let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                context.setFillColor(accent.withAlphaComponent(0.35).cgColor)
                context.fillEllipse(in: CGRect(x: mid.x - 3.5, y: mid.y - 3.5, width: 7, height: 7))
            }
        }
        for (index, point) in points.enumerated() {
            let isEnd = index == 0 || index == points.count - 1
            let bound = index == 0 ? element.startBinding != nil : (index == points.count - 1 ? element.endBinding != nil : false)
            let size: CGFloat = isEnd ? 10 : 8
            let box = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
            context.setFillColor((bound ? accent : NSColor.white).cgColor)
            context.fillEllipse(in: box)
            context.setStrokeColor(accent.cgColor)
            context.setLineWidth(1.5)
            context.strokeEllipse(in: box)
        }
    }

    // MARK: Finding things

    /// The topmost unlocked element at `point`.
    private func element(at point: CGPoint) -> DesignElement? {
        editor.scene.elements.reversed().first { !$0.locked && DesignGeometry.hits($0, at: point, tolerance: tolerance) }
    }

    /// The shape an arrow end at `point` sticks to.
    private func bindable(at point: CGPoint, excluding excluded: Set<String>) -> DesignElement? {
        editor.scene.elements.reversed().first { element in
            guard element.kind.isBindable, !element.locked, !excluded.contains(element.id) else { return false }
            let local = point.rotated(by: -CGFloat(element.angle), around: element.center)
            return element.rect.insetBy(dx: -10 / editor.zoom, dy: -10 / editor.zoom).contains(local)
        }
    }

    private func handle(at view: CGPoint) -> Handle? {
        guard let frame = selectionFrame() else { return nil }
        return handlePositions(frame).first { $0.1.distance(to: view) <= 8 }?.0
    }

    private func linearSelection() -> DesignElement? {
        let selected = editor.selectedElements
        guard selected.count == 1, let single = selected.first, single.kind.isLinear, !single.locked else { return nil }
        return single
    }

    private func pointIndex(at view: CGPoint, of element: DesignElement) -> Int? {
        element.worldPoints.map(editor.toView).enumerated().reversed().first { $0.element.distance(to: view) <= 8 }?.offset
    }

    /// The segment whose middle dot is at `view`, for adding a bend.
    private func midpointIndex(at view: CGPoint, of element: DesignElement) -> Int? {
        guard element.arrowStyle != .elbow else { return nil }
        let points = element.worldPoints.map(editor.toView)
        for i in 0..<max(0, points.count - 1) where points[i].distance(to: points[i + 1]) > 28 {
            let mid = CGPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2)
            if mid.distance(to: view) <= 7 { return i }
        }
        return nil
    }

    private func isInsideSelection(_ point: CGPoint) -> Bool {
        guard editor.selection.count > 1, let frame = selectionFrame() else { return false }
        return frame.rect.contains(point)
    }

    // MARK: Pointer

    override func mouseDown(with event: NSEvent) {
        if textView != nil {
            finishTextEditing()
            return
        }
        window?.makeFirstResponder(self)
        let view = viewPoint(event)
        let point = editor.toCanvas(view)
        lastPointer = view
        if editor.tool == .hand || isSpaceDown {
            drag = .pan(last: view)
            NSCursor.closedHand.set()
            return
        }
        if event.modifierFlags.contains(.command), let link = element(at: point)?.link {
            editor.onOpenLink?(link)
            return
        }
        if event.clickCount == 2 {
            doubleClick(at: point, view: view)
            return
        }
        switch editor.tool {
        case .selection: selectionDown(at: point, view: view, event: event)
        case .eraser:
            erasing = []
            erase(from: point, to: point)
            drag = .erase(last: point)
        case .text: textClick(at: point)
        case .image: editor.chooseImage()
        case .freedraw:
            let element = editor.newElement(.freedraw, at: point)
            editor.beginInteraction()
            editor.live { $0.elements.append(element) }
            drag = .freedraw(id: element.id)
        case .hand: break
        default:
            guard let kind = editor.tool.kind else { return }
            let start = editor.showsGrid ? editor.snap(point) : point
            var element = editor.newElement(kind, at: start)
            if kind == .arrow, let target = bindable(at: point, excluding: []) {
                element.startBinding = target.id
            }
            if kind.isLinear { element.setWorldPoints([start, start]) }
            editor.beginInteraction()
            editor.live { $0.elements.append(element) }
            drag = .create(id: element.id, start: start)
        }
    }

    private func selectionDown(at point: CGPoint, view: CGPoint, event: NSEvent) {
        let shift = event.modifierFlags.contains(.shift)
        if let line = linearSelection() {
            if let index = pointIndex(at: view, of: line) {
                editor.beginInteraction()
                drag = .point(id: line.id, index: index)
                return
            }
            if let segment = midpointIndex(at: view, of: line) {
                editor.beginInteraction()
                var points = line.worldPoints
                points.insert(CGPoint(x: (points[segment].x + points[segment + 1].x) / 2, y: (points[segment].y + points[segment + 1].y) / 2),
                              at: segment + 1)
                editor.live { scene in if let i = scene.index(of: line.id) { scene.elements[i].setWorldPoints(points) } }
                drag = .point(id: line.id, index: segment + 1)
                return
            }
        }
        if let handle = handle(at: view), let frame = selectionFrame() {
            editor.beginInteraction()
            let originals = editor.selectedElements
            if handle == .rotate {
                let center = frame.rect.center
                drag = .rotate(center: center, start: atan2(point.y - center.y, point.x - center.x), originals: originals)
            } else {
                drag = .resize(handle, originals: originals, frame: frame.rect)
            }
            return
        }
        if let hit = element(at: point) {
            let unit = editor.scene.expandingGroups([hit.id], inside: editor.editingGroup)
            if editor.editingGroup != nil, !hit.groupIds.contains(editor.editingGroup ?? "") { editor.editingGroup = nil }
            if shift {
                editor.selection = editor.selection.isSuperset(of: unit) ? editor.selection.subtracting(unit) : editor.selection.union(unit)
                if !editor.selection.contains(hit.id) { return }
            } else if !editor.selection.contains(hit.id) {
                editor.select([hit.id])
            }
            startMove(at: point, duplicating: event.modifierFlags.contains(.option))
            return
        }
        if isInsideSelection(point) {
            startMove(at: point, duplicating: event.modifierFlags.contains(.option))
            return
        }
        if !shift {
            editor.selection = []
            editor.editingGroup = nil
        }
        drag = .marquee(start: point, current: point, base: shift ? editor.selection : [])
    }

    private func startMove(at point: CGPoint, duplicating: Bool) {
        editor.beginInteraction()
        if duplicating {
            // ⌥-drag leaves the originals and moves copies.
            let copies = DesignEditor.cloned(editor.selectedElements)
            editor.live { $0.elements.append(contentsOf: copies) }
            editor.selection = Set(copies.map(\.id))
        }
        drag = .move(start: point, originals: editor.selectedElements.filter { !$0.locked })
    }

    override func mouseDragged(with event: NSEvent) {
        let view = viewPoint(event)
        var point = editor.toCanvas(view)
        lastPointer = view
        let shift = event.modifierFlags.contains(.shift), option = event.modifierFlags.contains(.option)
        switch drag {
        case .none:
            break
        case .pan(let last):
            editor.pan(by: CGSize(width: view.x - last.x, height: view.y - last.y))
            drag = .pan(last: view)
        case .marquee(let start, _, let base):
            drag = .marquee(start: start, current: point, base: base)
            let rect = CGRect(corners: start, point)
            let inside = editor.scene.elements.filter { !$0.locked && rect.contains(DesignGeometry.bounds($0)) }.map(\.id)
            editor.editingGroup = nil
            editor.selection = base.union(editor.scene.expandingGroups(Set(inside)))
            needsDisplay = true
        case .move(let start, let originals):
            var delta = CGSize(width: point.x - start.x, height: point.y - start.y)
            if shift { if abs(delta.width) > abs(delta.height) { delta.height = 0 } else { delta.width = 0 } }
            if editor.showsGrid, let bounds = DesignGeometry.bounds(of: originals) {
                let snapped = editor.snap(CGPoint(x: bounds.minX + delta.width, y: bounds.minY + delta.height))
                delta = CGSize(width: snapped.x - bounds.minX, height: snapped.y - bounds.minY)
            }
            let ids = Set(originals.map(\.id))
            editor.live { scene in
                for original in originals {
                    guard let i = scene.index(of: original.id) else { continue }
                    var moved = original
                    moved.move(by: delta)
                    scene.elements[i] = moved
                }
                DesignEditor.loosenArrows(in: &scene, moving: ids)
            }
        case .resize(let handle, let originals, let frame):
            if editor.showsGrid { point = editor.snap(point) }
            resize(handle, originals: originals, frame: frame, to: point, keepAspect: shift, fromCenter: option)
        case .rotate(let center, let start, let originals):
            var delta = atan2(point.y - center.y, point.x - center.x) - start
            if shift, originals.count == 1, let original = originals.first {
                let step = CGFloat.pi / 12
                delta = ((CGFloat(original.angle) + delta) / step).rounded() * step - CGFloat(original.angle)
            } else if shift {
                delta = (delta / (.pi / 12)).rounded() * (.pi / 12)
            }
            rotate(originals, around: center, by: delta)
        case .create(let id, let start):
            if editor.showsGrid { point = editor.snap(point) }
            create(id: id, from: start, to: point, shift: shift, option: option)
        case .point(let id, let index):
            if editor.showsGrid { point = editor.snap(point) }
            movePoint(id: id, index: index, to: point, shift: shift)
        case .freedraw(let id):
            editor.live { scene in
                guard let i = scene.index(of: id) else { return }
                var points = scene.elements[i].worldPoints
                if let last = points.last, last.distance(to: point) < 1.5 / editor.zoom { return }
                points.append(point)
                scene.elements[i].setWorldPoints(points)
            }
        case .erase(let last):
            erase(from: last, to: point)
            drag = .erase(last: point)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let finished = drag
        drag = .none
        let hadTarget = bindTarget
        bindTarget = nil
        switch finished {
        case .none:
            break
        case .pan:
            updateCursor(at: viewPoint(event))
        case .marquee:
            needsDisplay = true
        case .move, .resize, .rotate, .point:
            editor.endInteraction()
        case .create(let id, let start):
            finishCreating(id: id, start: start, target: hadTarget)
        case .freedraw(let id):
            editor.endInteraction()
            if editor.isToolLocked == false && editor.tool != .freedraw { editor.selection = [id] }
        case .erase:
            let erased = erasing
            erasing = []
            if !erased.isEmpty { editor.update { scene in scene.elements.removeAll { erased.contains($0.id) } } }
            needsDisplay = true
        }
    }

    private func finishCreating(id: String, start: CGPoint, target: String?) {
        guard let element = editor.scene.element(id) else {
            editor.endInteraction()
            return
        }
        if element.kind.isLinear {
            let points = element.worldPoints
            if points.count < 2 || points[0].distance(to: points[points.count - 1]) < 4 / editor.zoom && target == nil {
                // A click without a drag draws nothing.
                editor.cancelInteraction()
                return
            }
        } else if element.width < 4 / editor.zoom && element.height < 4 / editor.zoom {
            // A click places a shape of the usual size.
            let size: CGSize = switch element.kind {
            case .ellipse: CGSize(width: 120, height: 80)
            case .diamond: CGSize(width: 140, height: 100)
            case .cylinder: CGSize(width: 100, height: 120)
            default: CGSize(width: 160, height: 80)
            }
            editor.live { scene in
                guard let i = scene.index(of: id) else { return }
                scene.elements[i].rect = CGRect(x: start.x - size.width / 2, y: start.y - size.height / 2, width: size.width, height: size.height)
            }
        }
        editor.endInteraction()
        editor.selection = [id]
        if !editor.isToolLocked { editor.tool = .selection }
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        if textView != nil { finishTextEditing() }
        window?.makeFirstResponder(self)
        let point = editor.toCanvas(viewPoint(event))
        lastPointer = viewPoint(event)
        if editor.tool != .selection { editor.tool = .selection }
        if let hit = element(at: point), !editor.selection.contains(hit.id) {
            editor.select([hit.id])
        } else if element(at: point) == nil, !isInsideSelection(point) {
            editor.selection = []
        }
        NSMenu.popUpContextMenu(contextMenu(), with: event, for: self)
    }

    override func otherMouseDown(with event: NSEvent) {
        drag = .pan(last: viewPoint(event))
        NSCursor.closedHand.set()
    }

    override func otherMouseDragged(with event: NSEvent) {
        mouseDragged(with: event)
    }

    override func otherMouseUp(with event: NSEvent) {
        drag = .none
        updateCursor(at: viewPoint(event))
    }

    override func scrollWheel(with event: NSEvent) {
        let view = viewPoint(event)
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
            editor.setZoom(editor.zoom * exp(delta * 0.01), anchor: view)
            return
        }
        var dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if !event.hasPreciseScrollingDeltas {
            dx *= 10
            dy *= 10
            if event.modifierFlags.contains(.shift) && dx == 0 { swap(&dx, &dy) }
        }
        editor.pan(by: CGSize(width: dx, height: dy))
    }

    override func magnify(with event: NSEvent) {
        editor.setZoom(editor.zoom * (1 + event.magnification), anchor: viewPoint(event))
    }

    override func smartMagnify(with event: NSEvent) {
        if editor.zoom != 1 { editor.setZoom(1, anchor: viewPoint(event)) } else { editor.setZoom(2, anchor: viewPoint(event)) }
    }

    override func mouseMoved(with event: NSEvent) {
        lastPointer = viewPoint(event)
        updateCursor(at: viewPoint(event))
    }

    override func cursorUpdate(with event: NSEvent) {
        updateCursor(at: viewPoint(event))
    }

    private func updateCursor(at view: CGPoint) {
        if editor.tool == .hand || isSpaceDown {
            NSCursor.openHand.set()
            return
        }
        switch editor.tool {
        case .selection:
            if let line = linearSelection(), pointIndex(at: view, of: line) != nil || midpointIndex(at: view, of: line) != nil {
                NSCursor.pointingHand.set()
            } else if let handle = handle(at: view) {
                resizeCursor(handle).set()
            } else {
                NSCursor.arrow.set()
            }
        case .text: NSCursor.iBeam.set()
        case .image: NSCursor.arrow.set()
        default: NSCursor.crosshair.set()
        }
    }

    private func resizeCursor(_ handle: Handle) -> NSCursor {
        guard #available(macOS 15, *) else { return .crosshair }
        switch handle {
        case .n: return .frameResize(position: .top, directions: .all)
        case .s: return .frameResize(position: .bottom, directions: .all)
        case .e: return .frameResize(position: .right, directions: .all)
        case .w: return .frameResize(position: .left, directions: .all)
        case .nw: return .frameResize(position: .topLeft, directions: .all)
        case .ne: return .frameResize(position: .topRight, directions: .all)
        case .sw: return .frameResize(position: .bottomLeft, directions: .all)
        case .se: return .frameResize(position: .bottomRight, directions: .all)
        case .rotate: return .pointingHand
        }
    }

    // MARK: Changing shapes

    private func create(id: String, from start: CGPoint, to point: CGPoint, shift: Bool, option: Bool) {
        // Looked up before the change: the scene can't be read while it's being changed.
        var target: DesignElement?
        if let arrow = editor.scene.element(id), arrow.kind == .arrow {
            target = bindable(at: point, excluding: Set([arrow.id] + [arrow.startBinding].compactMap { $0 }))
            bindTarget = target?.id
        }
        editor.live { scene in
            guard let i = scene.index(of: id) else { return }
            var element = scene.elements[i]
            if element.kind.isLinear {
                var end = point
                if shift { end = Self.constrainAngle(from: start, to: point) }
                element.setWorldPoints([start, end])
                if element.kind == .arrow { element.endBinding = target?.id }
            } else {
                var dx = point.x - start.x, dy = point.y - start.y
                if shift {
                    let side = max(abs(dx), abs(dy))
                    dx = dx < 0 ? -side : side
                    dy = dy < 0 ? -side : side
                }
                element.rect = option
                    ? CGRect(x: start.x - abs(dx), y: start.y - abs(dy), width: abs(dx) * 2, height: abs(dy) * 2)
                    : CGRect(corners: start, CGPoint(x: start.x + dx, y: start.y + dy))
            }
            scene.elements[i] = element
        }
    }

    private static func constrainAngle(from start: CGPoint, to point: CGPoint) -> CGPoint {
        let step = CGFloat.pi / 12
        let angle = (atan2(point.y - start.y, point.x - start.x) / step).rounded() * step
        let length = start.distance(to: point)
        return CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
    }

    private func movePoint(id: String, index: Int, to point: CGPoint, shift: Bool) {
        var bound: DesignElement?
        if let line = editor.scene.element(id), line.kind == .arrow, index == 0 || index == line.points.count - 1 {
            let other = index == 0 ? line.endBinding : line.startBinding
            bound = bindable(at: point, excluding: Set([line.id] + [other].compactMap { $0 }))
            bindTarget = bound?.id
        }
        editor.live { scene in
            guard let i = scene.index(of: id) else { return }
            var element = scene.elements[i]
            var points = element.worldPoints
            guard points.indices.contains(index) else { return }
            var target = point
            if shift, points.count > 1 {
                let neighbor = index == 0 ? points[1] : points[index - 1]
                target = Self.constrainAngle(from: neighbor, to: point)
            }
            points[index] = target
            element.setWorldPoints(points)
            if element.kind == .arrow && (index == 0 || index == points.count - 1) {
                if index == 0 { element.startBinding = bound?.id } else { element.endBinding = bound?.id }
            }
            scene.elements[i] = element
        }
    }

    private func resize(_ handle: Handle, originals: [DesignElement], frame: CGRect, to point: CGPoint, keepAspect shift: Bool, fromCenter: Bool) {
        let sides = handle.sides
        if originals.count == 1, let original = originals.first, !original.kind.isPath {
            let angle = CGFloat(original.angle), center = original.center
            let local = point.rotated(by: -angle, around: center) - center
            let w = CGFloat(max(original.width, 0.01)), h = CGFloat(max(original.height, 0.01))
            var minX: CGFloat = -w / 2, maxX: CGFloat = w / 2, minY: CGFloat = -h / 2, maxY: CGFloat = h / 2
            if sides.x == 1 { maxX = local.x; if fromCenter { minX = -local.x } }
            if sides.x == -1 { minX = local.x; if fromCenter { maxX = -local.x } }
            if sides.y == 1 { maxY = local.y; if fromCenter { minY = -local.y } }
            if sides.y == -1 { minY = local.y; if fromCenter { maxY = -local.y } }
            // Pictures and text keep their shape; ⇧ keeps it for the rest and frees it for pictures.
            let keepsAspect = original.kind == .text || (original.kind == .image ? !shift : shift)
            if keepsAspect {
                let scale: CGFloat = if handle.isCorner {
                    max(abs(maxX - minX) / w, abs(maxY - minY) / h)
                } else if sides.x != 0 {
                    abs(maxX - minX) / w
                } else {
                    abs(maxY - minY) / h
                }
                let newW = w * scale, newH = h * scale
                func place(_ side: Int, _ low: inout CGFloat, _ high: inout CGFloat, _ size: CGFloat) {
                    if fromCenter || side == 0 {
                        let mid = side == 0 ? 0 : (low + high) / 2
                        low = mid - size / 2
                        high = mid + size / 2
                    } else if side == 1 {
                        high = low + size * (high >= low ? 1 : -1)
                    } else {
                        low = high - size * (high >= low ? 1 : -1)
                    }
                }
                place(sides.x, &minX, &maxX, newW)
                place(sides.y, &minY, &maxY, newH)
            }
            let rect = CGRect(corners: CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: maxY))
            let newCenter = center + rect.center.rotated(by: angle)
            var element = original
            element.rect = CGRect(x: newCenter.x - max(rect.width, 1) / 2, y: newCenter.y - max(rect.height, 1) / 2,
                                  width: max(rect.width, 1), height: max(rect.height, 1))
            if element.kind == .text {
                element.fontSize = max(4, original.fontSize * Double(element.height / h))
                let size = DesignText.size(element.text, family: element.fontFamily, fontSize: element.fontSize)
                element.width = size.width
                element.height = size.height
            }
            editor.live { scene in if let i = scene.index(of: element.id) { scene.elements[i] = element } }
            return
        }

        // Several elements, or a drawing: scale them inside the box around them.
        var minX = frame.minX, maxX = frame.maxX, minY = frame.minY, maxY = frame.maxY
        if sides.x == 1 { maxX = max(point.x, minX + 2); if fromCenter { minX = frame.midX - (maxX - frame.midX) } }
        if sides.x == -1 { minX = min(point.x, maxX - 2); if fromCenter { maxX = frame.midX + (frame.midX - minX) } }
        if sides.y == 1 { maxY = max(point.y, minY + 2); if fromCenter { minY = frame.midY - (maxY - frame.midY) } }
        if sides.y == -1 { minY = min(point.y, maxY - 2); if fromCenter { maxY = frame.midY + (frame.midY - minY) } }
        var sx = frame.width > 0.01 ? (maxX - minX) / frame.width : 1
        var sy = frame.height > 0.01 ? (maxY - minY) / frame.height : 1
        let uniform = handle.isCorner && (!shift || originals.contains { $0.kind == .text }) || originals.contains { $0.kind == .text }
        if uniform {
            let scale = handle.isCorner ? max(sx, sy) : (sides.x != 0 ? sx : sy)
            sx = scale
            sy = scale
            let newW = frame.width * scale, newH = frame.height * scale
            if fromCenter { minX = frame.midX - newW / 2; minY = frame.midY - newH / 2 } else {
                minX = sides.x == -1 ? frame.maxX - newW : (sides.x == 0 ? frame.midX - newW / 2 : frame.minX)
                minY = sides.y == -1 ? frame.maxY - newH : (sides.y == 0 ? frame.midY - newH / 2 : frame.minY)
            }
        }
        func map(_ p: CGPoint) -> CGPoint {
            CGPoint(x: minX + (p.x - frame.minX) * sx, y: minY + (p.y - frame.minY) * sy)
        }
        editor.live { scene in
            for original in originals {
                guard let i = scene.index(of: original.id) else { continue }
                var element = original
                if element.kind.isPath {
                    element.setWorldPoints(original.worldPoints.map(map))
                } else {
                    let center = map(original.center)
                    element.width = max(1, original.width * sx)
                    element.height = max(1, original.height * sy)
                    element.x = center.x - element.width / 2
                    element.y = center.y - element.height / 2
                    if element.kind == .text || element.hasLabel { element.fontSize = max(4, original.fontSize * Double(min(sx, sy))) }
                    if element.kind == .text {
                        let size = DesignText.size(element.text, family: element.fontFamily, fontSize: element.fontSize)
                        element.width = size.width
                        element.height = size.height
                        element.x = center.x - size.width / 2
                        element.y = center.y - size.height / 2
                    }
                }
                scene.elements[i] = element
            }
        }
    }

    private func rotate(_ originals: [DesignElement], around center: CGPoint, by delta: CGFloat) {
        editor.live { scene in
            for original in originals {
                guard let i = scene.index(of: original.id) else { continue }
                var element = original
                if element.kind.isPath {
                    element.setWorldPoints(original.worldPoints.map { $0.rotated(by: delta, around: center) })
                } else {
                    let newCenter = original.center.rotated(by: delta, around: center)
                    element.x = newCenter.x - element.width / 2
                    element.y = newCenter.y - element.height / 2
                    var angle = (CGFloat(original.angle) + delta).truncatingRemainder(dividingBy: .pi * 2)
                    if angle < 0 { angle += .pi * 2 }
                    element.angle = abs(angle) < 0.0001 || abs(angle - .pi * 2) < 0.0001 ? 0 : Double(angle)
                }
                scene.elements[i] = element
            }
        }
    }

    private func erase(from a: CGPoint, to b: CGPoint) {
        let steps = max(1, Int(a.distance(to: b) / (4 / editor.zoom)))
        var hits: Set<String> = []
        for step in 0...steps {
            let point = a + (b - a) * (CGFloat(step) / CGFloat(steps))
            for element in editor.scene.elements where !element.locked && DesignGeometry.hits(element, at: point, tolerance: 4 / editor.zoom) {
                hits.insert(element.id)
            }
        }
        let grown = editor.scene.expandingGroups(hits)
        if !grown.isSubset(of: erasing) {
            erasing.formUnion(grown)
            needsDisplay = true
        }
    }

    // MARK: Double-click and text

    private func doubleClick(at point: CGPoint, view: CGPoint) {
        if let line = linearSelection(), let index = pointIndex(at: view, of: line), index > 0, index < line.points.count - 1 {
            // Double-clicking a bend takes it out.
            editor.update { scene in
                guard let i = scene.index(of: line.id) else { return }
                var points = scene.elements[i].worldPoints
                points.remove(at: index)
                scene.elements[i].setWorldPoints(points)
            }
            return
        }
        guard editor.tool == .selection || editor.tool == .text else { return }
        if let hit = element(at: point) {
            // In a group, the first double-click picks the member; the next edits it.
            if let group = innermostGroup(of: hit), editor.editingGroup != group, !(editor.selection == [hit.id]) {
                editor.editingGroup = group
                editor.select([hit.id])
                return
            }
            if hit.kind == .text || hit.kind.holdsLabel {
                beginTextEditing(hit.id)
            }
            return
        }
        createText(at: point)
    }

    /// The group to enter next: the outermost one the element is in below the group entered now.
    private func innermostGroup(of element: DesignElement) -> String? {
        guard !element.groupIds.isEmpty else { return nil }
        if let current = editor.editingGroup, let index = element.groupIds.firstIndex(of: current) {
            return index > 0 ? element.groupIds[index - 1] : nil
        }
        return element.outermostGroup
    }

    private func textClick(at point: CGPoint) {
        if let hit = element(at: point), hit.kind == .text || hit.kind.holdsLabel {
            beginTextEditing(hit.id)
            return
        }
        createText(at: point)
    }

    private func createText(at point: CGPoint) {
        var element = editor.newElement(.text, at: editor.showsGrid ? editor.snap(point) : point)
        element.textAlign = element.textAlign == .center ? .left : element.textAlign
        element.text = ""
        DesignEditor.fitText(&element)
        element.y -= element.height / 2
        editor.beginInteraction()
        editor.live { $0.elements.append(element) }
        beginTextEditing(element.id, startedInteraction: true)
    }

    /// Types into a text element or a shape's label in place.
    func beginTextEditing(_ id: String, startedInteraction: Bool = false) {
        guard textView == nil, let element = editor.scene.element(id) else { return }
        if !startedInteraction { editor.beginInteraction() }
        editor.tool = .selection
        editor.selection = [id]
        editor.editingTextID = id
        let field = DesignTextView(frame: .zero)
        field.delegate = self
        field.isRichText = false
        field.importsGraphics = false
        field.allowsUndo = true
        field.drawsBackground = false
        field.isVerticallyResizable = false
        field.isHorizontallyResizable = false
        field.textContainerInset = .zero
        field.textContainer?.lineFragmentPadding = 0
        field.textContainer?.widthTracksTextView = false
        field.isAutomaticQuoteSubstitutionEnabled = false
        field.isAutomaticDashSubstitutionEnabled = false
        field.onFinish = { [weak self] in self?.finishTextEditing() }
        field.string = element.text
        textView = field
        addSubview(field)
        layoutTextView()
        window?.makeFirstResponder(field)
        field.setSelectedRange(NSRange(location: (field.string as NSString).length, length: 0))
        needsDisplay = true
    }

    func textDidChange(_ notification: Notification) {
        guard let field = textView, let id = editor.editingTextID else { return }
        let text = field.string
        editor.live { scene in
            guard let i = scene.index(of: id) else { return }
            scene.elements[i].text = text
            DesignEditor.fitText(&scene.elements[i])
        }
    }

    func textDidEndEditing(_ notification: Notification) {
        finishTextEditing()
    }

    func finishTextEditing() {
        guard let field = textView, !isFinishingText else { return }
        isFinishingText = true
        defer { isFinishingText = false }
        let id = editor.editingTextID
        textView = nil
        field.delegate = nil
        field.removeFromSuperview()
        editor.editingTextID = nil
        if let id {
            editor.live { scene in
                guard let i = scene.index(of: id) else { return }
                scene.elements[i].text = field.string.trimmingCharacters(in: .newlines)
                if scene.elements[i].kind == .text && scene.elements[i].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    scene.elements.remove(at: i)
                } else {
                    DesignEditor.fitText(&scene.elements[i])
                }
            }
        }
        editor.endInteraction()
        if window?.firstResponder == nil || window?.firstResponder === window { window?.makeFirstResponder(self) }
        needsDisplay = true
    }

    /// Puts the typing field over the text it edits, at the canvas's zoom.
    private func layoutTextView() {
        guard let field = textView, let id = editor.editingTextID, let element = editor.scene.element(id) else { return }
        let zoom = editor.zoom
        let font = DesignText.font(element.fontFamily, size: element.fontSize * Double(zoom))
        let lineHeight = DesignText.lineHeight(element.fontSize) * zoom
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = switch element.textAlign {
        case .left: .left
        case .center: .center
        case .right: .right
        }
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.lineBreakMode = element.kind == .text ? .byClipping : .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: DesignColor.stroke(element.strokeColor), .paragraphStyle: paragraph,
            .baselineOffset: max(0, (lineHeight - (font.ascender - font.descender)) / 2),
        ]
        field.typingAttributes = attributes
        if let storage = field.textStorage, storage.length > 0 {
            storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        }
        field.insertionPointColor = .controlAccentColor
        var frame: CGRect
        if element.kind == .text {
            let origin = editor.toView(CGPoint(x: element.x, y: element.y))
            frame = CGRect(x: origin.x, y: origin.y, width: max(element.width * zoom, 8) + 2, height: max(element.height * zoom, lineHeight))
        } else {
            let width = DesignText.labelWidth(for: element) * zoom
            let size = DesignText.size(element.text, family: element.fontFamily, fontSize: element.fontSize, maxWidth: DesignText.labelWidth(for: element))
            let center = editor.toView(element.kind.isLinear ? DesignGeometry.midpoint(of: DesignGeometry.pathPoints(element)) : element.center)
            let height = max(size.height * zoom, lineHeight)
            frame = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
            field.backgroundColor = element.kind.isLinear ? .windowBackgroundColor : .clear
            field.drawsBackground = element.kind.isLinear
        }
        field.textContainer?.containerSize = CGSize(width: frame.width, height: .greatestFiniteMagnitude)
        if field.frame != frame { field.frame = frame }
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) {
            super.keyDown(with: event)
            return
        }
        let shift = flags.contains(.shift)
        switch event.keyCode {
        case 51, 117:
            editor.deleteSelection()
            return
        case 53:
            if case .none = drag {} else {
                editor.cancelInteraction()
                drag = .none
                erasing = []
                bindTarget = nil
                needsDisplay = true
                return
            }
            if editor.editingGroup != nil {
                editor.editingGroup = nil
                editor.select(editor.selection)
            } else if !editor.selection.isEmpty {
                editor.selection = []
            } else {
                editor.tool = .selection
            }
            return
        case 36, 76:
            if editor.selection.count == 1, let element = editor.selectedElements.first, element.kind == .text || element.kind.holdsLabel {
                beginTextEditing(element.id)
            }
            return
        case 123, 124, 125, 126:
            let step: CGFloat = shift ? (editor.showsGrid ? DesignEditor.gridSize : 10) : 1
            let delta: CGSize = switch event.keyCode {
            case 123: CGSize(width: -step, height: 0)
            case 124: CGSize(width: step, height: 0)
            case 125: CGSize(width: 0, height: step)
            default: CGSize(width: 0, height: -step)
            }
            editor.nudge(delta)
            return
        case 49:
            if !isSpaceDown {
                isSpaceDown = true
                NSCursor.openHand.set()
            }
            return
        case 18 where shift:
            editor.zoomToFit()
            return
        case 19 where shift:
            editor.zoomToFit(selectionOnly: true)
            return
        default:
            break
        }
        guard let character = event.charactersIgnoringModifiers?.lowercased().first else { return }
        if shift && character == "h" { editor.flip(horizontally: true); return }
        if shift && character == "v" { editor.flip(horizontally: false); return }
        if character == "q" {
            editor.isToolLocked.toggle()
            return
        }
        if let tool = DesignTool.shown.first(where: { $0.keys.contains(character) }) {
            if tool == .image { editor.chooseImage() } else { editor.tool = tool }
            if let lastPointer { updateCursor(at: lastPointer) }
            return
        }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            isSpaceDown = false
            if let lastPointer { updateCursor(at: lastPointer) }
            return
        }
        super.keyUp(with: event)
    }

    /// Shortcuts the menus also use elsewhere (⌘[ and ⌘] move work items between lanes), taken here
    /// first while the canvas has the keyboard.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command), !flags.contains(.control) else { return super.performKeyEquivalent(with: event) }
        let shift = flags.contains(.shift), option = flags.contains(.option)
        switch event.keyCode {
        case 6 where !option:
            if shift { editor.redo() } else { editor.undo() }
            return true
        case 33 where !option:
            editor.move(shift ? .back : .backward)
            return true
        case 30 where !option:
            editor.move(shift ? .front : .forward)
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }

    // MARK: Edit menu

    @objc func undo(_ sender: Any?) { editor.undo() }
    @objc func redo(_ sender: Any?) { editor.redo() }
    @objc func copy(_ sender: Any?) { editor.copySelection() }
    @objc func cut(_ sender: Any?) { editor.cutSelection() }
    @objc func delete(_ sender: Any?) { editor.deleteSelection() }
    @objc override func selectAll(_ sender: Any?) { editor.selectAll() }
    @objc func duplicate(_ sender: Any?) { editor.duplicateSelection() }

    @objc func paste(_ sender: Any?) {
        let point = lastPointer.flatMap { bounds.contains($0) ? editor.toCanvas($0) : nil }
        editor.paste(at: point)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): return editor.canUndo
        case #selector(redo(_:)): return editor.canRedo
        case #selector(copy(_:)), #selector(cut(_:)), #selector(delete(_:)), #selector(duplicate(_:)): return !editor.selection.isEmpty
        case #selector(paste(_:)): return editor.canPaste
        case #selector(selectAll(_:)): return !editor.scene.elements.isEmpty
        default: return true
        }
    }

    // MARK: Right-click menu

    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        let hasSelection = !editor.selection.isEmpty
        func add(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command, enabled: Bool = true, _ action: @escaping () -> Void) {
            let item = MenuAction.item(title, action)
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = modifiers
            item.isEnabled = enabled
            menu.addItem(item)
        }
        menu.autoenablesItems = false
        if hasSelection {
            add("Cut", key: "x") { [editor] in editor.cutSelection() }
            add("Copy", key: "c") { [editor] in editor.copySelection() }
        }
        add("Paste", key: "v", enabled: editor.canPaste) { [weak self] in self?.paste(nil) }
        if hasSelection {
            add("Duplicate", key: "d") { [editor] in editor.duplicateSelection() }
            add("Delete") { [editor] in editor.deleteSelection() }
            menu.addItem(.separator())
            if editor.canGroup { add("Group", key: "g") { [editor] in editor.group() } }
            if editor.canUngroup { add("Ungroup", key: "g", modifiers: [.command, .shift]) { [editor] in editor.ungroup() } }
            add("Bring to Front", key: "]", modifiers: [.command, .shift]) { [editor] in editor.move(.front) }
            add("Bring Forward", key: "]") { [editor] in editor.move(.forward) }
            add("Send Backward", key: "[") { [editor] in editor.move(.backward) }
            add("Send to Back", key: "[", modifiers: [.command, .shift]) { [editor] in editor.move(.back) }
            menu.addItem(.separator())
            add("Flip Horizontal") { [editor] in editor.flip(horizontally: true) }
            add("Flip Vertical") { [editor] in editor.flip(horizontally: false) }
            add("Lock", key: "l", modifiers: [.command, .shift]) { [editor] in editor.lockSelection() }
            menu.addItem(.separator())
            add("Add to Library") { [editor] in DesignLibrary.addToLibrary(editor.selectedElements, files: editor.scene.files) }
            add("Copy as PNG", key: "c", modifiers: [.command, .option, .shift]) { [editor] in DesignExport.copyPNG(editor) }
        } else {
            add("Select All", key: "a", enabled: !editor.scene.elements.isEmpty) { [editor] in editor.selectAll() }
            menu.addItem(.separator())
            add(editor.showsGrid ? "Hide Grid" : "Show Grid", key: "'") { [editor] in editor.showsGrid.toggle() }
            add("Zoom to Fit", key: "1", modifiers: [.command, .shift]) { [editor] in editor.zoomToFit() }
            if editor.hasLocked {
                add("Unlock All") { [editor] in editor.unlockAll() }
            }
        }
        return menu
    }

    // MARK: Dropping pictures

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        NSImage.canInit(with: sender.draggingPasteboard) ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let image = NSImage(pasteboard: sender.draggingPasteboard) else { return false }
        editor.insertImage(image, at: editor.toCanvas(convert(sender.draggingLocation, from: nil)))
        return true
    }
}

/// The field for typing text on the canvas. Escape and ⌘Return finish.
final class DesignTextView: NSTextView {
    var onFinish: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onFinish?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36, event.modifierFlags.contains(.command) {
            onFinish?()
            return
        }
        super.keyDown(with: event)
    }
}
