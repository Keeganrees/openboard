#if TEST_TOOLS
import AppKit

extension SnapshotRunner {
    static func probe(model: AppModel, window: NSWindow) async {
        func out(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
        guard let project = model.projects.first else { return }
        model.destination = .project(project.id)
        model.createNote(in: project)
        try? await Task.sleep(for: .seconds(1))
        func editors(in view: NSView) -> [MarkdownTextView] {
            (view as? MarkdownTextView).map { [$0] } ?? view.subviews.flatMap(editors(in:))
        }
        guard let editor = window.contentView.flatMap(editors(in:)).flatMap({ $0.first }) else { return out("PROBE no editor") }
        var body = "Probe\n\n"
        for i in 1...60 { body += "## Section \(i)\n\n1. a **bold** item\n   more text here under it\n2. another `code` item\n- [ ] check\n\n" }
        body += "```swift\nlet a = 1\n```\n"
        editor.insertText(body, replacementRange: editor.selectedRange())
        try? await Task.sleep(for: .seconds(2))
        var outer = editor.enclosingScrollView?.superview
        while let v = outer, !(v is NSScrollView) { outer = v.superview }
        guard let scroll = outer as? NSScrollView else { return out("PROBE no outer scroll") }
        func state(_ s: String) {
            out("PROBE \(s): outer y \(Int(scroll.contentView.bounds.minY)), inner y \(Int(editor.enclosingScrollView!.contentView.bounds.minY)), text h \(Int(editor.frame.height)), box h \(Int(editor.enclosingScrollView!.frame.height))")
        }
        let middle = (editor.string as NSString).range(of: "## Section 30").location
        editor.setSelectedRange(NSRange(location: middle + 13, length: 0))
        let caretY = editor.convert(editor.lineRect(forCharacterAt: middle), to: scroll.documentView!).minY
        scroll.contentView.scroll(to: NSPoint(x: 0, y: caretY - 300))
        scroll.reflectScrolledClipView(scroll.contentView)
        out("PROBE outer \(type(of: scroll)), doc h \(Int(scroll.documentView!.frame.height)), wanted y \(Int(caretY - 300))")
        try? await Task.sleep(for: .seconds(1))
        state("before")
        for n in 1...4 {
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            state("return \(n) at once")
            try? await Task.sleep(for: .milliseconds(900))
            state("return \(n) after save")
        }
        var times: [Double] = []
        for _ in 1...20 {
            let start = CFAbsoluteTimeGetCurrent()
            editor.insertText("x", replacementRange: editor.selectedRange())
            window.layoutIfNeeded()
            window.displayIfNeeded()
            times.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
            try? await Task.sleep(for: .milliseconds(50))
        }
        times.sort()
        out("PROBE keystroke ms median \(Int(times[10])), worst \(Int(times[19])), chars \((editor.string as NSString).length)")
        state("after typing")
        exit(0)
    }
}
#endif
