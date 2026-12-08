import AppKit
import Foundation
import OpenBoardCore

/// Project designs: whiteboards for architecture, entity relation, and UML diagrams.
extension AppModel {
    func designs(forProject projectID: String) -> [Design] {
        designsByProject[projectID] ?? []
    }

    var selectedDesign: Design? {
        guard let project = selectedProject, let selectedDesignID else { return nil }
        return designs(forProject: project.id).first { $0.id == selectedDesignID }
    }

    /// Designs of every active project. Runs after every reload, like the notes.
    func reloadDesigns() {
        var loaded: [String: [Design]] = [:]
        for project in projects {
            let designs = (try? store.designs(projectId: project.id)) ?? []
            if !designs.isEmpty { loaded[project.id] = designs }
        }
        replaceDesignsLocally(loaded)
    }

    /// Adds an empty design to the project, opens it, and puts its name up for renaming.
    func createDesign(in project: Project) {
        let names = Set(designs(forProject: project.id).map(\.name))
        var name = "Untitled Design"
        var number = 2
        while names.contains(name) {
            name = "Untitled Design \(number)"
            number += 1
        }
        guard let design = attempt({ try store.createDesign(projectId: project.id, name: name) }) else { return }
        reloadDesigns()
        open(design)
        renamingDesignID = design.id
    }

    func open(_ design: Design) {
        destination = .project(design.projectId)
        projectTab = .designs
        selectedDesignID = design.id
    }

    /// Saves the canvas. The store only writes when the scene changed.
    func saveDesignScene(_ designID: String, scene: String) {
        // A deleted design's canvas still saves as it closes.
        guard designsByProject.values.contains(where: { $0.contains { $0.id == designID } }) else { return }
        guard let saved = attempt({ try store.updateDesignScene(id: designID, scene: scene) }) else { return }
        replaceLocally(saved)
    }

    func renameDesign(_ design: Design, to name: String) {
        renamingDesignID = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != design.name else { return }
        guard let saved = attempt({ try store.renameDesign(id: design.id, name: trimmed) }) else { return }
        replaceLocally(saved)
    }

    func duplicateDesign(_ design: Design) {
        guard let copy = attempt({ try store.duplicateDesign(id: design.id) }) else { return }
        reloadDesigns()
        open(copy)
    }

    func deleteDesign(_ design: Design) {
        attempt { try store.deleteDesign(id: design.id) }
        if selectedDesignID == design.id { selectedDesignID = nil }
        reloadDesigns()
    }

    /// Opens what a design element links to: a work item, a module, or a web page.
    func openDesignLink(_ link: String) {
        guard let url = URL(string: link) else { return }
        if let reference = NoteReference(url: url) {
            openReference(reference)
        } else if url.scheme == "http" || url.scheme == "https" {
            NSWorkspace.shared.open(url)
        }
    }
}
