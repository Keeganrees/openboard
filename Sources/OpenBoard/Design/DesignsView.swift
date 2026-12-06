import AppKit
import OpenBoardCore
import SwiftUI

/// The Designs tab: the open design, or every design of the project as cards.
struct DesignsView: View {
    let model: AppModel
    let project: Project

    var body: some View {
        if let design = model.selectedDesign {
            DesignWorkspace(model: model, design: design)
                .id(design.id)
        } else {
            DesignsList(model: model, project: project)
        }
    }
}

// MARK: List

private struct DesignsList: View {
    let model: AppModel
    let project: Project

    var body: some View {
        let designs = model.designs(forProject: project.id)
        if designs.isEmpty {
            ContentUnavailableView {
                Label("No Designs Yet", systemImage: ProjectTab.designs.symbol)
            } description: {
                Text("Sketch architecture, entity relation, and UML diagrams with shapes, arrows that stay connected, and text.")
            } actions: {
                Button("New Design") { model.createDesign(in: project) }
                    .glassButton(prominent: true)
            }
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 240, maximum: 360), spacing: 16)], spacing: 16) {
                    ForEach(designs, id: \.id) { design in
                        DesignCard(design: design)
                            .onTapGesture { model.open(design) }
                            .contextMenu { DesignMenuItems(model: model, design: design) }
                    }
                }
                .padding(24)
            }
        }
    }
}

private struct DesignCard: View {
    let design: Design
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(10)
                } else {
                    Image(systemName: ProjectTab.designs.symbol)
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 140)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(design.name).font(.headline).lineLimit(1)
                Text(Date(timeIntervalSince1970: Double(design.updatedAt) / 1000), format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var thumbnail: NSImage? {
        let dark = colorScheme == .dark
        let key = "\(design.id)-\(design.updatedAt)-\(dark)" as NSString
        if let cached = Self.cache.object(forKey: key) { return cached }
        let scene = DesignScene.decode(design.scene)
        guard !scene.elements.isEmpty,
              let image = DesignRenderer.thumbnail(of: scene.elements, images: DesignImages(files: scene.files), size: CGSize(width: 320, height: 140),
                                                   appearance: NSAppearance(named: dark ? .darkAqua : .aqua)) else { return nil }
        Self.cache.setObject(image, forKey: key)
        return image
    }

    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 60
        return cache
    }()
}

/// Open, Rename, Duplicate, and Delete, for a design's right-click menu in the sidebar and on its card.
struct DesignMenuItems: View {
    let model: AppModel
    let design: Design

    var body: some View {
        Button("Open") { model.open(design) }
        Button("Rename") {
            model.open(design)
            model.renamingDesignID = design.id
        }
        Button("Duplicate") { model.duplicateDesign(design) }
        Divider()
        Button("Delete Design…") { model.designPendingDeletion = design }
    }
}

// MARK: Workspace

/// One design: the canvas with the toolbar above, the style panel at the left, and zoom and undo
/// at the bottom. Changes save 0.6 s after the last one, and when the design closes.
private struct DesignWorkspace: View {
    let model: AppModel
    let design: Design
    @ViewState private var editor: DesignEditor?
    @ViewState private var pendingSave: Task<Void, Never>?
    @ViewState private var lastSaved = ""

    var body: some View {
        ZStack {
            if let editor {
                DesignCanvas(editor: editor)
                DesignOverlays(model: model, editor: editor, design: design)
            }
        }
        .onAppear(perform: makeEditor)
        .onDisappear(perform: flush)
        .onChange(of: design.scene) { _, scene in
            // Changed elsewhere (an import) while nothing here was waiting to save.
            if scene != lastSaved, pendingSave == nil {
                lastSaved = scene
                editor?.replaceScene(DesignScene.decode(scene))
            }
        }
    }

    private func makeEditor() {
        guard editor == nil else { return }
        let editor = DesignEditor(designID: design.id, scene: DesignScene.decode(design.scene))
        lastSaved = design.scene
        let id = design.id
        editor.onCommit = { [model] scene in
            pendingSave?.cancel()
            pendingSave = Task {
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                let json = scene.encoded()
                lastSaved = json
                pendingSave = nil
                model.saveDesignScene(id, scene: json)
            }
        }
        editor.onOpenLink = { [model] link in model.openDesignLink(link) }
        self.editor = editor
        DesignWorkspace.active = editor
    }

    private func flush() {
        guard let editor, pendingSave != nil else { return }
        pendingSave?.cancel()
        pendingSave = nil
        let json = editor.scene.encoded()
        lastSaved = json
        model.saveDesignScene(design.id, scene: json)
    }

    /// The editor of the design on screen, for the menus and the header.
    static weak var active: DesignEditor?
}

private struct DesignOverlays: View {
    let model: AppModel
    let editor: DesignEditor
    let design: Design

    private var showsStyle: Bool {
        !editor.selection.isEmpty || ![.selection, .hand, .eraser, .image].contains(editor.tool)
    }

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 8) {
                DesignToolbar(editor: editor)
                if let hint = editor.tool.hint, editor.selection.isEmpty {
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .liquidGlass(in: Capsule())
                        .allowsHitTesting(false)
                }
            }
            .padding(.top, 12)
            .frame(maxWidth: .infinity)

            HStack(alignment: .top) {
                if showsStyle {
                    DesignStylePanel(model: model, editor: editor, projectID: design.projectId)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 64)
            .padding(.leading, 12)
            .padding(.bottom, 60)

            VStack {
                Spacer()
                HStack(spacing: 10) {
                    DesignZoomControls(editor: editor)
                    DesignUndoControls(editor: editor)
                    Spacer()
                }
                .padding(12)
            }
        }
        .animation(.snappy(duration: 0.2), value: showsStyle)
    }
}

// MARK: Toolbar

private struct DesignToolbar: View {
    let editor: DesignEditor
    @ViewState private var isShowingLibrary = false

    var body: some View {
        HStack(spacing: 2) {
            choice(isSelected: editor.isToolLocked, symbol: editor.isToolLocked ? "lock.fill" : "lock.open",
                   help: "Keep the tool after drawing — Q") { editor.isToolLocked.toggle() }
            Divider().frame(height: 18).padding(.horizontal, 3)
            ForEach(DesignTool.shown) { tool in
                choice(isSelected: editor.tool == tool, symbol: tool.symbol, badge: tool.keys.first { $0.isNumber }, help: tool.help) {
                    if tool == .image { editor.chooseImage() } else { editor.tool = tool }
                }
            }
            Divider().frame(height: 18).padding(.horizontal, 3)
            choice(isSelected: isShowingLibrary, symbol: "books.vertical", help: "Library: architecture, entity relation, and UML shapes") {
                isShowingLibrary.toggle()
            }
            .appKitPopover(isPresented: $isShowingLibrary, arrowEdge: .bottom) {
                DesignLibraryPanel(editor: editor) { isShowingLibrary = false }
            }
        }
        .padding(3)
        .liquidGlass(in: Capsule(), interactive: true)
    }

    private func choice(isSelected: Bool, symbol: String, badge: Character? = nil, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .frame(width: 32, height: 28)
                .overlay(alignment: .bottomTrailing) {
                    if let badge {
                        Text(String(badge))
                            .font(.system(size: 7.5, weight: .semibold))
                            .foregroundStyle(isSelected ? Color.white.opacity(0.8) : Color.secondary)
                            .padding(.trailing, 3)
                            .padding(.bottom, 1)
                    }
                }
                .background {
                    if isSelected { Capsule().fill(Color.accentColor) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: Library

private struct DesignLibraryPanel: View {
    let editor: DesignEditor
    let close: () -> Void
    @ViewState private var sections = DesignLibrary.sections
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(section.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(92), spacing: 8), count: 4), spacing: 8) {
                            ForEach(section.items) { item in
                                tile(item)
                            }
                        }
                    }
                }
                Text("Select shapes and choose Add to Library from their right-click menu to keep them here.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
        }
        .frame(width: 420, height: 460)
    }

    private func tile(_ item: DesignLibrary.Item) -> some View {
        Button {
            editor.insert(item.elements, files: item.files)
            close()
        } label: {
            VStack(spacing: 4) {
                Group {
                    if let preview = DesignLibrary.preview(item, appearance: NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)) {
                        Image(nsImage: preview).resizable().aspectRatio(contentMode: .fit)
                    } else {
                        Image(systemName: "square.dashed").foregroundStyle(.tertiary)
                    }
                }
                .frame(width: 80, height: 54)
                Text(item.name)
                    .font(.caption)
                    .lineLimit(1)
            }
            .frame(width: 92, height: 84)
            .liquidGlass(in: RoundedRectangle(cornerRadius: 10, style: .continuous), interactive: true)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("Insert \(item.name)")
        .contextMenu {
            if item.isSaved {
                Button("Remove from Library") {
                    DesignLibrary.remove(item)
                    sections = DesignLibrary.sections
                }
            }
        }
    }
}

// MARK: Bottom controls

private struct DesignZoomControls: View {
    let editor: DesignEditor

    var body: some View {
        HStack(spacing: 0) {
            Button { editor.zoomOut() } label: { Image(systemName: "minus").frame(width: 28, height: 26) }
                .help("Zoom Out (⌘-)")
            Button { editor.resetZoom() } label: {
                Text("\(Int((editor.zoom * 100).rounded())) %")
                    .monospacedDigit()
                    .frame(minWidth: 52, minHeight: 26)
            }
            .help("Actual Size (⇧⌘0)")
            Button { editor.zoomIn() } label: { Image(systemName: "plus").frame(width: 28, height: 26) }
                .help("Zoom In (⌘=)")
            Divider().frame(height: 16)
            Button { editor.zoomToFit() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 30, height: 26) }
                .help("Zoom to Fit (⇧1)")
        }
        .font(.callout.weight(.medium))
        .buttonStyle(.plain)
        .contentShape(Capsule())
        .padding(.horizontal, 4)
        .liquidGlass(in: Capsule(), interactive: true)
    }
}

private struct DesignUndoControls: View {
    let editor: DesignEditor

    var body: some View {
        HStack(spacing: 0) {
            Button { editor.undo() } label: { Image(systemName: "arrow.uturn.backward").frame(width: 32, height: 26) }
                .disabled(!editor.canUndo)
                .help("Undo (⌘Z)")
            Button { editor.redo() } label: { Image(systemName: "arrow.uturn.forward").frame(width: 32, height: 26) }
                .disabled(!editor.canRedo)
                .help("Redo (⇧⌘Z)")
        }
        .font(.callout.weight(.medium))
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .liquidGlass(in: Capsule(), interactive: true)
    }
}

// MARK: Header

/// The header's controls on the Designs tab: export, delete, and New Design.
struct DesignActions: View {
    let model: AppModel
    let project: Project

    var body: some View {
        HStack(spacing: 10) {
            if let design = model.selectedDesign {
                Menu {
                    Button("Export as PNG…") { if let editor = DesignWorkspace.current { DesignExport.savePNG(editor, name: design.name, model: model) } }
                    Button("Export as SVG…") { if let editor = DesignWorkspace.current { DesignExport.saveSVG(editor, name: design.name, model: model) } }
                    Divider()
                    Button("Copy as PNG") { if let editor = DesignWorkspace.current { DesignExport.copyPNG(editor) } }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .glassMenu()
                .help("Export the design as a picture")
                Button {
                    model.designPendingDeletion = design
                } label: {
                    Image(systemName: "trash")
                }
                .glassButton(circle: true)
                .help("Delete Design…")
            }
            Button("New Design") { model.createDesign(in: project) }
                .glassButton(prominent: true)
                .help("New Design (⌃⌘D)")
        }
    }
}

extension DesignWorkspace {
    /// The editor on screen, if any.
    static var current: DesignEditor? { DesignCanvasView.current?.editor ?? active }
}

/// The open design's name in the page's header, a field while renaming.
struct DesignTitle: View {
    let model: AppModel
    let design: Design
    @ViewState private var name = ""

    var body: some View {
        if model.renamingDesignID == design.id {
            PlainTextField(placeholder: "Design name", text: $name, font: .systemFont(ofSize: 13), focusesOnAppear: true,
                           onSubmit: { model.renameDesign(design, to: name) },
                           onCancel: { model.renamingDesignID = nil },
                           onEndEditing: { if model.renamingDesignID == design.id { model.renameDesign(design, to: name) } })
                .frame(width: 220)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .liquidGlass(in: Capsule())
                .onAppear { name = design.name }
        } else {
            Text(design.name)
                .font(.system(size: 13))
                .lineLimit(1)
                .onTapGesture(count: 2) { model.renamingDesignID = design.id }
                .help("Double-click to rename")
        }
    }
}

// MARK: Sidebar

/// Designs in a project's sidebar page, above Notes: a Designs row that opens the list, with + to
/// add one, and every design indented under it. The row's chevron folds the list.
struct DesignsSidebarSection: View {
    let model: AppModel
    let project: Project

    private var isOpen: Bool {
        model.destination == .project(project.id) && model.projectTab == .designs
    }

    var body: some View {
        let designs = model.designs(forProject: project.id)
        SidebarFolder(
            id: "designs",
            title: ProjectTab.designs.title,
            symbol: ProjectTab.designs.symbol,
            isSelected: isOpen && model.selectedDesignID == nil,
            addTitle: "New Design",
            addHelp: "New Design (⌃⌘D)",
            hasItems: !designs.isEmpty,
            open: {
                model.destination = .project(project.id)
                model.projectTab = .designs
                model.selectedDesignID = nil
            },
            add: { model.createDesign(in: project) }
        ) {
            ForEach(designs, id: \.id) { design in
                SidebarRow(title: design.name, symbol: "rectangle.connected.to.line.below",
                           isSelected: isOpen && model.selectedDesignID == design.id) {
                    model.open(design)
                }
                .contextMenu { DesignMenuItems(model: model, design: design) }
            }
        }
    }
}
