import AppKit
import SwiftUI

/// The Design menu: tools, arranging, view, and export for the open design. Items that change the
/// selection work only while the canvas has the keyboard, so their shortcuts don't fire while typing
/// in a field.
struct DesignMenuCommands: View {
    let model: AppModel?

    /// The open design's editor, while its canvas is on screen and no text is being typed on it.
    private var editor: DesignEditor? { Self.openEditor(model) }

    static func openEditor(_ model: AppModel?) -> DesignEditor? {
        guard let model, model.projectTab == .designs, model.selectedDesign != nil,
              let editor = DesignCanvasView.current?.editor, editor.editingTextID == nil else { return nil }
        return editor
    }

    /// The editor, only while its canvas has the keyboard.
    private var focused: DesignEditor? {
        guard let editor, NSApp.keyWindow?.firstResponder is DesignCanvasView else { return nil }
        return editor
    }

    var body: some View {
        let editor = editor
        let focused = focused
        let hasSelection = !(focused?.selection.isEmpty ?? true)

        Menu("Tool") {
            ForEach(DesignTool.shown) { tool in
                Button("\(tool.title)  (\(tool.keys.map { String($0).uppercased() }.joined(separator: ", ")))") {
                    if tool == .image { editor?.chooseImage() } else { editor?.tool = tool }
                }
            }
        }
        .disabled(editor == nil)
        Button(editor?.isToolLocked == true ? "Release Tool After Drawing" : "Keep Tool After Drawing") { editor?.isToolLocked.toggle() }
            .disabled(editor == nil)
        Divider()
        Button("Duplicate") { focused?.duplicateSelection() }
            .keyboardShortcut("d")
            .disabled(!hasSelection)
        Button("Group") { focused?.group() }
            .keyboardShortcut("g")
            .disabled(!(focused?.canGroup ?? false))
        Button("Ungroup") { focused?.ungroup() }
            .keyboardShortcut("g", modifiers: [.command, .shift])
            .disabled(!(focused?.canUngroup ?? false))
        Button("Lock") { focused?.lockSelection() }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .disabled(!hasSelection)
        Button("Unlock All") { editor?.unlockAll() }
            .keyboardShortcut("l", modifiers: [.command, .shift, .option])
            .disabled(!(editor?.hasLocked ?? false))
        Divider()
        Button("Bring to Front") { focused?.move(.front) }
            .keyboardShortcut("]", modifiers: [.command, .shift])
            .disabled(!hasSelection)
        Button("Bring Forward") { focused?.move(.forward) }
            .keyboardShortcut("]", modifiers: [.command, .option])
            .disabled(!hasSelection)
        Button("Send Backward") { focused?.move(.backward) }
            .keyboardShortcut("[", modifiers: [.command, .option])
            .disabled(!hasSelection)
        Button("Send to Back") { focused?.move(.back) }
            .keyboardShortcut("[", modifiers: [.command, .shift])
            .disabled(!hasSelection)
        Menu("Align") {
            alignButton(.left, .leftArrow)
            alignButton(.centerX, nil)
            alignButton(.right, .rightArrow)
            Divider()
            alignButton(.top, .upArrow)
            alignButton(.centerY, nil)
            alignButton(.bottom, .downArrow)
            Divider()
            Button("Distribute Horizontally") { focused?.distribute(horizontally: true) }
                .disabled(!(focused?.canDistribute ?? false))
            Button("Distribute Vertically") { focused?.distribute(horizontally: false) }
                .disabled(!(focused?.canDistribute ?? false))
        }
        .disabled(!(focused?.canAlign ?? false))
        Button("Flip Horizontal") { focused?.flip(horizontally: true) }
            .keyboardShortcut("h", modifiers: [.command, .control])
            .disabled(!hasSelection)
        Button("Flip Vertical") { focused?.flip(horizontally: false) }
            .keyboardShortcut("v", modifiers: [.command, .control])
            .disabled(!hasSelection)
        Divider()
        Button(editor?.showsGrid == true ? "Hide Grid" : "Show Grid") { editor?.showsGrid.toggle() }
            .keyboardShortcut("'")
            .disabled(editor == nil)
        Button("Zoom to Fit") { editor?.zoomToFit() }
            .keyboardShortcut("1", modifiers: [.command, .shift])
            .disabled(editor == nil)
        Button("Zoom to Selection") { editor?.zoomToFit(selectionOnly: true) }
            .keyboardShortcut("2", modifiers: [.command, .shift])
            .disabled(editor?.selection.isEmpty ?? true)
        Divider()
        Button("Insert Image…") { editor?.chooseImage() }
            .keyboardShortcut("i", modifiers: [.command, .option])
            .disabled(editor == nil)
        Button("Add to Library") {
            if let focused { DesignLibrary.addToLibrary(focused.selectedElements, files: focused.scene.files) }
        }
        .keyboardShortcut("b", modifiers: [.command, .option])
        .disabled(!hasSelection)
        Divider()
        Button("Copy as PNG") { if let editor { DesignExport.copyPNG(editor) } }
            .keyboardShortcut("c", modifiers: [.command, .option, .shift])
            .disabled(editor == nil)
        Button("Export as PNG…") {
            if let editor, let model, let design = model.selectedDesign { DesignExport.savePNG(editor, name: design.name, model: model) }
        }
        .keyboardShortcut("e", modifiers: [.command, .option, .shift])
        .disabled(editor == nil)
        Button("Export as SVG…") {
            if let editor, let model, let design = model.selectedDesign { DesignExport.saveSVG(editor, name: design.name, model: model) }
        }
        .keyboardShortcut("s", modifiers: [.command, .option, .shift])
        .disabled(editor == nil)
    }

    @ViewBuilder
    private func alignButton(_ alignment: DesignAlignment, _ key: KeyEquivalent?) -> some View {
        if let key {
            Button(alignment.title) { focused?.align(alignment) }
                .keyboardShortcut(key, modifiers: [.command, .option, .control])
        } else {
            Button(alignment.title) { focused?.align(alignment) }
        }
    }
}

/// View › Zoom In, Zoom Out, and Actual Size: the open design's canvas, or the open note's text.
/// One set for both, since a disabled menu item still takes its shortcut from a later one.
struct ZoomCommands: View {
    let model: AppModel?

    var body: some View {
        let design = DesignMenuCommands.openEditor(model)
        let note = design == nil && model?.projectTab == .notes && model?.selectedNote != nil ? model : nil

        Button("Zoom In") { if let design { design.zoomIn() } else { note?.zoomNotes(1) } }
            .keyboardShortcut("=")
            .disabled(design == nil && note?.noteZoomStep(1) == nil)
        Button("Zoom Out") { if let design { design.zoomOut() } else { note?.zoomNotes(-1) } }
            .keyboardShortcut("-")
            .disabled(design == nil && note?.noteZoomStep(-1) == nil)
        Button("Actual Size") { if let design { design.resetZoom() } else { note?.zoomNotes(0) } }
            .keyboardShortcut("0", modifiers: [.command, .shift])
            .disabled(design == nil && note?.noteZoomStep(0) == nil)
    }
}
