import AppKit
import UniformTypeIdentifiers

/// Ready-made shapes for architecture, entity relation, and UML diagrams, plus the ones saved with
/// Add to Library. Each inserts as one group.
enum DesignLibrary {
    struct Item: Identifiable {
        let id: String
        let name: String
        let elements: [DesignElement]
        var files: [String: String] = [:]
        /// Saved by the user, so it can be removed.
        var isSaved = false
    }

    struct Section: Identifiable {
        let title: String
        let items: [Item]
        var id: String { title }
    }

    static var sections: [Section] {
        var sections = builtIn
        let saved = savedItems()
        if !saved.isEmpty { sections.insert(Section(title: "Your Library", items: saved), at: 0) }
        return sections
    }

    static let builtIn: [Section] = [
        Section(title: "Architecture", items: [
            Item(id: "service", name: "Service", elements: [box(.rectangle, 0, 0, 160, 80, "Service", background: "blue")]),
            Item(id: "database", name: "Database", elements: [box(.cylinder, 0, 0, 100, 120, "Database", background: "green")]),
            Item(id: "queue", name: "Queue", elements: queue()),
            Item(id: "client", name: "Client", elements: client()),
            Item(id: "cache", name: "Cache", elements: [box(.rectangle, 0, 0, 140, 70, "Cache", background: "orange", rounded: false)]),
            Item(id: "gateway", name: "Gateway", elements: [box(.diamond, 0, 0, 150, 100, "Gateway", background: "purple")]),
            Item(id: "boundary", name: "Boundary", elements: boundary()),
            Item(id: "user", name: "User", elements: actor("User")),
        ]),
        Section(title: "Entity Relation", items: [
            Item(id: "entity", name: "Entity", elements: entity()),
            Item(id: "one-to-many", name: "One to Many", elements: [relation(.one, .many)]),
            Item(id: "one-to-one", name: "One to One", elements: [relation(.one, .one)]),
            Item(id: "many-to-many", name: "Many to Many", elements: [relation(.oneOrMany, .zeroOrMany)]),
        ]),
        Section(title: "UML", items: [
            Item(id: "class", name: "Class", elements: umlClass()),
            Item(id: "interface", name: "Interface", elements: umlInterface()),
            Item(id: "actor", name: "Actor", elements: actor("Actor")),
            Item(id: "use-case", name: "Use Case", elements: [box(.ellipse, 0, 0, 160, 70, "Use case")]),
            Item(id: "package", name: "Package", elements: package()),
            Item(id: "note", name: "Note", elements: [box(.rectangle, 0, 0, 150, 80, "Note", background: "yellow", rounded: false, align: .left)]),
            Item(id: "inheritance", name: "Inheritance", elements: [relation(.none, .triangleOutline)]),
            Item(id: "composition", name: "Composition", elements: [relation(.diamond, .none)]),
            Item(id: "aggregation", name: "Aggregation", elements: [relation(.diamondOutline, .none)]),
            Item(id: "dependency", name: "Dependency", elements: [relation(.none, .arrow, dashed: true)]),
        ]),
    ]

    // MARK: Building blocks

    private static func box(_ kind: DesignElement.Kind, _ x: Double, _ y: Double, _ width: Double, _ height: Double, _ text: String = "",
                            background: String = "transparent", rounded: Bool = true, align: TextAlign = .center,
                            fontSize: Double = 16, fontFamily: FontFamily = .sans) -> DesignElement {
        var element = DesignElement(kind: kind, x: x, y: y, width: width, height: height)
        element.backgroundColor = background
        element.rounded = rounded
        element.text = text
        element.textAlign = align
        element.fontSize = fontSize
        element.fontFamily = fontFamily
        element.seed = 1000 + Int(x * 7 + y * 13 + width)
        return element
    }

    private static func text(_ x: Double, _ y: Double, _ string: String, size: Double = 16, align: TextAlign = .left) -> DesignElement {
        var element = DesignElement(kind: .text, x: x, y: y)
        element.text = string
        element.fontSize = size
        element.textAlign = align
        DesignEditor.fitText(&element)
        return element
    }

    private static func path(_ kind: DesignElement.Kind, _ points: [CGPoint]) -> DesignElement {
        var element = DesignElement(kind: kind, x: 0, y: 0)
        element.setWorldPoints(points)
        return element
    }

    private static func grouped(_ elements: [DesignElement]) -> [DesignElement] {
        let group = UUID().uuidString
        return elements.map { element in
            var element = element
            element.groupIds.append(group)
            return element
        }
    }

    private static func relation(_ start: Arrowhead, _ end: Arrowhead, dashed: Bool = false) -> DesignElement {
        var arrow = path(.arrow, [CGPoint(x: 0, y: 0), CGPoint(x: 180, y: 0)])
        arrow.startArrowhead = start
        arrow.endArrowhead = end
        arrow.strokeStyle = dashed ? .dashed : .solid
        return arrow
    }

    private static func queue() -> [DesignElement] {
        var tube = box(.cylinder, 0, 0, 70, 150, background: "orange")
        tube.angle = .pi / 2
        let label = text(0, 0, "Queue", align: .center)
        var centered = label
        centered.x = tube.center.x - label.width / 2
        centered.y = tube.center.y - label.height / 2
        return grouped([tube, centered])
    }

    private static func client() -> [DesignElement] {
        let window = box(.rectangle, 0, 0, 160, 110, background: "gray", rounded: true)
        let bar = path(.line, [CGPoint(x: 0, y: 24), CGPoint(x: 160, y: 24)])
        var dots: [DesignElement] = []
        for i in 0..<3 {
            var dot = box(.ellipse, 10 + Double(i) * 14, 8, 8, 8, background: "primary")
            dot.strokeWidth = 1
            dots.append(dot)
        }
        var label = text(0, 0, "Client", align: .center)
        label.x = 80 - label.width / 2
        label.y = 67 - label.height / 2
        return grouped([window, bar] + dots + [label])
    }

    private static func boundary() -> [DesignElement] {
        var frame = box(.rectangle, 0, 0, 320, 220, rounded: true)
        frame.strokeStyle = .dashed
        frame.strokeColor = "gray"
        var title = text(14, 10, "System", size: 16)
        title.strokeColor = "gray"
        return grouped([frame, title])
    }

    private static func actor(_ name: String) -> [DesignElement] {
        let head = box(.ellipse, 20, 0, 30, 30)
        let body = path(.line, [CGPoint(x: 35, y: 30), CGPoint(x: 35, y: 72)])
        let arms = path(.line, [CGPoint(x: 10, y: 44), CGPoint(x: 60, y: 44)])
        let legs = path(.line, [CGPoint(x: 12, y: 102), CGPoint(x: 35, y: 72), CGPoint(x: 58, y: 102)])
        var label = text(0, 108, name, align: .center)
        label.x = 35 - label.width / 2
        return grouped([head, body, arms, legs, label])
    }

    private static func entity() -> [DesignElement] {
        let header = box(.rectangle, 0, 0, 240, 40, "Entity", background: "blue", rounded: false, fontSize: 18)
        let fields = box(.rectangle, 0, 40, 240, 100, "id       uuid PK\nname     text\ncreated  date", rounded: false, align: .left,
                         fontSize: 15, fontFamily: .mono)
        return grouped([header, fields])
    }

    private static func umlClass() -> [DesignElement] {
        let name = box(.rectangle, 0, 0, 200, 40, "ClassName", background: "yellow", rounded: false, fontSize: 18)
        let attributes = box(.rectangle, 0, 40, 200, 70, "- id: UUID\n- name: String", rounded: false, align: .left, fontSize: 15, fontFamily: .mono)
        let methods = box(.rectangle, 0, 110, 200, 70, "+ save(): void\n+ delete(): void", rounded: false, align: .left, fontSize: 15, fontFamily: .mono)
        return grouped([name, attributes, methods])
    }

    private static func umlInterface() -> [DesignElement] {
        let name = box(.rectangle, 0, 0, 200, 56, "«interface»\nName", background: "purple", rounded: false, fontSize: 16)
        let methods = box(.rectangle, 0, 56, 200, 70, "+ run(): void\n+ stop(): void", rounded: false, align: .left, fontSize: 15, fontFamily: .mono)
        return grouped([name, methods])
    }

    private static func package() -> [DesignElement] {
        let tab = box(.rectangle, 0, 0, 80, 24, rounded: false)
        let body = box(.rectangle, 0, 24, 220, 130, "package", rounded: false)
        return grouped([tab, body])
    }

    // MARK: Your library

    private struct Saved: Codable {
        var id: String
        var name: String
        var scene: DesignScene
    }

    private static func loadSaved() -> [Saved] {
        guard let data = Launch.defaults.data(forKey: SettingKey.designLibrary),
              let saved = try? JSONDecoder().decode([Saved].self, from: data) else { return [] }
        return saved
    }

    private static func store(_ saved: [Saved]) {
        if let data = try? JSONEncoder().encode(saved) { Launch.defaults.set(data, forKey: SettingKey.designLibrary) }
    }

    static func savedItems() -> [Item] {
        loadSaved().map { Item(id: $0.id, name: $0.name, elements: $0.scene.elements, files: $0.scene.files, isSaved: true) }
    }

    /// Saves the elements, as one item named after their first text.
    static func addToLibrary(_ elements: [DesignElement], files: [String: String]) {
        guard !elements.isEmpty else { return }
        let fileIDs = Set(elements.compactMap(\.fileId))
        let name = elements.lazy.map(\.text).first { !$0.isEmpty }?.components(separatedBy: .newlines).first ?? "Shape"
        var saved = loadSaved()
        saved.insert(Saved(id: UUID().uuidString, name: String(name.prefix(24)),
                           scene: DesignScene(elements: elements, files: files.filter { fileIDs.contains($0.key) })), at: 0)
        store(saved)
    }

    static func remove(_ item: Item) {
        store(loadSaved().filter { $0.id != item.id })
    }

    /// A small picture of the item, in the current look.
    static func preview(_ item: Item, appearance: NSAppearance?) -> NSImage? {
        let key = "\(item.id)-\(appearance?.name.rawValue ?? "")" as NSString
        if let cached = previews.object(forKey: key) { return cached }
        let image = DesignRenderer.thumbnail(of: item.elements, images: DesignImages(files: item.files), size: CGSize(width: 84, height: 60),
                                             appearance: appearance)
        if let image { previews.setObject(image, forKey: key) }
        return image
    }

    private static let previews = NSCache<NSString, NSImage>()
}

/// PNG and SVG files and the clipboard.
enum DesignExport {
    static func copyPNG(_ editor: DesignEditor) {
        let elements = editor.selection.isEmpty ? editor.scene.elements : editor.selectedElements
        guard let png = DesignRenderer.pngData(of: elements, images: editor.images) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
    }

    static func savePNG(_ editor: DesignEditor, name: String, model: AppModel) {
        guard let png = DesignRenderer.pngData(of: editor.scene.elements, images: editor.images) else {
            model.errorMessage = "The design is empty, so there is nothing to export."
            return
        }
        save(png, name: name, type: .png, model: model)
    }

    static func saveSVG(_ editor: DesignEditor, name: String, model: AppModel) {
        guard let svg = DesignRenderer.svg(of: editor.scene.elements, images: editor.images) else {
            model.errorMessage = "The design is empty, so there is nothing to export."
            return
        }
        save(Data(svg.utf8), name: name, type: .svg, model: model)
    }

    private static func save(_ data: Data, name: String, type: UTType, model: AppModel) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = "\(name).\(type.preferredFilenameExtension ?? "")"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            model.errorMessage = "Couldn’t save “\(url.lastPathComponent)”: \(error.localizedDescription)"
        }
    }
}
