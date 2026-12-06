import AppKit
import Observation
import UniformTypeIdentifiers

enum DesignTool: String, CaseIterable, Identifiable {
    case hand, selection, rectangle, diamond, ellipse, cylinder, arrow, line, freedraw, text, image, eraser

    var id: Self { self }

    var title: String {
        switch self {
        case .hand: "Hand"
        case .selection: "Select"
        case .rectangle: "Rectangle"
        case .diamond: "Diamond"
        case .ellipse: "Ellipse"
        case .cylinder: "Database"
        case .arrow: "Arrow"
        case .line: "Line"
        case .freedraw: "Draw"
        case .text: "Text"
        case .image: "Insert Image"
        case .eraser: "Eraser"
        }
    }

    var symbol: String {
        switch self {
        case .hand: "hand.raised"
        case .selection: "cursorarrow"
        case .rectangle: "rectangle"
        case .diamond: "diamond"
        case .ellipse: "circle"
        case .cylinder: "cylinder"
        case .arrow: "arrow.right"
        case .line: "line.diagonal"
        case .freedraw: "pencil"
        case .text: "textformat"
        case .image: "photo"
        case .eraser: "eraser"
        }
    }

    /// The keys that pick the tool on the canvas: a letter and, for most, a number.
    var keys: [Character] {
        switch self {
        case .hand: ["h"]
        case .selection: ["v", "1"]
        case .rectangle: ["r", "2"]
        case .diamond: ["d", "3"]
        case .ellipse: ["o", "4"]
        case .arrow: ["a", "5"]
        case .line: ["l", "6"]
        case .freedraw: ["p", "7"]
        case .text: ["t", "8"]
        case .image: ["9"]
        case .eraser: ["e", "0"]
        case .cylinder: ["c"]
        }
    }

    var help: String {
        let keys = keys.map { String($0).uppercased() }.joined(separator: " or ")
        return "\(title) — \(keys)"
    }

    var kind: DesignElement.Kind? {
        switch self {
        case .rectangle: .rectangle
        case .diamond: .diamond
        case .ellipse: .ellipse
        case .cylinder: .cylinder
        case .arrow: .arrow
        case .line: .line
        case .freedraw: .freedraw
        case .text: .text
        default: nil
        }
    }

    /// What to do next, under the toolbar.
    var hint: String? {
        switch self {
        case .hand: "Drag to move around. Scroll to pan, pinch or ⌘-scroll to zoom."
        case .selection: nil
        case .rectangle, .diamond, .ellipse, .cylinder: "Drag to draw. Hold ⇧ for even sides, ⌥ to draw from the middle."
        case .arrow: "Drag from one shape to another to connect them. ⇧ keeps the angle to 15° steps."
        case .line: "Drag to draw a line. ⇧ keeps the angle to 15° steps."
        case .freedraw: "Drag to draw."
        case .text: "Click to type. Click a shape to label it."
        case .image: nil
        case .eraser: "Drag over what to erase."
        }
    }

    static let shown: [DesignTool] = [.hand, .selection, .rectangle, .diamond, .ellipse, .cylinder, .arrow, .line, .freedraw, .text, .image, .eraser]
}

enum DesignAlignment: CaseIterable {
    case left, centerX, right, top, centerY, bottom

    var title: String {
        switch self {
        case .left: "Align Left"
        case .centerX: "Align Centers Horizontally"
        case .right: "Align Right"
        case .top: "Align Top"
        case .centerY: "Align Centers Vertically"
        case .bottom: "Align Bottom"
        }
    }

    var symbol: String {
        switch self {
        case .left: "align.horizontal.left"
        case .centerX: "align.horizontal.center"
        case .right: "align.horizontal.right"
        case .top: "align.vertical.top"
        case .centerY: "align.vertical.center"
        case .bottom: "align.vertical.bottom"
        }
    }
}

/// One open design: its scene, the view onto it, the tool, the selection, and undo. The canvas
/// draws and handles the pointer; the toolbar and style panel read and change this.
@Observable
final class DesignEditor {
    @ObservationIgnored private(set) var scene: DesignScene
    /// Goes up after every change the panels show; drags only bump it when they end.
    private(set) var revision = 0
    var tool: DesignTool = .selection {
        didSet {
            guard tool != oldValue else { return }
            if tool != .selection && tool != .hand { selection = [] }
            requestRedraw()
        }
    }
    /// Keeps the tool after drawing instead of going back to Select.
    var isToolLocked = false
    var selection: Set<String> = [] {
        didSet { if selection != oldValue { requestRedraw() } }
    }
    /// A group double-clicked into: clicks pick its members.
    @ObservationIgnored var editingGroup: String?
    /// The look of new elements; the style panel shows the selection's instead when there is one.
    var style: DesignStyle {
        didSet { Self.saveStyle(style) }
    }
    private(set) var zoom: CGFloat = 1
    /// The canvas point at the view's top-left.
    @ObservationIgnored private(set) var offset: CGPoint = .zero
    var showsGrid: Bool {
        didSet {
            Launch.defaults.set(showsGrid, forKey: Self.gridKey)
            requestRedraw()
        }
    }
    /// The element whose text is being typed.
    var editingTextID: String?
    @ObservationIgnored var viewSize: CGSize = .zero
    @ObservationIgnored let images = DesignImages()

    /// Called with the scene after each finished change, to save it.
    @ObservationIgnored var onCommit: ((DesignScene) -> Void)?
    @ObservationIgnored var onRedraw: (() -> Void)?
    /// Opens a link from the canvas (⌘-click).
    @ObservationIgnored var onOpenLink: ((String) -> Void)?

    @ObservationIgnored private var undoStack: [DesignScene] = []
    @ObservationIgnored private var redoStack: [DesignScene] = []
    @ObservationIgnored private var interactionStart: DesignScene?
    @ObservationIgnored private var lastCoalescing: (key: String, time: Date)?
    @ObservationIgnored private var hasPlacedViewport = false
    let designID: String

    static let gridSize: CGFloat = 20
    private static let styleKey = SettingKey.designStyle
    private static let gridKey = SettingKey.designShowsGrid
    private static let pasteboardType = NSPasteboard.PasteboardType("app.openboard.design.elements")
    /// Where each design was last looked at, while the app runs.
    private static var viewports: [String: (zoom: CGFloat, offset: CGPoint)] = [:]

    init(designID: String, scene: DesignScene) {
        self.designID = designID
        self.scene = scene
        style = Self.savedStyle()
        showsGrid = Launch.defaults.bool(forKey: Self.gridKey)
        images.update(scene.files)
        if let viewport = Self.viewports[designID] {
            zoom = viewport.zoom
            offset = viewport.offset
            hasPlacedViewport = true
        }
    }

    // MARK: Changes

    var canUndo: Bool {
        _ = revision
        return !undoStack.isEmpty
    }

    var canRedo: Bool {
        _ = revision
        return !redoStack.isEmpty
    }

    /// Takes a scene saved elsewhere (an import), dropping undo.
    func replaceScene(_ newScene: DesignScene) {
        guard newScene != scene else { return }
        scene = newScene
        images.update(scene.files)
        undoStack = []
        redoStack = []
        selection = selection.filter { id in scene.elements.contains { $0.id == id } }
        revision += 1
        requestRedraw()
    }

    /// One change that undo takes back whole. Changes with the same `coalescing` key less than a second
    /// apart (a color well or slider being dragged) undo together.
    func update(coalescing key: String? = nil, _ change: (inout DesignScene) -> Void) {
        let before = scene
        change(&scene)
        scene.updateBindings()
        let now = Date()
        if let key, key == lastCoalescing?.key, now.timeIntervalSince(lastCoalescing?.time ?? .distantPast) < 1, !undoStack.isEmpty {
            lastCoalescing = (key, now)
            if scene != before {
                redoStack = []
                committed()
            }
            return
        }
        lastCoalescing = key.map { ($0, now) }
        finish(from: before)
    }

    /// Starts a drag: changes until `endInteraction` undo as one.
    func beginInteraction() {
        if interactionStart == nil { interactionStart = scene }
    }

    /// A change in the middle of a drag.
    func live(_ change: (inout DesignScene) -> Void) {
        change(&scene)
        scene.updateBindings()
        requestRedraw()
    }

    func endInteraction() {
        guard let start = interactionStart else { return }
        interactionStart = nil
        finish(from: start)
    }

    /// Puts the scene back as it was when the drag started.
    func cancelInteraction() {
        guard let start = interactionStart else { return }
        interactionStart = nil
        scene = start
        requestRedraw()
    }

    private func finish(from before: DesignScene) {
        guard scene != before else {
            requestRedraw()
            return
        }
        undoStack.append(before)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack = []
        committed()
    }

    private func committed() {
        images.update(scene.files)
        selection = selection.filter { id in scene.elements.contains { $0.id == id } }
        if let editingTextID, scene.element(editingTextID) == nil { self.editingTextID = nil }
        revision += 1
        requestRedraw()
        onCommit?(scene)
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(scene)
        scene = previous
        committed()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(scene)
        scene = next
        committed()
    }

    func requestRedraw() {
        onRedraw?()
    }

    // MARK: Selection

    var selectedElements: [DesignElement] {
        _ = revision
        return scene.elements.filter { selection.contains($0.id) }
    }

    func select(_ ids: Set<String>) {
        selection = scene.expandingGroups(ids, inside: editingGroup)
    }

    func selectAll() {
        tool = .selection
        editingGroup = nil
        selection = Set(scene.elements.filter { !$0.locked }.map(\.id))
    }

    /// The selection's units: whole groups, and elements on their own.
    private var selectedUnits: [[Int]] {
        var units: [String: [Int]] = [:]
        var order: [String] = []
        for (index, element) in scene.elements.enumerated() where selection.contains(element.id) {
            let key = element.outermostGroup ?? element.id
            if units[key] == nil { order.append(key) }
            units[key, default: []].append(index)
        }
        return order.compactMap { units[$0] }
    }

    // MARK: Style

    /// The value the style panel shows: the first selected element's, else the style for new ones.
    func value<T>(_ element: KeyPath<DesignElement, T>, _ fallback: KeyPath<DesignStyle, T>, where test: (DesignElement) -> Bool = { _ in true }) -> T {
        if let first = selectedElements.first(where: test) { return first[keyPath: element] }
        return style[keyPath: fallback]
    }

    /// Sets a style for new elements and on the selection.
    func set<T>(_ styleKey: WritableKeyPath<DesignStyle, T>, _ elementKey: WritableKeyPath<DesignElement, T>, to value: T,
                where test: @escaping (DesignElement) -> Bool = { _ in true }) {
        style[keyPath: styleKey] = value
        guard !selection.isEmpty else {
            revision += 1
            return
        }
        update(coalescing: "\(elementKey)-\(selection.sorted())") { scene in
            for i in scene.elements.indices where selection.contains(scene.elements[i].id) && test(scene.elements[i]) {
                scene.elements[i][keyPath: elementKey] = value
                Self.fitText(&scene.elements[i])
            }
        }
    }

    /// Arrow styles: elbow arrows keep only their ends.
    func setArrowStyle(_ arrowStyle: ArrowStyle) {
        style.arrowStyle = arrowStyle
        update { scene in
            for i in scene.elements.indices where selection.contains(scene.elements[i].id) && scene.elements[i].kind.isLinear {
                if arrowStyle == .elbow && scene.elements[i].kind == .line { continue }
                scene.elements[i].arrowStyle = arrowStyle
                if arrowStyle == .elbow, let first = scene.elements[i].worldPoints.first, let last = scene.elements[i].worldPoints.last {
                    scene.elements[i].setWorldPoints([first, last])
                }
            }
        }
    }

    /// Sizes a text element to its text, and makes a shape tall enough for its label.
    static func fitText(_ element: inout DesignElement) {
        if element.kind == .text {
            let size = DesignText.size(element.text, family: element.fontFamily, fontSize: element.fontSize)
            let anchorX: CGFloat = switch element.textAlign {
            case .left: element.x
            case .center: element.x + element.width / 2 - size.width / 2
            case .right: element.x + element.width - size.width
            }
            element.x = anchorX
            element.width = size.width
            element.height = size.height
        } else if element.hasLabel && !element.kind.isLinear {
            let size = DesignText.size(element.text, family: element.fontFamily, fontSize: element.fontSize, maxWidth: DesignText.labelWidth(for: element))
            let factor: CGFloat = switch element.kind {
            case .diamond: 2
            case .ellipse: 1.45
            default: 1
            }
            let needed = size.height * factor + DesignText.padding * 2
            if element.height < needed {
                element.y -= (needed - element.height) / 2
                element.height = needed
            }
        }
    }

    // MARK: Creating

    func newElement(_ kind: DesignElement.Kind, at point: CGPoint) -> DesignElement {
        var element = DesignElement(kind: kind, x: point.x, y: point.y)
        style.apply(to: &element)
        if kind.isPath { element.setWorldPoints([point]) }
        return element
    }

    /// Adds `elements` as copies with new ids, centered on `point` (the middle of the view when nil),
    /// and selects them.
    func insert(_ elements: [DesignElement], files: [String: String] = [:], at point: CGPoint? = nil) {
        let copies = Self.cloned(elements)
        guard let bounds = DesignGeometry.bounds(of: copies) else { return }
        var target = point ?? viewCenter
        if showsGrid { target = snap(target) }
        let delta = CGSize(width: (target.x - bounds.midX).rounded(), height: (target.y - bounds.midY).rounded())
        let placed = copies.map { element -> DesignElement in
            var element = element
            element.move(by: delta)
            return element
        }
        tool = .selection
        editingGroup = nil
        update { scene in
            scene.elements.append(contentsOf: placed)
            scene.files.merge(files) { old, _ in old }
        }
        selection = Set(placed.map(\.id))
    }

    /// Copies with new ids: groups get new ids together, arrows keep only ends that stick to copied elements.
    static func cloned(_ elements: [DesignElement]) -> [DesignElement] {
        var ids: [String: String] = [:]
        var groups: [String: String] = [:]
        for element in elements {
            ids[element.id] = UUID().uuidString
            for group in element.groupIds where groups[group] == nil { groups[group] = UUID().uuidString }
        }
        return elements.map { element in
            var copy = element
            copy.id = ids[element.id] ?? UUID().uuidString
            copy.groupIds = element.groupIds.compactMap { groups[$0] }
            copy.startBinding = element.startBinding.flatMap { ids[$0] }
            copy.endBinding = element.endBinding.flatMap { ids[$0] }
            copy.seed = Int.random(in: 1...2_000_000)
            copy.locked = false
            return copy
        }
    }

    // MARK: Arranging

    func deleteSelection() {
        guard !selection.isEmpty else { return }
        update { scene in scene.elements.removeAll { selection.contains($0.id) } }
        selection = []
    }

    func duplicateSelection() {
        let originals = selectedElements
        guard !originals.isEmpty else { return }
        let copies = Self.cloned(originals).map { element -> DesignElement in
            var element = element
            element.move(by: CGSize(width: 16, height: 16))
            return element
        }
        update { scene in scene.elements.append(contentsOf: copies) }
        selection = Set(copies.map(\.id))
    }

    var canGroup: Bool { selectedUnits.count > 1 }
    var canUngroup: Bool { selectedElements.contains { !$0.groupIds.isEmpty } }

    func group() {
        guard canGroup else { return }
        let group = UUID().uuidString
        update { scene in
            for i in scene.elements.indices where selection.contains(scene.elements[i].id) {
                scene.elements[i].groupIds.append(group)
            }
        }
    }

    func ungroup() {
        guard canUngroup else { return }
        update { scene in
            for i in scene.elements.indices where selection.contains(scene.elements[i].id) && !scene.elements[i].groupIds.isEmpty {
                scene.elements[i].groupIds.removeLast()
            }
        }
        editingGroup = nil
    }

    var hasLocked: Bool {
        _ = revision
        return scene.elements.contains(where: \.locked)
    }

    /// Locked elements can't be picked, moved, or erased until unlocked.
    func lockSelection() {
        guard !selection.isEmpty else { return }
        update { scene in
            for i in scene.elements.indices where selection.contains(scene.elements[i].id) { scene.elements[i].locked = true }
        }
        selection = []
    }

    func unlockAll() {
        let locked = Set(scene.elements.filter(\.locked).map(\.id))
        update { scene in
            for i in scene.elements.indices { scene.elements[i].locked = false }
        }
        selection = locked
    }

    enum Layer { case forward, backward, front, back }

    func move(_ layer: Layer) {
        guard !selection.isEmpty else { return }
        update { scene in
            var elements = scene.elements
            let isSelected = { (element: DesignElement) in self.selection.contains(element.id) }
            switch layer {
            case .front:
                elements = elements.filter { !isSelected($0) } + elements.filter(isSelected)
            case .back:
                elements = elements.filter(isSelected) + elements.filter { !isSelected($0) }
            case .forward:
                for i in stride(from: elements.count - 2, through: 0, by: -1) where isSelected(elements[i]) && !isSelected(elements[i + 1]) {
                    elements.swapAt(i, i + 1)
                }
            case .backward:
                for i in 1..<max(1, elements.count) where isSelected(elements[i]) && !isSelected(elements[i - 1]) {
                    elements.swapAt(i, i - 1)
                }
            }
            scene.elements = elements
        }
    }

    var canAlign: Bool { selectedUnits.count > 1 }
    var canDistribute: Bool { selectedUnits.count > 2 }

    func align(_ alignment: DesignAlignment) {
        let units = selectedUnits
        guard units.count > 1 else { return }
        let rects = units.map { unit in DesignGeometry.bounds(of: unit.map { scene.elements[$0] }) ?? .zero }
        guard let all = CGRect.union(rects) else { return }
        update { scene in
            for (unit, rect) in zip(units, rects) {
                let delta: CGSize = switch alignment {
                case .left: CGSize(width: all.minX - rect.minX, height: 0)
                case .centerX: CGSize(width: all.midX - rect.midX, height: 0)
                case .right: CGSize(width: all.maxX - rect.maxX, height: 0)
                case .top: CGSize(width: 0, height: all.minY - rect.minY)
                case .centerY: CGSize(width: 0, height: all.midY - rect.midY)
                case .bottom: CGSize(width: 0, height: all.maxY - rect.maxY)
                }
                for index in unit { scene.elements[index].move(by: delta) }
            }
        }
    }

    /// Even gaps between the selection's units, across or down.
    func distribute(horizontally: Bool) {
        let units = selectedUnits
        guard units.count > 2 else { return }
        var items = units.map { unit in (unit, DesignGeometry.bounds(of: unit.map { scene.elements[$0] }) ?? .zero) }
        items.sort { horizontally ? $0.1.midX < $1.1.midX : $0.1.midY < $1.1.midY }
        let first = items[0].1, last = items[items.count - 1].1
        let span = horizontally ? last.maxX - first.minX : last.maxY - first.minY
        let filled = items.reduce(0) { $0 + (horizontally ? $1.1.width : $1.1.height) }
        let gap = (span - filled) / CGFloat(items.count - 1)
        update { scene in
            var position = horizontally ? first.minX : first.minY
            for (unit, rect) in items {
                let delta = horizontally ? CGSize(width: position - rect.minX, height: 0) : CGSize(width: 0, height: position - rect.minY)
                for index in unit { scene.elements[index].move(by: delta) }
                position += (horizontally ? rect.width : rect.height) + gap
            }
        }
    }

    /// Mirrors the selection across its middle.
    func flip(horizontally: Bool) {
        let selected = selectedElements
        guard let bounds = DesignGeometry.bounds(of: selected) else { return }
        update { scene in
            for i in scene.elements.indices where selection.contains(scene.elements[i].id) {
                var element = scene.elements[i]
                func mirror(_ p: CGPoint) -> CGPoint {
                    horizontally ? CGPoint(x: bounds.minX + bounds.maxX - p.x, y: p.y) : CGPoint(x: p.x, y: bounds.minY + bounds.maxY - p.y)
                }
                if element.kind.isPath {
                    element.setWorldPoints(element.worldPoints.map(mirror))
                } else {
                    let center = mirror(element.center)
                    element.x = center.x - element.width / 2
                    element.y = center.y - element.height / 2
                    element.angle = -element.angle
                }
                scene.elements[i] = element
            }
        }
    }

    func nudge(_ delta: CGSize) {
        guard !selection.isEmpty else { return }
        update { scene in
            for i in scene.elements.indices where selection.contains(scene.elements[i].id) { scene.elements[i].move(by: delta) }
            Self.loosenArrows(in: &scene, moving: selection)
        }
    }

    /// Arrows moved without what their ends stick to come loose.
    static func loosenArrows(in scene: inout DesignScene, moving ids: Set<String>) {
        for i in scene.elements.indices where ids.contains(scene.elements[i].id) && scene.elements[i].kind == .arrow {
            if let start = scene.elements[i].startBinding, !ids.contains(start) { scene.elements[i].startBinding = nil }
            if let end = scene.elements[i].endBinding, !ids.contains(end) { scene.elements[i].endBinding = nil }
        }
    }

    func setLink(_ link: String?) {
        update { scene in
            for i in scene.elements.indices where selection.contains(scene.elements[i].id) { scene.elements[i].link = link }
        }
    }

    // MARK: Clipboard

    func copySelection() {
        let elements = selectedElements
        guard !elements.isEmpty else { return }
        let fileIDs = Set(elements.compactMap(\.fileId))
        let clip = DesignScene(elements: elements, files: scene.files.filter { fileIDs.contains($0.key) })
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(clip.encoded(), forType: Self.pasteboardType)
        if let png = DesignRenderer.pngData(of: elements, images: images) { pasteboard.setData(png, forType: .png) }
        let text = elements.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n")
        if !text.isEmpty { pasteboard.setString(text, forType: .string) }
    }

    func cutSelection() {
        copySelection()
        deleteSelection()
    }

    var canPaste: Bool {
        NSPasteboard.general.availableType(from: [Self.pasteboardType, .png, .tiff, .fileURL, .string]) != nil
    }

    /// Pastes design elements, a picture, or text, at `point` or the middle of the view.
    func paste(at point: CGPoint? = nil) {
        let pasteboard = NSPasteboard.general
        if let json = pasteboard.string(forType: Self.pasteboardType) {
            let clip = DesignScene.decode(json)
            insert(clip.elements, files: clip.files, at: point)
        } else if let image = NSImage(pasteboard: pasteboard) {
            insertImage(image, at: point)
        } else if let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            var element = newElement(.text, at: .zero)
            element.text = text
            element.textAlign = .left
            Self.fitText(&element)
            insert([element], at: point)
        }
    }

    func insertImage(_ image: NSImage, at point: CGPoint? = nil) {
        guard let encoded = DesignImages.encode(image) else { return }
        let fileID = UUID().uuidString
        var size = encoded.size
        let longest = max(size.width, size.height)
        if longest > 480 { size = CGSize(width: size.width * 480 / longest, height: size.height * 480 / longest) }
        var element = DesignElement(kind: .image, x: 0, y: 0, width: size.width.rounded(), height: size.height.rounded())
        element.fileId = fileID
        insert([element], files: [fileID: encoded.base64], at: point)
    }

    func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a picture to put on the design."
        tool = .selection
        guard panel.runModal() == .OK, let url = panel.url, let image = NSImage(contentsOf: url) else { return }
        insertImage(image)
    }

    // MARK: Viewport

    var viewCenter: CGPoint {
        CGPoint(x: offset.x + viewSize.width / zoom / 2, y: offset.y + viewSize.height / zoom / 2)
    }

    func toCanvas(_ viewPoint: CGPoint) -> CGPoint {
        CGPoint(x: viewPoint.x / zoom + offset.x, y: viewPoint.y / zoom + offset.y)
    }

    func toView(_ canvasPoint: CGPoint) -> CGPoint {
        CGPoint(x: (canvasPoint.x - offset.x) * zoom, y: (canvasPoint.y - offset.y) * zoom)
    }

    func snap(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x / Self.gridSize).rounded() * Self.gridSize, y: (point.y / Self.gridSize).rounded() * Self.gridSize)
    }

    func pan(by viewDelta: CGSize) {
        offset.x -= viewDelta.width / zoom
        offset.y -= viewDelta.height / zoom
        rememberViewport()
        requestRedraw()
    }

    /// Zooms keeping `anchor` (a point in the view) still; the view's middle when nil.
    func setZoom(_ newZoom: CGFloat, anchor: CGPoint? = nil) {
        let anchor = anchor ?? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
        let fixed = toCanvas(anchor)
        zoom = min(30, max(0.1, newZoom))
        offset = CGPoint(x: fixed.x - anchor.x / zoom, y: fixed.y - anchor.y / zoom)
        rememberViewport()
        requestRedraw()
    }

    /// Steps like a zoom menu: 10 % to 3000 %.
    func zoomIn() { setZoom(stepped(up: true)) }
    func zoomOut() { setZoom(stepped(up: false)) }
    func resetZoom() { setZoom(1) }

    private func stepped(up: Bool) -> CGFloat {
        let steps: [CGFloat] = [0.1, 0.25, 0.33, 0.5, 0.67, 0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 5, 8, 12, 16, 24, 30]
        return up ? steps.first { $0 > zoom + 0.001 } ?? 30 : steps.last { $0 < zoom - 0.001 } ?? 0.1
    }

    /// Shows all of the design, or the selection, at up to 100 %.
    func zoomToFit(selectionOnly: Bool = false) {
        let elements = selectionOnly && !selection.isEmpty ? selectedElements : scene.elements
        guard viewSize.width > 0, let bounds = DesignGeometry.bounds(of: elements) else {
            zoom = 1
            offset = CGPoint(x: -viewSize.width / 2, y: -viewSize.height / 2)
            rememberViewport()
            requestRedraw()
            return
        }
        let margin: CGFloat = 80
        let fit = min((viewSize.width - margin * 2) / max(bounds.width, 1), (viewSize.height - margin * 2) / max(bounds.height, 1))
        zoom = min(selectionOnly ? 3 : 1, max(0.1, fit))
        offset = CGPoint(x: bounds.midX - viewSize.width / zoom / 2, y: bounds.midY - viewSize.height / zoom / 2)
        rememberViewport()
        requestRedraw()
    }

    /// The first time the view has a size: fit the design, or center an empty one.
    func viewDidResize(_ size: CGSize) {
        let old = viewSize
        viewSize = size
        guard size.width > 0, size.height > 0 else { return }
        if !hasPlacedViewport {
            hasPlacedViewport = true
            zoomToFit()
        } else if old.width > 0 {
            // Keep the middle still while the window resizes.
            offset.x -= (size.width - old.width) / zoom / 2
            offset.y -= (size.height - old.height) / zoom / 2
            rememberViewport()
        }
    }

    private func rememberViewport() {
        Self.viewports[designID] = (zoom, offset)
    }

    // MARK: Saved settings

    private static func savedStyle() -> DesignStyle {
        guard let data = Launch.defaults.data(forKey: styleKey),
              let style = try? JSONDecoder().decode(DesignStyle.self, from: data) else { return DesignStyle() }
        return style
    }

    private static func saveStyle(_ style: DesignStyle) {
        if let data = try? JSONEncoder().encode(style) { Launch.defaults.set(data, forKey: styleKey) }
    }
}
