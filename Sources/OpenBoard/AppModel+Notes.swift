import Foundation
import OpenBoardCore

/// Project notes, and the work items and modules a note links to with `#` and `/`.
extension AppModel {
    func notes(forProject projectID: String) -> [Note] {
        notesByProject[projectID] ?? []
    }

    var selectedNote: Note? {
        guard let project = selectedProject, let selectedNoteID else { return nil }
        return notes(forProject: project.id).first { $0.id == selectedNoteID }
    }

    /// The sizes View › Zoom In and Zoom Out step through on project notes.
    static let noteZoomSteps: [Double] = [0.75, 0.85, 1, 1.15, 1.3, 1.5, 1.75, 2]

    /// Project notes' text size, 1 for actual size (the editor reads it with `@AppStorage`).
    var noteZoom: Double {
        get { defaults.double(forKey: SettingKey.noteZoom) }
        set { defaults.set(newValue, forKey: SettingKey.noteZoom) }
    }

    /// The next zoom step up (`1`) or down (`-1`), `nil` at the end; `0` is actual size.
    func noteZoomStep(_ direction: Int) -> Double? {
        let zoom = noteZoom
        switch direction {
        case 0: return zoom == 1 ? nil : 1
        case 1...: return Self.noteZoomSteps.first { $0 > zoom + 0.001 }
        default: return Self.noteZoomSteps.last { $0 < zoom - 0.001 }
        }
    }

    func zoomNotes(_ direction: Int) {
        if let step = noteZoomStep(direction) { noteZoom = step }
    }

    /// Notes of every active project. Runs after every reload, like the pins.
    func reloadNotes() {
        var loaded: [String: [Note]] = [:]
        for project in projects {
            let notes = (try? store.notes(projectId: project.id)) ?? []
            if !notes.isEmpty { loaded[project.id] = notes }
        }
        replaceNotesLocally(loaded)
    }

    /// Adds an empty note to the project and opens it with the caret on its title line.
    func createNote(in project: Project) {
        guard let note = attempt({ try store.createNote(projectId: project.id, body: "# ") }) else { return }
        reloadNotes()
        focusingNoteID = note.id
        open(note)
    }

    func open(_ note: Note) {
        destination = .project(note.projectId)
        projectTab = .notes
        selectedNoteID = note.id
    }

    /// Saves typing in a note. The store only writes when the body changed.
    func saveNote(_ noteID: String, body: String) {
        // A deleted note's editor still saves as it closes.
        guard notesByProject.values.contains(where: { $0.contains { $0.id == noteID } }) else { return }
        guard let saved = attempt({ try store.updateNote(id: noteID, body: body) }) else { return }
        replaceLocally(saved)
    }

    func deleteNote(_ note: Note) {
        attempt { try store.deleteNote(id: note.id) }
        if selectedNoteID == note.id { selectedNoteID = nil }
        reloadNotes()
    }

    // MARK: References

    /// Work items of the note's project for `#`: id matches first, then title matches; open ones
    /// before done ones.
    func referenceTasks(matching query: String, inProject projectID: String, limit: Int = 8) -> [TaskItem] {
        let needle = query.lowercased()
        let tasks = tasks(forProject: projectID)
        func rank(_ task: TaskItem) -> Int? {
            guard !needle.isEmpty else { return 2 }
            let id = identifier(of: task).lowercased()
            if id == needle || "\(task.number)" == needle { return 0 }
            if id.hasPrefix(needle) || "\(task.number)".hasPrefix(needle) { return 1 }
            let title = task.title.lowercased()
            if title.hasPrefix(needle) { return 2 }
            if title.contains(needle) { return 3 }
            return nil
        }
        return tasks
            .compactMap { task in rank(task).map { (task, $0) } }
            .sorted { a, b in
                if a.1 != b.1 { return a.1 < b.1 }
                let aDone = a.0.status == .done, bDone = b.0.status == .done
                if aDone != bDone { return !aDone }
                return a.0.number > b.0.number
            }
            .prefix(limit)
            .map(\.0)
    }

    /// Modules of the note's project for `/`, names starting with the query first.
    func referenceModules(matching query: String, inProject projectID: String, limit: Int = 8) -> [Module] {
        let needle = query.lowercased()
        let modules = modules(forProject: projectID)
        guard !needle.isEmpty else { return Array(modules.prefix(limit)) }
        let starting = modules.filter { $0.name.lowercased().hasPrefix(needle) }
        let containing = modules.filter { !$0.name.lowercased().hasPrefix(needle) && $0.name.lowercased().contains(needle) }
        return Array((starting + containing).prefix(limit))
    }

    /// Opens what a reference in a note points at: a work item in its board's panel, or a module's
    /// work items.
    func openReference(_ reference: NoteReference) {
        switch reference.kind {
        case .task:
            for project in projects {
                if let task = tasks(forProject: project.id).first(where: { $0.id == reference.id }) {
                    open(task)
                    return
                }
            }
            errorMessage = "This work item was deleted or archived."
        case .module:
            for project in projects {
                if let module = modules(forProject: project.id).first(where: { $0.id == reference.id }) {
                    destination = .project(project.id)
                    showWorkItems(module: module)
                    return
                }
            }
            errorMessage = "This module was deleted."
        }
    }
}
