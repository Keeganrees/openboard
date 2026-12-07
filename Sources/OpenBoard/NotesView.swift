import OpenBoardCore
import SwiftUI

/// The Notes tab: the open note, or every note of the project as cards.
struct NotesView: View {
    let model: AppModel
    let project: Project

    var body: some View {
        if let note = model.selectedNote {
            NoteEditor(model: model, note: note)
        } else {
            NotesList(model: model, project: project)
        }
    }
}

private struct NotesList: View {
    let model: AppModel
    let project: Project

    var body: some View {
        let notes = model.notes(forProject: project.id)
        if notes.isEmpty {
            ContentUnavailableView {
                Label("No Notes Yet", systemImage: "note.text")
            } description: {
                Text("Write plans, meeting notes, and ideas. The first heading is the note’s title. Type # to link a work item, / to link a module, and /// to start a code block. Paste pictures straight in.")
            } actions: {
                Button("New Note") { model.createNote(in: project) }
                    .glassButton(prominent: true)
            }
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 380), spacing: 16)], spacing: 16) {
                    ForEach(notes, id: \.id) { note in
                        NoteCard(note: note)
                            .onTapGesture { model.open(note) }
                            .contextMenu { NoteMenuItems(model: model, note: note) }
                    }
                }
                .padding(24)
            }
        }
    }
}

private struct NoteCard: View {
    let note: Note

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(note.title).font(.headline).lineLimit(1)
            } icon: {
                Image(systemName: "doc.text").foregroundStyle(.tint)
            }
            Text(preview.isEmpty ? "Empty note" : preview)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(3, reservesSpace: true)
            Text(Date(timeIntervalSince1970: Double(note.updatedAt) / 1000), format: .relative(presentation: .named))
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// The text after the title, without Markdown marks; references show their labels.
    private var preview: String {
        var lines = note.body.components(separatedBy: .newlines)
        if let title = lines.firstIndex(where: { $0.hasPrefix("# ") || $0 == "#" }) { lines.remove(at: title) }
        let text = lines
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("```") && !$0.hasPrefix("![](\(NoteImages.address)") }
            .joined(separator: " ")
        return text
            .replacingOccurrences(of: #"\[([^\]\n]+)\]\([^)\s]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"(^|\s)(#{1,6}|[-*+]( \[[ xX]\])?|>|\d+[.)])\s+"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\*\*|__|~~|`"#, with: "", options: .regularExpression)
    }
}

/// Open and Delete, for a note's right-click menu in the sidebar and on its card.
struct NoteMenuItems: View {
    let model: AppModel
    let note: Note

    var body: some View {
        Button("Open") { model.open(note) }
        Divider()
        Button("Delete Note…") { model.notePendingDeletion = note }
    }
}

/// One note, edited like work item notes (Live Preview), with `#` and `/` to link work items and
/// modules. Typing saves after a short pause, when the editor loses the keyboard, and when another
/// note opens.
private struct NoteEditor: View {
    let model: AppModel
    let note: Note
    @ViewState private var draft: String
    @ViewState private var pendingSave: Task<Void, Never>?
    @ViewState private var completer = ReferenceCompleter()
    @AppStorage(SettingKey.noteZoom) private var zoom = 1.0
    /// Short, so the sidebar's title follows the `# ` line while you type it.
    private static let typingPause = Duration.milliseconds(600)

    init(model: AppModel, note: Note) {
        self.model = model
        self.note = note
        _draft = State(initialValue: note.body)
    }

    var body: some View {
        ScrollView {
            MarkdownEditor(
                text: $draft, titlePlaceholder: "Untitled", scale: .document.zoomed(zoom), completer: completer,
                images: model.noteImages(forProject: note.projectId)
            ) { isFocused in
                if !isFocused { save() }
            }
            .overlay(alignment: .topLeading) { ReferencePopup(completer: completer) }
            // Wider as the text grows, so a zoomed line holds about as many words.
            .frame(maxWidth: 760 * zoom, alignment: .topLeading)
            .padding(.horizontal, 48)
            .padding(.top, 32)
            // Room under the last line for the `#` and `/` list.
            .padding(.bottom, 320)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.automatic)
        .onAppear(perform: connectCompleter)
        .onChange(of: draft) { saveAfterPause() }
        .onChange(of: note) { old, new in
            if old.id != new.id {
                // Another note opened: save this one's typing, then show the new one.
                save(old.id, body: draft)
                draft = new.body
                completer.query = nil
                connectCompleter()
            } else if draft == old.body, new.body != old.body {
                // Changed elsewhere (an import) while nothing here was unsaved.
                draft = new.body
            }
        }
        .onDisappear { save() }
        .task(id: note.id) {
            guard model.focusingNoteID == note.id else { return }
            model.focusingNoteID = nil
            // The editor must be in the window before it can take the keyboard.
            try? await Task.sleep(for: .milliseconds(150))
            completer.focusTitle()
        }
    }

    private func connectCompleter() {
        let projectID = note.projectId
        completer.suggest = { [model] kind, query in
            model.referenceChoices(kind, matching: query, inProject: projectID)
        }
        completer.open = { [model] reference in model.openReference(reference) }
    }

    private func saveAfterPause() {
        pendingSave?.cancel()
        let id = note.id, body = draft
        pendingSave = Task {
            try? await Task.sleep(for: Self.typingPause)
            guard !Task.isCancelled else { return }
            model.saveNote(id, body: body)
        }
    }

    private func save() {
        save(note.id, body: draft)
    }

    private func save(_ id: String, body: String) {
        pendingSave?.cancel()
        pendingSave = nil
        model.saveNote(id, body: body)
    }
}

/// The header's controls on the Notes tab: the text style of the line being edited, delete, and New Note.
struct NoteActions: View {
    let model: AppModel
    let project: Project

    var body: some View {
        HStack(spacing: 10) {
            if let note = model.selectedNote {
                Menu {
                    TextStyleItems(showsShortcuts: false)
                    Divider()
                    CodeBlockItems(showsShortcuts: false)
                } label: {
                    Label("Text Style", systemImage: "textformat.size")
                }
                .glassMenu()
                .help("Title, heading, subheading, body text, or a code block for the line being edited")
                Button {
                    model.notePendingDeletion = note
                } label: {
                    Image(systemName: "trash")
                }
                .glassButton(circle: true)
                .help("Delete Note…")
            }
            Button("New Note") { model.createNote(in: project) }
                .glassButton(prominent: true)
                .help("New Note (⌃⌘N)")
        }
    }
}

/// Title, Heading, Subheading, and Body: Markdown `#`, `##`, `###`, or none on the line being edited.
struct TextStyleItems: View {
    /// The menu bar's Format menu owns the shortcuts; the header's menu only lists the styles.
    var showsShortcuts = true

    static let styles: [(title: String, level: Int, key: KeyEquivalent)] = [
        ("Title", 1, "1"), ("Heading", 2, "2"), ("Subheading", 3, "3"), ("Body", 0, "0"),
    ]

    var body: some View {
        ForEach(Self.styles, id: \.level) { style in
            if showsShortcuts {
                Button(style.title) { MarkdownTextView.applyHeading(style.level) }
                    .keyboardShortcut(style.key, modifiers: [.command, .option])
            } else {
                Button(style.title) { MarkdownTextView.applyHeading(style.level) }
            }
        }
    }
}

/// Code Block and Paste as Code Block, for the Format menu and the note header's menu.
struct CodeBlockItems: View {
    /// The menu bar's Format menu owns the shortcuts; the header's menu only lists the items.
    var showsShortcuts = true

    var body: some View {
        if showsShortcuts {
            Button("Code Block") { MarkdownTextView.insertCodeBlock() }
                .keyboardShortcut("c", modifiers: [.command, .option])
            Button("Paste as Code Block") { MarkdownTextView.pasteAsCodeBlock() }
                .keyboardShortcut("v", modifiers: [.command, .option])
        } else {
            Button("Code Block") { MarkdownTextView.insertCodeBlock() }
            Button("Paste as Code Block") { MarkdownTextView.pasteAsCodeBlock() }
        }
    }
}

// MARK: Sidebar

/// Notes in a project's sidebar page, under Designs: a Notes row that opens the list, with + to add
/// one, and every note indented under it. The row's chevron folds the list.
struct NotesSidebarSection: View {
    let model: AppModel
    let project: Project

    private var isOpen: Bool {
        model.destination == .project(project.id) && model.projectTab == .notes
    }

    var body: some View {
        let notes = model.notes(forProject: project.id)
        SidebarFolder(
            id: "notes",
            title: ProjectTab.notes.title,
            symbol: ProjectTab.notes.symbol,
            isSelected: isOpen && model.selectedNoteID == nil,
            addTitle: "New Note",
            addHelp: "New Note (⌃⌘N)",
            hasItems: !notes.isEmpty,
            open: {
                model.destination = .project(project.id)
                model.projectTab = .notes
                model.selectedNoteID = nil
            },
            add: { model.createNote(in: project) }
        ) {
            ForEach(notes, id: \.id) { note in
                SidebarRow(title: note.title, symbol: "doc.text", isSelected: isOpen && model.selectedNoteID == note.id) {
                    model.open(note)
                }
                .contextMenu { NoteMenuItems(model: model, note: note) }
            }
        }
    }
}

/// A sidebar row that opens a list, with + to add to it while the pointer is over the row, and its
/// items indented under it on a guide line. The chevron folds the items (remembered by `id`).
struct SidebarFolder<Items: View>: View {
    let id: String
    let title: String
    let symbol: String
    let isSelected: Bool
    let addTitle: String
    let addHelp: String
    let hasItems: Bool
    let open: () -> Void
    let add: () -> Void
    @ViewBuilder let items: () -> Items
    @AppStorage(SettingKey.foldedSidebarSections) private var folded = ""

    private var isFolded: Bool {
        folded.split(separator: ",").contains { $0 == id }
    }

    var body: some View {
        SidebarRow(
            title: title,
            symbol: symbol,
            isSelected: isSelected,
            trailing: { isHovered in AnyView(accessories(isHovered: isHovered)) },
            action: open
        )
        .contextMenu {
            Button(addTitle, action: add)
        }
        if !isFolded && hasItems {
            VStack(alignment: .leading, spacing: 1) {
                items()
            }
            .padding(.leading, 18)
            // A guide line down the indent, under the row's icon.
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(.quaternary)
                    .frame(width: 1)
                    .padding(.leading, 16)
                    .padding(.vertical, 4)
            }
        }
    }

    @ViewBuilder
    private func accessories(isHovered: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
                .onTapGesture(perform: add)
                .help(addHelp)
                .accessibilityLabel(addTitle)
                .accessibilityAddTraits(.isButton)
                .opacity(isHovered ? 1 : 0)
            if hasItems {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isFolded ? 0 : 90))
                    .frame(width: 14, height: 18)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: toggleFold)
                    .help(isFolded ? "Show \(title)" : "Hide \(title)")
                    .accessibilityLabel(isFolded ? "Show \(title)" : "Hide \(title)")
                    .accessibilityAddTraits(.isButton)
            }
        }
    }

    private func toggleFold() {
        var names = Set(folded.split(separator: ",").map(String.init))
        if isFolded { names.remove(id) } else { names.insert(id) }
        withAnimation(.snappy(duration: 0.2)) { folded = names.sorted().joined(separator: ",") }
    }
}
