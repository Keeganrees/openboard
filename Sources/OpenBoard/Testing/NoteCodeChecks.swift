#if TEST_TOOLS
import AppKit

/// Code blocks and pictures in a project note: `///` opening and closing a block (and a Rust doc
/// comment's bare `///` staying code), Return keeping the indent, colors and the code font, code
/// pasted from VS Code becoming a block, and a pasted picture showing in the note. Logs `CODE` and
/// `PICTURE` lines and saves `note-code-light/dark.png` and `note-picture-light/dark.png`.
extension SnapshotRunner {
    static func checkNoteCodeAndPictures(model: AppModel, window: NSWindow, output: URL, log: (String) -> Void, capture: (String) async -> Void) async {
        guard let project = model.projects.first else { return }
        model.destination = .project(project.id)
        model.createNote(in: project)
        try? await Task.sleep(for: .milliseconds(900))
        func editors(in view: NSView) -> [MarkdownTextView] {
            (view as? MarkdownTextView).map { [$0] } ?? view.subviews.flatMap(editors(in:))
        }
        guard let editor = window.contentView.flatMap(editors(in:))?.first else {
            log("CODE no editor")
            return
        }
        let saved = savePasteboard()
        defer { restorePasteboard(saved) }
        func type(_ text: String) { editor.insertText(text, replacementRange: editor.selectedRange()) }
        func slashes() { for _ in 0..<3 { type("/") } }
        func newline() { editor.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
        func currentLine() -> String {
            let text = editor.string as NSString
            return text.substring(with: text.paragraphRange(for: NSRange(location: editor.selectedRange().location, length: 0)))
        }

        type("Code and pictures")
        newline()
        newline()
        // Typed on the keyboard, as key events (the first / opens the module list).
        window.makeFirstResponder(editor)
        for _ in 0..<3 {
            for down in [true, false] {
                if let event = NSEvent.keyEvent(
                    with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: "/", charactersIgnoringModifiers: "/",
                    isARepeat: false, keyCode: 44
                ) { window.sendEvent(event) }
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        let keyed = currentLine()
        log("CODE /// typed opens -> line \(keyed.debugDescription), first responder editor \(window.firstResponder === editor)")
        editor.insertText("", replacementRange: (editor.string as NSString).paragraphRange(for: editor.selectedRange()))
        let listStart = editor.selectedRange().location
        type("1. Step one")
        newline()
        let listLine = currentLine()
        slashes()
        log("CODE /// in a list -> after Return \(listLine.debugDescription), line \(currentLine().debugDescription), all \(editor.string.debugDescription)")
        editor.insertText("", replacementRange: NSRange(location: listStart, length: (editor.string as NSString).length - listStart))

        // /// opens a block at once; a language follows.
        slashes()
        let opened = currentLine()
        type("tsx")
        newline()
        type("import { useState } from \"react\";\n\nexport function Counter({ start }: { start: number }) {")
        newline()
        let indented = currentLine()
        type("const [count, setCount] = useState(start); // ligatures: => != ===\n  return (\n    <button className=\"counter\" onClick={() => setCount(count + 1)}>\n      Clicked {count} times\n    </button>\n  );\n}")
        newline()
        slashes()
        newline()
        let afterTSX = editor.codeBlockLanguage(at: editor.selectedRange().location)
        log("CODE /// opens -> line \(opened.debugDescription), Return after { indents \(indented.debugDescription), /// Return closes \(afterTSX == nil)")

        slashes()
        type("rust")
        newline()
        type("/// Counts each word.")
        newline()
        slashes()
        newline()
        let stillInside = editor.codeBlockLanguage(at: editor.selectedRange().location)
        type("/// Words are split on whitespace.\n#[derive(Debug)]\npub fn count<'a>(text: &'a str) -> HashMap<&'a str, usize> {\n    let mut counts = HashMap::new();\n    for word in text.split_whitespace() {\n        *counts.entry(word).or_insert(0) += 1;\n    }\n    println!(\"{} words\", counts.len());\n    counts\n}")
        newline()
        slashes()
        newline()
        log("CODE rust doc comment's bare /// stays code -> \(stillInside == "rust"), closed after \(editor.codeBlockLanguage(at: editor.selectedRange().location) == nil)")

        // Code copied from VS Code arrives with its language.
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString("fn main() {\n    println!(\"hi\");\n}", forType: .string)
        pasteboard.setData(Data(#"{"version":1,"mode":"rust"}"#.utf8), forType: NSPasteboard.PasteboardType("vscode-editor-data"))
        editor.paste(nil)
        try? await Task.sleep(for: .milliseconds(300))
        let body = editor.string
        log("CODE paste from VS Code -> fenced \(body.contains("```rust\nfn main() {")), blocks \(body.components(separatedBy: "```").count / 2)")

        // Colors and the code font.
        func color(of word: String, after anchor: String = "") -> String {
            let text = editor.string as NSString
            let start = anchor.isEmpty ? 0 : text.range(of: anchor).location
            let found = text.range(of: word, range: NSRange(location: start, length: text.length - start))
            guard found.location != NSNotFound,
                  let color = editor.textStorage?.attribute(.foregroundColor, at: found.location, effectiveRange: nil) as? NSColor
            else { return "-" }
            let names: [(NSColor, String)] = [
                (.systemPink, "keyword"), (.systemIndigo, "number"), (.systemPurple, "type"), (.systemTeal, "function"),
                (.systemRed, "string"), (.secondaryLabelColor, "comment"), (.systemBrown, "attribute"), (.systemBlue, "tag"),
                (.systemOrange, "property"), (.labelColor, "plain"),
            ]
            return names.first { $0.0 == color }?.1 ?? "\(color)"
        }
        log("CODE tsx colors -> import \(color(of: "import")), useState \(color(of: "useState(", after: "const")), \"react\" \(color(of: "\"react\"")), button \(color(of: "button", after: "<")), className \(color(of: "className")), comment \(color(of: "// ligatures")), times \(color(of: "times"))")
        log("CODE rust colors -> fn \(color(of: "fn count")), count \(color(of: "count<", after: "pub fn")), lifetime \(color(of: "'a")), usize \(color(of: "usize")), derive \(color(of: "#[derive")), println! \(color(of: "println!")), doc \(color(of: "/// Counts"))")
        let at = (editor.string as NSString).range(of: "=> !=").location
        let font = editor.textStorage?.attribute(.font, at: at, effectiveRange: nil) as? NSFont
        let ligature = editor.textStorage?.attribute(.ligature, at: at, effectiveRange: nil) as? Int
        log("CODE font -> \(font?.familyName ?? "-") \(font?.pointSize ?? 0) pt, ligature \(ligature.map(String.init) ?? "-"), automatic \(CodeFont.automatic ?? "SF Mono")")
        window.makeFirstResponder(nil)
        try? await Task.sleep(for: .milliseconds(300))
        await capture("note-code")

        // A pasted picture: stored, its line hidden, the picture under it.
        let picture = NSImage(size: NSSize(width: 420, height: 220), flipped: false) { rect in
            NSGradient(colors: [.systemBlue, .systemPurple])?.draw(in: rect, angle: 30)
            ("Pasted picture" as NSString).draw(at: NSPoint(x: 24, y: 24), withAttributes: [
                .font: NSFont.systemFont(ofSize: 28, weight: .bold), .foregroundColor: NSColor.white,
            ])
            return true
        }
        let png = picture.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        type("\nA screenshot:")
        newline()
        editor.paste(nil)
        type("After the picture.")
        try? await Task.sleep(for: .milliseconds(900))
        let text = editor.string as NSString
        let line = text.range(of: "![](openboard://image/")
        var height: CGFloat = 0
        if line.location != NSNotFound, let layout = editor.layoutManager {
            height = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: line.location), effectiveRange: nil).height
        }
        let id = line.location == NSNotFound ? "" : text.substring(with: NSRange(location: NSMaxRange(line), length: 36))
        let stored = (try? model.store.noteImage(id: id))?.data.count ?? 0
        log("PICTURE paste -> in note \(line.location != NSNotFound), stored \(stored) bytes, saved \(model.selectedNote?.body.contains("openboard://image/") == true), text after on its own line \(editor.string.contains(")\nAfter the picture."))")
        window.makeFirstResponder(nil)
        try? await Task.sleep(for: .milliseconds(400))
        if line.location != NSNotFound, let layout = editor.layoutManager {
            height = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: line.location), effectiveRange: nil).height
        }
        let hidden = line.location != NSNotFound && editor.textStorage?.attribute(.markdownHidden, at: line.location + 1, effectiveRange: nil) != nil
        log("PICTURE shown -> line \(Int(height)) pt tall, Markdown hidden \(hidden)")
        if line.location != NSNotFound {
            let shown = editor.lineRect(forCharacterAt: line.location).insetBy(dx: 0, dy: -120)
            editor.enclosingScrollView?.superview?.scrollToVisible(editor.convert(shown, to: editor.enclosingScrollView?.superview))
            editor.scrollToVisible(shown)
            try? await Task.sleep(for: .milliseconds(300))
        }
        await capture("note-picture")
        if let note = model.selectedNote { model.deleteNote(note) }
    }

    private static func savePasteboard() -> [[NSPasteboard.PasteboardType: Data]] {
        (NSPasteboard.general.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type, $0) } })
        }
    }

    private static func restorePasteboard(_ items: [[NSPasteboard.PasteboardType: Data]]) {
        NSPasteboard.general.clearContents()
        let restored = items.map { saved -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in saved { item.setData(data, forType: type) }
            return item
        }
        if !restored.isEmpty { NSPasteboard.general.writeObjects(restored) }
    }
}
#endif
