import AppKit
import OpenBoardCore
import SwiftUI

/// The style of the selection, or of what the tool draws next: colors, fill, line, sloppiness,
/// edges, arrows, text, and opacity; then layers, alignment, a link, and actions for a selection.
struct DesignStylePanel: View {
    let model: AppModel
    let editor: DesignEditor
    let projectID: String

    private static let shapes: Set<DesignElement.Kind> = [.rectangle, .diamond, .ellipse, .cylinder]

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }.scrollIndicators(.never)
        }
        .frame(width: 252)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var kinds: Set<DesignElement.Kind> {
        let selected = editor.selectedElements
        if !selected.isEmpty { return Set(selected.map(\.kind)) }
        return editor.tool.kind.map { [$0] } ?? []
    }

    private var content: some View {
        let kinds = kinds
        let selected = editor.selectedElements
        let hasShapes = !kinds.isDisjoint(with: Self.shapes)
        let drawsLines = hasShapes || kinds.contains(.arrow) || kinds.contains(.line) || kinds.contains(.freedraw)
        let onlyImages = kinds == [.image]
        let hasText = kinds.contains(.text) || selected.contains(where: \.hasLabel)
        let background = editor.value(\.backgroundColor, \.backgroundColor) { Self.shapes.contains($0.kind) || $0.kind == .freedraw }

        return VStack(alignment: .leading, spacing: 12) {
            if !onlyImages {
                section("Stroke") {
                    ColorRow(tokens: DesignColor.strokes, selected: editor.value(\.strokeColor, \.strokeColor)) { color in
                        editor.set(\.strokeColor, \.strokeColor, to: color)
                    }
                }
            }
            if hasShapes || kinds.contains(.freedraw) {
                section("Background") {
                    ColorRow(tokens: DesignColor.backgrounds, selected: background) { color in
                        editor.set(\.backgroundColor, \.backgroundColor, to: color) { !$0.kind.isLinear }
                    }
                }
                if hasShapes && background != "transparent" {
                    section("Fill") {
                        ChoiceRow(options: DesignFillStyle.allCases, selected: editor.value(\.fillStyle, \.fillStyle),
                                  help: { $0 == .hachure ? "Hachure" : $0 == .crossHatch ? "Cross-hatch" : "Solid" }) { fill in
                            FillPreview(style: fill)
                        } pick: { editor.set(\.fillStyle, \.fillStyle, to: $0) }
                    }
                }
            }
            if drawsLines {
                section("Stroke Width") {
                    ChoiceRow(options: [1.0, 2.0, 4.0], selected: editor.value(\.strokeWidth, \.strokeWidth),
                              help: { $0 == 1 ? "Thin" : $0 == 2 ? "Bold" : "Extra bold" }) { width in
                        LinePreview(width: width)
                    } pick: { editor.set(\.strokeWidth, \.strokeWidth, to: $0) }
                }
            }
            if hasShapes || kinds.contains(.arrow) || kinds.contains(.line) {
                section("Stroke Style") {
                    ChoiceRow(options: DesignStrokeStyle.allCases, selected: editor.value(\.strokeStyle, \.strokeStyle) { $0.kind != .freedraw },
                              help: { $0.rawValue.capitalized }) { style in
                        LinePreview(width: 2, style: style)
                    } pick: { editor.set(\.strokeStyle, \.strokeStyle, to: $0) { $0.kind != .freedraw } }
                }
                section("Sloppiness") {
                    ChoiceRow(options: [0, 1, 2], selected: editor.value(\.roughness, \.roughness),
                              help: { $0 == 0 ? "Architect" : $0 == 1 ? "Artist" : "Cartoonist" }) { level in
                        SloppinessPreview(level: level)
                    } pick: { editor.set(\.roughness, \.roughness, to: $0) }
                }
            }
            if !kinds.isDisjoint(with: [.rectangle, .diamond, .arrow]) {
                section("Edges") {
                    ChoiceRow(options: [false, true], selected: editor.value(\.rounded, \.rounded),
                              help: { $0 ? "Round" : "Sharp" }) { rounded in
                        EdgePreview(rounded: rounded)
                    } pick: { editor.set(\.rounded, \.rounded, to: $0) }
                }
            }
            if kinds.contains(.arrow) || kinds.contains(.line) {
                section(kinds.contains(.arrow) ? "Arrow Type" : "Line Type") {
                    let options: [ArrowStyle] = kinds.contains(.arrow) && !kinds.contains(.line) ? ArrowStyle.allCases : [.straight, .curved]
                    ChoiceRow(options: options, selected: editor.value(\.arrowStyle, \.arrowStyle) { $0.kind.isLinear },
                              help: { $0 == .straight ? "Straight" : $0 == .curved ? "Curved" : "Elbow" }) { style in
                        ArrowStylePreview(style: style)
                    } pick: { editor.setArrowStyle($0) }
                }
            }
            if kinds.contains(.arrow) {
                section("Arrowheads") {
                    HStack(spacing: 8) {
                        ArrowheadMenu(isStart: true, selected: editor.value(\.startArrowhead, \.startArrowhead) { $0.kind == .arrow }) { head in
                            editor.set(\.startArrowhead, \.startArrowhead, to: head) { $0.kind == .arrow }
                        }
                        ArrowheadMenu(isStart: false, selected: editor.value(\.endArrowhead, \.endArrowhead) { $0.kind == .arrow }) { head in
                            editor.set(\.endArrowhead, \.endArrowhead, to: head) { $0.kind == .arrow }
                        }
                    }
                }
            }
            if hasText || kinds.contains(.text) || (selected.isEmpty && editor.tool == .text) {
                textSections
            }
            section("Opacity") {
                Slider(value: Binding(
                    get: { editor.value(\.opacity, \.opacity) * 100 },
                    set: { editor.set(\.opacity, \.opacity, to: ($0 / 10).rounded() / 10) }
                ), in: 0...100, step: 10)
                .controlSize(.small)
            }
            if !selected.isEmpty {
                selectionSections
            }
        }
        .padding(14)
    }

    // MARK: Text

    @ViewBuilder
    private var textSections: some View {
        section("Font") {
            ChoiceRow(options: FontFamily.allCases, selected: editor.value(\.fontFamily, \.fontFamily) { $0.kind == .text || $0.hasLabel },
                      help: { $0 == .sans ? "Sans" : $0 == .hand ? "Hand-drawn" : $0 == .serif ? "Serif" : "Code" }) { family in
                Text("Aa").font(Font(DesignText.font(family, size: 13)))
            } pick: { editor.set(\.fontFamily, \.fontFamily, to: $0) }
        }
        section("Font Size") {
            let current: Double = editor.value(\.fontSize, \.fontSize) { $0.kind == .text || $0.hasLabel }
            ChoiceRow(options: Self.fontSizes.map(\.size), selected: current, help: Self.fontSizeName) { (size: Double) in
                Text(Self.fontSizes.first { $0.size == size }?.short ?? "").font(.callout.weight(.medium))
            } pick: { editor.set(\.fontSize, \.fontSize, to: $0) }
        }
        section("Text Align") {
            ChoiceRow(options: TextAlign.allCases, selected: editor.value(\.textAlign, \.textAlign) { $0.kind == .text || $0.hasLabel },
                      help: { $0.rawValue.capitalized }) { align in
                Image(systemName: align == .left ? "text.alignleft" : align == .center ? "text.aligncenter" : "text.alignright")
            } pick: { editor.set(\.textAlign, \.textAlign, to: $0) }
        }
    }

    private static let fontSizes: [(size: Double, short: String, name: String)] = [
        (16, "S", "Small"), (20, "M", "Medium"), (28, "L", "Large"), (36, "XL", "Extra large"),
    ]

    private static func fontSizeName(_ size: Double) -> String {
        fontSizes.first { $0.size == size }?.name ?? "\(Int(size)) pt"
    }

    // MARK: Selection

    @ViewBuilder
    private var selectionSections: some View {
        section("Layers") {
            HStack(spacing: 6) {
                action("square.3.layers.3d.bottom.filled", "Send to Back (⇧⌘[)") { editor.move(.back) }
                action("arrow.down.square", "Send Backward (⌘[)") { editor.move(.backward) }
                action("arrow.up.square", "Bring Forward (⌘])") { editor.move(.forward) }
                action("square.3.layers.3d.top.filled", "Bring to Front (⇧⌘])") { editor.move(.front) }
            }
        }
        if editor.canAlign {
            section("Align") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach([DesignAlignment.left, .centerX, .right], id: \.self) { alignment in
                            action(alignment.symbol, alignment.title) { editor.align(alignment) }
                        }
                        if editor.canDistribute {
                            action("arrow.left.and.right", "Distribute Horizontally") { editor.distribute(horizontally: true) }
                        }
                    }
                    HStack(spacing: 6) {
                        ForEach([DesignAlignment.top, .centerY, .bottom], id: \.self) { alignment in
                            action(alignment.symbol, alignment.title) { editor.align(alignment) }
                        }
                        if editor.canDistribute {
                            action("arrow.up.and.down", "Distribute Vertically") { editor.distribute(horizontally: false) }
                        }
                    }
                }
            }
        }
        section("Link") {
            DesignLinkMenu(model: model, editor: editor, projectID: projectID)
        }
        section("Actions") {
            HStack(spacing: 6) {
                action("plus.square.on.square", "Duplicate (⌘D)") { editor.duplicateSelection() }
                if editor.canGroup {
                    action("square.on.square.dashed", "Group (⌘G)") { editor.group() }
                }
                if editor.canUngroup {
                    action("square.on.square.intersection.dashed", "Ungroup (⇧⌘G)") { editor.ungroup() }
                }
                action("lock", "Lock (⇧⌘L)") { editor.lockSelection() }
                action("books.vertical", "Add to Library") {
                    DesignLibrary.addToLibrary(editor.selectedElements, files: editor.scene.files)
                }
                action("trash", "Delete (⌫)") { editor.deleteSelection() }
            }
        }
    }

    // MARK: Parts

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func action(_ symbol: String, _ help: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: symbol)
        }
        .glassButton(circle: true)
        .controlSize(.small)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Color swatches and a well for any other color.
private struct ColorRow: View {
    let tokens: [String]
    let selected: String
    let pick: (String) -> Void

    var body: some View {
        HStack(spacing: 3) {
            ForEach(tokens, id: \.self) { token in
                Button { pick(token) } label: {
                    swatch(token)
                        .frame(width: 18, height: 18)
                        .padding(2)
                        .overlay {
                            if token == selected {
                                Circle().strokeBorder(Color.accentColor, lineWidth: 2)
                            }
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(token == "transparent" ? "None" : token.capitalized)
                .accessibilityLabel(token == "transparent" ? "None" : token.capitalized)
            }
            ColorPicker("Other color", selection: Binding(
                get: { Color(nsColor: DesignColor.base(selected == "transparent" ? "primary" : selected)) },
                set: { pick(DesignColor.hexString(NSColor($0))) }
            ), supportsOpacity: false)
            .labelsHidden()
            .controlSize(.mini)
            .frame(width: 30)
            .help("Other color")
            .overlay {
                if selected.hasPrefix("#") {
                    Circle().strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false)
                }
            }
        }
    }

    @ViewBuilder
    private func swatch(_ token: String) -> some View {
        if token == "transparent" {
            Circle()
                .strokeBorder(.secondary.opacity(0.6), lineWidth: 1)
                .overlay {
                    Rectangle().fill(.red.opacity(0.8)).frame(width: 1.5).rotationEffect(.degrees(45))
                }
                .clipShape(Circle())
        } else {
            Circle()
                .fill(Color(nsColor: DesignColor.base(token)))
                .overlay { Circle().strokeBorder(.black.opacity(0.08), lineWidth: 0.5) }
        }
    }
}

/// A row of choices on a glass capsule, the chosen one on an accent thumb, like `GlassTabs`.
private struct ChoiceRow<Value: Hashable, Preview: View>: View {
    let options: [Value]
    let selected: Value
    let help: (Value) -> String
    @ViewBuilder let preview: (Value) -> Preview
    let pick: (Value) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                let isSelected = option == selected
                Button { pick(option) } label: {
                    preview(option)
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                        .background {
                            if isSelected { Capsule().fill(Color.accentColor) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(help(option))
                .accessibilityLabel(help(option))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .liquidGlass(in: Capsule(), interactive: true)
    }
}

// MARK: Previews

private struct LinePreview: View {
    let width: Double
    var style: DesignStrokeStyle = .solid

    var body: some View {
        Canvas { context, size in
            var path = Path()
            path.move(to: CGPoint(x: 4, y: size.height / 2))
            path.addLine(to: CGPoint(x: size.width - 4, y: size.height / 2))
            let dash = DesignRenderer.dashPattern(style, width: width).map { $0 * 0.6 }
            context.stroke(path, with: .foreground, style: SwiftUI.StrokeStyle(lineWidth: width, lineCap: .round, dash: dash))
        }
        .frame(width: 30, height: 14)
    }
}

private struct SloppinessPreview: View {
    let level: Int

    var body: some View {
        Canvas { context, size in
            var path = Path()
            let steps = 24
            for i in 0...steps {
                let x = 3 + (size.width - 6) * CGFloat(i) / CGFloat(steps)
                let y = size.height / 2 + sin(CGFloat(i) * 0.9) * CGFloat(level) * 1.6
                if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(path, with: .foreground, style: SwiftUI.StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 30, height: 14)
    }
}

private struct FillPreview: View {
    let style: DesignFillStyle

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(x: 3, y: 2, width: size.width - 6, height: size.height - 4)
            let shape = Path(roundedRect: rect, cornerRadius: 3)
            switch style {
            case .solid:
                context.fill(shape, with: .foreground)
            case .hachure, .crossHatch:
                context.stroke(shape, with: .foreground, lineWidth: 1)
                var lines = Path()
                for offset in stride(from: -rect.height, through: rect.width, by: 4) {
                    lines.move(to: CGPoint(x: rect.minX + offset, y: rect.maxY))
                    lines.addLine(to: CGPoint(x: rect.minX + offset + rect.height, y: rect.minY))
                    if style == .crossHatch {
                        lines.move(to: CGPoint(x: rect.minX + offset, y: rect.minY))
                        lines.addLine(to: CGPoint(x: rect.minX + offset + rect.height, y: rect.maxY))
                    }
                }
                context.clip(to: shape)
                context.stroke(lines, with: .foreground, lineWidth: 0.8)
            }
        }
        .frame(width: 28, height: 16)
    }
}

private struct EdgePreview: View {
    let rounded: Bool

    var body: some View {
        Canvas { context, size in
            var path = Path()
            path.move(to: CGPoint(x: 6, y: size.height - 2))
            if rounded {
                path.addLine(to: CGPoint(x: 6, y: 8))
                path.addQuadCurve(to: CGPoint(x: 12, y: 2), control: CGPoint(x: 6, y: 2))
            } else {
                path.addLine(to: CGPoint(x: 6, y: 2))
            }
            path.addLine(to: CGPoint(x: size.width - 4, y: 2))
            context.stroke(path, with: .foreground, style: SwiftUI.StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 24, height: 16)
    }
}

private struct ArrowStylePreview: View {
    let style: ArrowStyle

    var body: some View {
        Canvas { context, size in
            var path = Path()
            let start = CGPoint(x: 3, y: size.height - 3), end = CGPoint(x: size.width - 3, y: 3)
            path.move(to: start)
            switch style {
            case .straight: path.addLine(to: end)
            case .curved: path.addQuadCurve(to: end, control: CGPoint(x: start.x + 2, y: end.y))
            case .elbow:
                path.addLine(to: CGPoint(x: size.width / 2, y: start.y))
                path.addLine(to: CGPoint(x: size.width / 2, y: end.y))
                path.addLine(to: end)
            }
            context.stroke(path, with: .foreground, style: SwiftUI.StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 26, height: 16)
    }
}

/// Picks an arrowhead for one end, each shown as drawn.
private struct ArrowheadMenu: View {
    let isStart: Bool
    let selected: Arrowhead
    let pick: (Arrowhead) -> Void

    private static let groups: [[Arrowhead]] = [
        [.none, .arrow, .triangle, .triangleOutline, .bar],
        [.diamond, .diamondOutline, .dot, .circle],
        [.one, .many, .oneOrMany, .zeroOrOne, .zeroOrMany],
    ]

    var body: some View {
        Menu {
            ForEach(Array(Self.groups.enumerated()), id: \.offset) { index, group in
                if index > 0 { Divider() }
                ForEach(group, id: \.self) { head in
                    Button { pick(head) } label: {
                        Label { Text(Self.title(head)) } icon: { Image(nsImage: Self.image(head, isStart: isStart)) }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(isStart ? "Start" : "End").font(.caption)
                Image(nsImage: Self.image(selected, isStart: isStart))
            }
        }
        .glassMenu()
        .controlSize(.small)
        .help(isStart ? "Start arrowhead: \(Self.title(selected))" : "End arrowhead: \(Self.title(selected))")
    }

    static func title(_ head: Arrowhead) -> String {
        switch head {
        case .none: "None"
        case .arrow: "Arrow"
        case .triangle: "Triangle"
        case .triangleOutline: "Triangle Outline (Inheritance)"
        case .diamond: "Diamond (Composition)"
        case .diamondOutline: "Diamond Outline (Aggregation)"
        case .dot: "Dot"
        case .circle: "Circle"
        case .bar: "Bar"
        case .one: "One"
        case .many: "Many"
        case .oneOrMany: "One or Many"
        case .zeroOrOne: "Zero or One"
        case .zeroOrMany: "Zero or Many"
        }
    }

    /// A short line ending in the head, as a template image that takes the menu's text color.
    static func image(_ head: Arrowhead, isStart: Bool) -> NSImage {
        let key = "\(head.rawValue)-\(isStart)"
        if let cached = cache[key] { return cached }
        let size = NSSize(width: 34, height: 14)
        let image = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let y = size.height / 2
            let tip = CGPoint(x: isStart ? 3 : size.width - 3, y: y)
            let tail = CGPoint(x: isStart ? size.width - 3 : 3, y: y)
            context.setStrokeColor(NSColor.black.cgColor)
            context.setFillColor(NSColor.black.cgColor)
            context.setLineWidth(1.3)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.move(to: tail)
            context.addLine(to: tip)
            context.strokePath()
            let parts = DesignRenderer.arrowheadPaths(head, tip: tip, direction: CGPoint(x: isStart ? -1 : 1, y: 0), size: 9)
            for path in parts.filled {
                context.addPath(path)
                context.fillPath()
            }
            for path in parts.knockedOut {
                context.addPath(path)
                context.setBlendMode(.clear)
                context.fillPath()
                context.setBlendMode(.normal)
            }
            for path in parts.stroked {
                context.addPath(path)
                context.strokePath()
            }
            return true
        }
        image.isTemplate = true
        cache[key] = image
        return image
    }

    private static var cache: [String: NSImage] = [:]
}

/// Links the selection to a work item or a module of the project; ⌘-click on the canvas opens it.
private struct DesignLinkMenu: View {
    let model: AppModel
    let editor: DesignEditor
    let projectID: String

    var body: some View {
        let link = editor.selectedElements.first?.link
        Menu {
            Menu("Work Item") {
                let tasks = model.tasks(forProject: projectID).sorted { a, b in
                    (a.status == .done ? 1 : 0, -a.number) < (b.status == .done ? 1 : 0, -b.number)
                }
                ForEach(tasks.prefix(40), id: \.id) { task in
                    Button("\(model.identifier(of: task)) \(task.title)") {
                        editor.setLink(NoteReference(kind: .task, id: task.id).address)
                    }
                }
            }
            Menu("Module") {
                ForEach(model.modules(forProject: projectID), id: \.id) { module in
                    Button(module.name) { editor.setLink(NoteReference(kind: .module, id: module.id).address) }
                }
            }
            if link != nil {
                Divider()
                Button("Open Link") { if let link { model.openDesignLink(link) } }
                Button("Remove Link") { editor.setLink(nil) }
            }
        } label: {
            Label(title(link), systemImage: "link")
        }
        .glassMenu()
        .controlSize(.small)
        .help("Link to a work item or module; ⌘-click the shape to open it")
    }

    private func title(_ link: String?) -> String {
        guard let link, let url = URL(string: link), let reference = NoteReference(url: url) else { return "Add Link" }
        switch reference.kind {
        case .task:
            for project in model.projects {
                if let task = model.tasks(forProject: project.id).first(where: { $0.id == reference.id }) { return model.identifier(of: task) }
            }
            return "Work item"
        case .module:
            return model.modules(forProject: projectID).first { $0.id == reference.id }?.name ?? "Module"
        }
    }
}
