#if TEST_TOOLS
// Only in builds with test tools (./build.sh); shipped builds (--dmg) leave it out.
import AppKit
import OpenBoardCore

/// Drives a new design's canvas with real mouse and key events: drawing shapes, connecting them with
/// an arrow that follows a moved shape, labels and text, undo, groups, the library, copy and paste,
/// zoom, export, and saving. Logs `DESIGN` lines and saves `design-editing-light/dark.png`.
enum DesignChecks {
    static func run(model: AppModel, window: NSWindow, output: URL, capture: (NSWindow, URL) -> Void, log: (String) -> Void) async {
        guard let project = model.projects.first else { return }
        model.destination = .project(project.id)
        model.createDesign(in: project)
        try? await Task.sleep(for: .milliseconds(900))
        log("DESIGN ⌃⌘D -> open \(model.selectedDesign?.name ?? "-"), renaming \(model.renamingDesignID == model.selectedDesignID)")
        model.renamingDesignID = nil
        try? await Task.sleep(for: .milliseconds(200))
        func canvases(in view: NSView) -> [DesignCanvasView] {
            (view as? DesignCanvasView).map { [$0] } ?? view.subviews.flatMap(canvases(in:))
        }
        guard let canvas = window.contentView.flatMap(canvases(in:))?.first else {
            log("DESIGN no canvas")
            return
        }
        let editor = canvas.editor
        window.makeFirstResponder(canvas)

        func mouse(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: flags,
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                               eventNumber: 0, clickCount: clicks, pressure: 1)!
        }
        func drag(_ a: CGPoint, _ b: CGPoint, flags: NSEvent.ModifierFlags = []) {
            canvas.mouseDown(with: mouse(.leftMouseDown, a, flags: flags))
            for step in 1...8 {
                let t = CGFloat(step) / 8
                canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), flags: flags))
            }
            canvas.mouseUp(with: mouse(.leftMouseUp, b, flags: flags))
        }
        func click(_ point: CGPoint, clicks: Int = 1) {
            canvas.mouseDown(with: mouse(.leftMouseDown, point, clicks: clicks))
            canvas.mouseUp(with: mouse(.leftMouseUp, point, clicks: clicks))
        }
        func key(_ characters: String, _ code: UInt16, flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                         context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                                         keyCode: code)!
            canvas.keyDown(with: event)
        }
        func typingField() -> DesignTextView? { canvas.subviews.compactMap { $0 as? DesignTextView }.first }
        func view(_ point: CGPoint) -> CGPoint { editor.toView(point) }

        // Two shapes from the keyboard's tools.
        key("r", 15)
        let picked = editor.tool
        drag(CGPoint(x: 200, y: 220), CGPoint(x: 380, y: 310))
        key("2", 19)
        drag(CGPoint(x: 620, y: 220), CGPoint(x: 800, y: 310))
        let shapes = editor.scene.elements.filter { $0.kind == .rectangle }
        log("DESIGN R then drag -> tool \(picked.rawValue), \(shapes.count) rectangles, first \(shapes.first.map { "\(Int($0.width))×\(Int($0.height))" } ?? "-"), tool after \(editor.tool.rawValue)")
        guard shapes.count == 2 else { return }
        let first = shapes[0], second = shapes[1]

        // An arrow from one to the other sticks to both.
        key("a", 0)
        drag(view(first.center), view(second.center))
        guard let arrow = editor.scene.elements.first(where: { $0.kind == .arrow }) else {
            log("DESIGN arrow -> none drawn")
            return
        }
        let startGap = DesignGeometry.outlinePoint(of: first, toward: second.center).distance(to: arrow.worldPoints[0])
        log("DESIGN arrow -> start bound \(arrow.startBinding == first.id), end bound \(arrow.endBinding == second.id), start on outline \(startGap < 1)")

        // Moving the second shape takes the arrow's end with it.
        key("v", 9)
        let endBefore = arrow.worldPoints.last ?? .zero
        drag(view(second.center), view(CGPoint(x: second.center.x, y: second.center.y + 160)))
        let moved = editor.scene.element(second.id)
        let endAfter = editor.scene.element(arrow.id)?.worldPoints.last ?? .zero
        let following = moved.map { DesignGeometry.outlinePoint(of: $0, toward: first.center).distance(to: endAfter) < 1 } ?? false
        log("DESIGN move shape -> moved \(Int((moved?.y ?? 0) - second.y)) pt, arrow end moved \(Int(endAfter.y - endBefore.y)) pt, on outline \(following)")
        editor.undo()
        let undone = editor.scene.element(second.id)?.y == second.y
        editor.redo()
        log("DESIGN undo/redo -> back \(undone), again \(editor.scene.element(second.id)?.y == moved?.y)")

        // Double-click a shape to label it.
        click(view(first.center))
        click(view(first.center), clicks: 2)
        typingField()?.insertText("Server", replacementRange: NSRange(location: 0, length: 0))
        typingField()?.cancelOperation(nil)
        log("DESIGN double-click + type -> label \(editor.scene.element(first.id)?.text.debugDescription ?? "-"), field gone \(typingField() == nil)")

        // The text tool writes where it clicks.
        key("t", 17)
        click(view(CGPoint(x: first.x, y: first.y - 80)))
        typingField()?.insertText("Request flow", replacementRange: NSRange(location: 0, length: 0))
        canvas.finishTextEditing()
        let text = editor.scene.elements.first { $0.kind == .text }
        log("DESIGN T + click + type -> text \(text?.text.debugDescription ?? "-") \(text.map { "\(Int($0.width))×\(Int($0.height))" } ?? "")")

        // Style changes apply to the selection and undo as one.
        editor.select([first.id])
        editor.set(\.backgroundColor, \.backgroundColor, to: "blue")
        editor.set(\.roughness, \.roughness, to: 1)
        editor.set(\.fillStyle, \.fillStyle, to: .hachure)
        log("DESIGN style -> background \(editor.scene.element(first.id)?.backgroundColor ?? "-"), sloppiness \(editor.scene.element(first.id)?.roughness ?? -1)")

        // Group, library, copy and paste.
        editor.selectAll()
        editor.group()
        let grouped = Set(editor.scene.elements.compactMap(\.outermostGroup)).count
        editor.ungroup()
        let count = editor.scene.elements.count
        if let entity = DesignLibrary.builtIn.flatMap(\.items).first(where: { $0.id == "entity" }) {
            editor.insert(entity.elements)
        }
        let inserted = editor.scene.elements.count - count
        editor.copySelection()
        editor.paste(at: CGPoint(x: 300, y: 500))
        log("DESIGN group -> \(grouped) group, library entity +\(inserted), paste +\(editor.scene.elements.count - count - inserted)")

        // Zoom and export.
        editor.zoomToFit()
        let png = DesignRenderer.pngData(of: editor.scene.elements, images: editor.images)
        let svg = DesignRenderer.svg(of: editor.scene.elements, images: editor.images)
        try? png?.write(to: output.appending(path: "design-export.png"))
        try? svg?.write(to: output.appending(path: "design-export.svg"), atomically: true, encoding: .utf8)
        log("DESIGN zoom to fit \(Int(editor.zoom * 100)) %, png \(png?.count ?? 0) bytes, svg \(svg?.count ?? 0) chars")

        // Saved after a pause.
        var saved = -1
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(100))
            saved = model.selectedDesign.map { DesignScene.decode($0.scene).elements.count } ?? -1
            if saved == editor.scene.elements.count { break }
        }
        log("DESIGN saved -> \(saved) of \(editor.scene.elements.count) elements, error \(model.errorMessage ?? "none"), sheet \(window.attachedSheet != nil)")

        editor.select([first.id])
        for (mode, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            try? await Task.sleep(for: .milliseconds(600))
            capture(window, output.appending(path: "design-editing-\(mode).png"))
        }
        if let design = model.selectedDesign { model.deleteDesign(design) }
    }
}
#endif
