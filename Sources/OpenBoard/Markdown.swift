import AppKit
import SwiftUI

/// Notes and descriptions are Markdown, edited the way Obsidian's Live Preview does it: the line with
/// the caret shows its Markdown characters, every other line (and every line once the editor loses
/// focus) shows formatted, with the characters hidden.
///
/// Covered: `#` headings, `-`/`*`/`+` bullets, numbered lists, `- [ ]` and `- [x]` checklists, `>`
/// quotes, fenced code, `---` rules, and inline **bold**, *italic*, `code`, ~~strikethrough~~, and
/// [links](https://example.com). ⌘B and ⌘I wrap the selection in bold or italic markers, and
/// Format › Title, Heading, Subheading, and Body (⌥⌘1, 2, 3, 0) set the line's heading level.
///
/// With a `completer` (project notes), `#` links a work item and `/` a module (`NoteReferences.swift`).
struct MarkdownEditor: NSViewRepresentable {
    @Binding var text: String
    var placeholder = ""
    /// Drawn on an empty `# ` first line, like "Untitled".
    var titlePlaceholder: String?
    var completer: ReferenceCompleter?
    /// Called when the editor gains (true) or loses (false) the keyboard.
    var onFocusChange: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        // TextKit 1, for the layout manager delegate that hides Markdown characters.
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let view = MarkdownTextView(frame: .zero, textContainer: container)
        layout.delegate = context.coordinator
        view.delegate = context.coordinator
        view.coordinator = context.coordinator
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.textContainerInset = NSSize(width: 0, height: 2)
        view.textContainer?.lineFragmentPadding = 0
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.minSize = NSSize(width: 0, height: 0)
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.placeholder = placeholder
        view.titlePlaceholder = titlePlaceholder
        // Links take their look from the styler: a plain link is underlined there, a reference is a chip.
        view.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        view.string = text
        view.typingAttributes = MarkdownStyler.baseAttributes

        let scroll = NSScrollView()
        scroll.documentView = view
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        context.coordinator.view = view
        completer?.coordinator = context.coordinator
        context.coordinator.restyle()
        return scroll
    }

    /// As tall as its text, so a note grows instead of scrolling inside its box (a `frame` can still cap it).
    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard let view = scroll.documentView as? NSTextView, let layout = view.layoutManager, let container = view.textContainer,
              let width = proposal.width, width > 0
        else { return nil }
        container.size = NSSize(width: width - view.textContainerInset.width * 2, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let height = layout.usedRect(for: container).height + view.textContainerInset.height * 2 + 6
        return CGSize(width: width, height: ceil(height))
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        completer?.coordinator = context.coordinator
        guard let view = scroll.documentView as? MarkdownTextView else { return }
        view.placeholder = placeholder
        view.titlePlaceholder = titlePlaceholder
        if view.string != text {
            let selection = view.selectedRanges
            // New text from outside (another work item, an agent): the old undo steps no longer fit it.
            view.undoManager?.removeAllActions(withTarget: view)
            if let storage = view.textStorage { view.undoManager?.removeAllActions(withTarget: storage) }
            view.string = text
            let length = (text as NSString).length
            view.selectedRanges = selection.map { NSValue(range: NSRange(location: min($0.rangeValue.location, length), length: 0)) }
            context.coordinator.restyle()
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NSLayoutManagerDelegate {
        var parent: MarkdownEditor
        weak var view: MarkdownTextView?
        /// The paragraphs shown as raw Markdown: those under the selection while the editor is focused.
        private var activeRange: NSRange?

        init(_ parent: MarkdownEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view else { return }
            parent.text = view.string
            restyle()
            updateCompletion()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view else { return }
            if currentActiveRange(view) != activeRange { restyle() }
            updateCompletion()
        }

        func focusChanged(_ isFocused: Bool) {
            restyle()
            parent.onFocusChange(isFocused)
            if isFocused {
                updateCompletion()
            } else {
                // Not at once: a click on the list takes the keyboard before its tap lands.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    guard let self, self.view?.isFocused != true else { return }
                    self.parent.completer?.query = nil
                }
            }
        }

        // MARK: References

        /// Where the last list closed with Escape: typing on after that trigger doesn't reopen it.
        private var dismissedTrigger: Int?

        /// Opens, narrows, or closes the `#` or `/` list for the text before the caret. A trigger counts
        /// at the start of a line or after a space, outside code, with no space typed after it.
        func updateCompletion() {
            guard let completer = parent.completer else { return }
            guard let view, view.isFocused, let query = currentQuery(in: view) else {
                completer.query = nil
                dismissedTrigger = nil
                return
            }
            if query.range.location == dismissedTrigger {
                completer.query = nil
                return
            }
            dismissedTrigger = nil
            completer.query = query
        }

        private func currentQuery(in view: MarkdownTextView) -> ReferenceQuery? {
            let selection = view.selectedRange()
            guard selection.length == 0, let storage = view.textStorage else { return nil }
            let text = view.string as NSString
            let caret = selection.location
            let lineStart = text.paragraphRange(for: NSRange(location: caret, length: 0)).location
            let hash = UInt16(UnicodeScalar("#").value), slash = UInt16(UnicodeScalar("/").value)
            var start = caret
            while start > lineStart {
                let character = text.character(at: start - 1)
                if character == hash || character == slash || Self.isSpace(character) { break }
                start -= 1
            }
            guard start > lineStart, caret - start <= 40 else { return nil }
            let trigger = start - 1
            let character = text.character(at: trigger)
            guard character == hash || character == slash else { return nil }
            guard trigger == lineStart || Self.isSpace(text.character(at: trigger - 1)) else { return nil }
            if storage.attribute(.markdownCodeBlock, at: trigger, effectiveRange: nil) != nil { return nil }
            let typed = text.substring(with: NSRange(location: start, length: caret - start))
            return ReferenceQuery(
                kind: character == hash ? .task : .module,
                text: typed,
                range: NSRange(location: trigger, length: caret - trigger),
                anchor: view.lineRect(forCharacterAt: trigger)
            )
        }

        private static func isSpace(_ character: unichar) -> Bool {
            guard let scalar = UnicodeScalar(character) else { return false }
            return CharacterSet.whitespacesAndNewlines.contains(scalar)
        }

        /// Replaces the `#` or `/` and what was typed after it with the chosen reference.
        func insert(_ choice: ReferenceChoice) {
            guard let view, let query = parent.completer?.query,
                  NSMaxRange(query.range) <= (view.string as NSString).length
            else { return }
            view.window?.makeFirstResponder(view)
            view.insertText(choice.reference.markdown(label: choice.label) + " ", replacementRange: query.range)
            parent.completer?.query = nil
        }

        func focusFirstLine() {
            guard let view else { return }
            view.window?.makeFirstResponder(view)
            let text = view.string as NSString
            let first = text.paragraphRange(for: NSRange(location: 0, length: 0))
            var end = NSMaxRange(first)
            while end > first.location, Self.isSpace(text.character(at: end - 1)), text.character(at: end - 1) != 32 { end -= 1 }
            view.setSelectedRange(NSRange(location: end, length: 0))
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let completer = parent.completer, let query = completer.query else { return false }
            switch selector {
            case #selector(NSResponder.moveDown(_:)):
                completer.moveSelection(by: 1)
                return true
            case #selector(NSResponder.moveUp(_:)):
                completer.moveSelection(by: -1)
                return true
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
                guard !completer.choices.isEmpty else {
                    completer.query = nil
                    return false
                }
                completer.choose(completer.selection)
                return true
            case #selector(NSResponder.cancelOperation(_:)), #selector(NSTextView.complete(_:)):
                dismissedTrigger = query.range.location
                completer.query = nil
                return true
            default:
                return false
            }
        }

        /// A click on a reference opens what it points at; other links open as usual.
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
            guard let url, let reference = NoteReference(url: url) else { return false }
            parent.completer?.open(reference)
            return true
        }

        /// A reference is one piece: the caret steps over its hidden Markdown instead of into it.
        func textView(
            _ textView: NSTextView, willChangeSelectionFromCharacterRange old: NSRange,
            toCharacterRange new: NSRange
        ) -> NSRange {
            guard new.length == 0, let view = textView as? MarkdownTextView,
                  let reference = view.reference(containing: new.location)
            else { return new }
            let forward = new.location >= old.location
            return NSRange(location: forward ? NSMaxRange(reference) : reference.location, length: 0)
        }

        private func currentActiveRange(_ view: MarkdownTextView) -> NSRange? {
            guard view.isFocused else { return nil }
            return (view.string as NSString).paragraphRange(for: view.selectedRange())
        }

        func restyle() {
            guard let view, let storage = view.textStorage else { return }
            activeRange = currentActiveRange(view)
            MarkdownStyler.style(storage, active: activeRange)
            if let layout = view.layoutManager {
                let all = NSRange(location: 0, length: storage.length)
                layout.invalidateGlyphs(forCharacterRange: all, changeInLength: 0, actualCharacterRange: nil)
                layout.invalidateLayout(forCharacterRange: all, actualCharacterRange: nil)
            }
            view.typingAttributes = MarkdownStyler.baseAttributes
            view.needsDisplay = true
        }

        // Hides the Markdown characters marked by the styler, and draws a bullet or a box in place
        // of a list marker.
        func layoutManager(
            _ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
            properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>,
            font: NSFont, forGlyphRange glyphRange: NSRange
        ) -> Int {
            guard let storage = layoutManager.textStorage else { return 0 }
            let count = glyphRange.length
            var newGlyphs = Array(UnsafeBufferPointer(start: glyphs, count: count))
            var newProperties = Array(UnsafeBufferPointer(start: properties, count: count))
            var changed = false
            for index in 0..<count {
                let character = characterIndexes[index]
                guard character < storage.length else { continue }
                if storage.attribute(.markdownHidden, at: character, effectiveRange: nil) != nil {
                    newProperties[index] = .null
                    changed = true
                } else if let symbol = storage.attribute(.markdownSymbol, at: character, effectiveRange: nil) as? String {
                    let glyphFont = storage.attribute(.font, at: character, effectiveRange: nil) as? NSFont ?? font
                    var unichars = Array(symbol.utf16)
                    var glyph = CGGlyph()
                    if CTFontGetGlyphsForCharacters(glyphFont as CTFont, &unichars, &glyph, 1) {
                        newGlyphs[index] = glyph
                        changed = true
                    }
                }
            }
            guard changed else { return 0 }
            layoutManager.setGlyphs(newGlyphs, properties: newProperties, characterIndexes: characterIndexes, font: font, forGlyphRange: glyphRange)
            return count
        }
    }
}

final class MarkdownTextView: NSTextView {
    weak var coordinator: MarkdownEditor.Coordinator?
    var placeholder = "" { didSet { needsDisplay = true } }
    var titlePlaceholder: String? { didSet { needsDisplay = true } }
    private(set) var isFocused = false
    /// The editor typed in last, for Format › Title and the others when the keyboard is elsewhere.
    private static weak var lastFocused: MarkdownTextView?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            isFocused = true
            Self.lastFocused = self
            coordinator?.focusChanged(true)
        }
        return accepted
    }

    // MARK: Text styles

    /// The editor Format › Title and the others change: the focused one, else the last one typed in
    /// while it's still on screen.
    static var styleTarget: MarkdownTextView? {
        if let focused = NSApp.keyWindow?.firstResponder as? MarkdownTextView { return focused }
        guard let last = lastFocused, last.window?.isVisible == true else { return nil }
        return last
    }

    /// Makes the selected lines headings of `level` (1 to 3), or body text with 0.
    static func applyHeading(_ level: Int) {
        guard let view = styleTarget else { return }
        view.window?.makeFirstResponder(view)
        view.setHeading(level)
    }

    private static let headingPrefix = try! NSRegularExpression(pattern: #"^#{1,6}[ \t]+"#)

    func setHeading(_ level: Int) {
        let text = string as NSString
        let selection = selectedRange()
        var lines: [NSRange] = []
        text.enumerateSubstrings(in: text.paragraphRange(for: selection), options: [.byParagraphs, .substringNotRequired]) { _, line, _, _ in
            lines.append(line)
        }
        if lines.isEmpty { lines = [NSRange(location: text.length, length: 0)] }
        let prefix = level > 0 ? String(repeating: "#", count: level) + " " : ""
        var shift = 0
        // Last line first, so earlier ranges stay right.
        for line in lines.reversed() {
            let raw = text.substring(with: line)
            let existing = Self.headingPrefix.firstMatch(in: raw, range: NSRange(location: 0, length: (raw as NSString).length))?.range.length ?? 0
            if existing == 0 && prefix.isEmpty { continue }
            let replaced = NSRange(location: line.location, length: existing)
            insertText(prefix, replacementRange: replaced)
            if line.location <= selection.location { shift = (prefix as NSString).length - existing }
        }
        if lines.count == 1 {
            setSelectedRange(NSRange(location: max(lines[0].location, selection.location + shift), length: selection.length))
        }
    }

    // MARK: References

    /// The reference whose Markdown holds `location` strictly inside it.
    func reference(containing location: Int) -> NSRange? {
        references(near: location).first { location > $0.location && location < NSMaxRange($0) }
    }

    private func references(near location: Int) -> [NSRange] {
        let text = string as NSString
        guard text.length > 0 else { return [] }
        let line = text.paragraphRange(for: NSRange(location: min(location, text.length), length: 0))
        return NoteReference.ranges(in: text.substring(with: line)).map {
            NSRange(location: line.location + $0.whole.location, length: $0.whole.length)
        }
    }

    /// Backspace after a reference, or Delete before one, removes all of it.
    override func deleteBackward(_ sender: Any?) {
        let selection = selectedRange()
        if selection.length == 0, let reference = references(near: max(0, selection.location - 1)).first(where: { NSMaxRange($0) == selection.location }) {
            setSelectedRange(reference)
        }
        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        let selection = selectedRange()
        if selection.length == 0, let reference = references(near: selection.location).first(where: { $0.location == selection.location }) {
            setSelectedRange(reference)
        }
        super.deleteForward(sender)
    }

    /// The line holding the character, in the view's coordinates.
    func lineRect(forCharacterAt index: Int) -> CGRect {
        guard let layout = layoutManager, let container = textContainer else { return .zero }
        let glyph = layout.glyphIndexForCharacter(at: index)
        var line = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        let character = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        line.origin.x = character.minX
        return line.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted {
            isFocused = false
            coordinator?.focusChanged(false)
        }
        return accepted
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isFocused, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers {
        case "b": wrapSelection(in: "**")
        case "i": wrapSelection(in: "_")
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    /// Wraps the selection in `marker`, or puts the caret between a new pair.
    private func wrapSelection(in marker: String) {
        let range = selectedRange()
        let selected = (string as NSString).substring(with: range)
        insertText(marker + selected + marker, replacementRange: range)
        let markerLength = (marker as NSString).length
        setSelectedRange(NSRange(location: range.location + markerLength, length: (selected as NSString).length))
    }

    /// The code blocks on screen: their panels and the code a copy button copies.
    private var codeBlocks: [(panel: NSRect, code: String)] = []
    private var copiedBlock: Int?

    private func copyButtonRect(for panel: NSRect) -> NSRect {
        NSRect(x: panel.maxX - 28, y: panel.minY + 6, width: 20, height: 20)
    }

    /// Each code block is one rounded panel across the editor's width, behind its text.
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        codeBlocks = []
        guard let layout = layoutManager, let container = textContainer, let storage = textStorage, storage.length > 0 else { return }
        let text = storage.string as NSString
        // A block's lines are separate runs (the newlines between them carry no attribute): join them.
        var ranges: [(block: Int, range: NSRange)] = []
        storage.enumerateAttribute(.markdownCodeBlock, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let block = value as? Int else { return }
            if let last = ranges.last, last.block == block {
                ranges[ranges.count - 1].range = NSUnionRange(last.range, range)
            } else {
                ranges.append((block, range))
            }
        }
        for (_, range) in ranges {
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var panel = layout.boundingRect(forGlyphRange: glyphs, in: container)
            panel.origin.x = 0
            panel.size.width = container.size.width
            panel = panel.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y).insetBy(dx: 0, dy: -3)
            // The space before the block's first line is a gap above the panel, not part of it.
            if let first = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle {
                panel.origin.y += first.paragraphSpacingBefore
                panel.size.height -= first.paragraphSpacingBefore
            }
            NSColor.secondaryLabelColor.withAlphaComponent(0.1).setFill()
            NSBezierPath(roundedRect: panel, xRadius: 8, yRadius: 8).fill()
            // The code: the block's lines without its fence lines.
            var lines = text.substring(with: range).components(separatedBy: "\n")
            if lines.first?.trimmingCharacters(in: .whitespaces).hasPrefix("```") == true { lines.removeFirst() }
            while let last = lines.last, last.isEmpty || last.trimmingCharacters(in: .whitespaces).hasPrefix("```") { lines.removeLast() }
            codeBlocks.append((panel, lines.joined(separator: "\n")))
        }
        // References are chips: a rounded tint behind each label (a label can wrap onto two lines).
        storage.enumerateAttribute(.markdownReference, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value != nil else { return }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            layout.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
                let chip = rect.offsetBy(dx: self.textContainerOrigin.x, dy: self.textContainerOrigin.y).insetBy(dx: -3, dy: 0)
                NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
                NSBezierPath(roundedRect: chip, xRadius: 5, yRadius: 5).fill()
            }
        }
        window?.invalidateCursorRects(for: self)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let index = codeBlocks.firstIndex(where: { copyButtonRect(for: $0.panel).insetBy(dx: -4, dy: -4).contains(point) }) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(codeBlocks[index].code, forType: .string)
            copiedBlock = index
            needsDisplay = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.copiedBlock = nil
                self?.needsDisplay = true
            }
            return
        }
        super.mouseDown(with: event)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for block in codeBlocks { addCursorRect(copyButtonRect(for: block.panel), cursor: .pointingHand) }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // A copy button in each code block's top right corner; a check for a moment after a copy.
        for (index, block) in codeBlocks.enumerated() {
            let symbol = copiedBlock == index ? "checkmark" : "doc.on.doc"
            let configuration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
                .applying(.init(paletteColors: [copiedBlock == index ? .controlAccentColor : .secondaryLabelColor]))
            if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Copy code")?.withSymbolConfiguration(configuration) {
                let button = copyButtonRect(for: block.panel)
                let size = image.size
                image.draw(in: NSRect(x: button.midX - size.width / 2, y: button.midY - size.height / 2, width: size.width, height: size.height))
            }
        }
        drawTitlePlaceholder()
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: MarkdownStyler.bodyFont,
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        (placeholder as NSString).draw(at: NSPoint(x: textContainerInset.width, y: textContainerInset.height), withAttributes: attributes)
    }
}

extension MarkdownTextView {
    /// "Untitled" on a first line that is only `# `.
    fileprivate func drawTitlePlaceholder() {
        guard let titlePlaceholder, let layout = layoutManager, let container = textContainer else { return }
        let text = string as NSString
        let first = text.paragraphRange(for: NSRange(location: 0, length: 0))
        let line = text.substring(with: first).trimmingCharacters(in: .newlines)
        guard line.hasPrefix("#"), line.dropFirst().allSatisfy({ $0 == " " || $0 == "\t" }), line.count > 1 else { return }
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: 0, length: (line as NSString).length), actualCharacterRange: nil)
        let fragment = layout.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil)
        let marker = layout.boundingRect(forGlyphRange: glyphs, in: container)
        let x = (isFocused && selectedRange().location <= first.length ? marker.maxX : 0) + textContainerOrigin.x
        let attributes: [NSAttributedString.Key: Any] = [
            .font: MarkdownStyler.headingFont(level: 1),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        (titlePlaceholder as NSString).draw(at: NSPoint(x: x, y: fragment.minY + textContainerOrigin.y), withAttributes: attributes)
    }
}

extension NSAttributedString.Key {
    /// A Markdown character drawn with no width while its line isn't being edited.
    static let markdownHidden = NSAttributedString.Key("OAMarkdownHidden")
    /// A list marker drawn as this symbol (a bullet, a box) while its line isn't being edited.
    static let markdownSymbol = NSAttributedString.Key("OAMarkdownSymbol")
    /// The number of the code block a line belongs to, its fence lines included.
    static let markdownCodeBlock = NSAttributedString.Key("OAMarkdownCodeBlock")
    /// The label of a reference to a work item or module, drawn on a chip.
    static let markdownReference = NSAttributedString.Key("OAMarkdownReference")
}

/// Sets the attributes Live Preview needs: styles everywhere, and hidden characters and symbols on
/// lines outside `active`.
enum MarkdownStyler {
    static let bodyFont = NSFont.systemFont(ofSize: NSFont.systemFontSize + 1)
    static let codeFont = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    static var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: bodyFont, .foregroundColor: NSColor.labelColor]
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // The patterns are constants; a typo should fail loudly in development.
        try! NSRegularExpression(pattern: pattern)
    }

    private static let heading = regex(#"^(#{1,6})\s+"#)
    private static let check = regex(#"^(\s*)([-*+])\s+\[([ xX])\]\s+"#)
    private static let bullet = regex(#"^(\s*)([-*+])\s+"#)
    private static let numbered = regex(#"^(\s*)\d+[.)]\s+"#)
    private static let quote = regex(#"^>\s?"#)
    private static let rule = regex(#"^\s*(-{3,}|\*{3,}|_{3,})\s*$"#)
    private static let code = regex(#"`([^`\n]+)`"#)
    private static let fence = regex(#"^\s*(```)"#)
    private static let oneLineFence = regex(#"^\s*(```)(.+?)(```)\s*$"#)
    private static let bold = regex(#"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
    private static let italic = regex(#"(?<![*_\w])([*_])(?=[^\s*_])(.+?)(?<=[^\s*_])\1(?![*_\w])"#)
    private static let strike = regex(#"~~(?=\S)(.+?)(?<=\S)~~"#)
    private static let link = regex(#"\[([^\]\n]+)\]\(([^)\s]+)\)"#)

    static func style(_ storage: NSTextStorage, active: NSRange?) {
        let text = storage.string as NSString
        let all = NSRange(location: 0, length: text.length)
        storage.beginEditing()
        storage.setAttributes(baseAttributes, range: all)
        var inFence = false
        var language = ""
        var block = 0
        text.enumerateSubstrings(in: all, options: [.byParagraphs, .substringNotRequired]) { _, line, _, _ in
            let isActive = active.map { NSIntersectionRange($0, line).length > 0 || ($0.length == 0 && $0.location == line.location) } ?? false
            let raw = text.substring(with: line)
            let local = NSRange(location: 0, length: (raw as NSString).length)
            func absolute(_ range: NSRange) -> NSRange { NSRange(location: line.location + range.location, length: range.length) }
            // ```code``` on one line is inline code, not a fence.
            if !inFence, let match = oneLineFence.firstMatch(in: raw, range: local) {
                storage.addAttributes([.font: codeFont, .backgroundColor: codeBackground], range: absolute(match.range(at: 2)))
                for marker in [match.range(at: 1), match.range(at: 3)] {
                    storage.addAttributes([.font: codeFont, .foregroundColor: NSColor.secondaryLabelColor], range: absolute(marker))
                    if !isActive { storage.addAttribute(.markdownHidden, value: true, range: absolute(marker)) }
                }
                return
            }
            // A fence line opens or closes a code block, drawn as one panel (`MarkdownTextView`). Its
            // backticks hide while you're elsewhere; the language name stays as the panel's label.
            if let match = fence.firstMatch(in: raw, range: local) {
                if !inFence {
                    block += 1
                    language = (raw as NSString).substring(from: NSMaxRange(match.range(at: 1)))
                        .trimmingCharacters(in: .whitespaces).lowercased()
                }
                inFence.toggle()
                storage.addAttributes([
                    .font: codeFont, .foregroundColor: NSColor.secondaryLabelColor,
                    .paragraphStyle: codeParagraph, .markdownCodeBlock: block,
                ], range: line)
                if !isActive {
                    storage.addAttribute(.markdownHidden, value: true, range: absolute(match.range(at: 1)))
                    // Away from the caret a fence takes little room: a small language label on top, or
                    // just the panel's edge when there's nothing to show.
                    let label = (raw as NSString).substring(from: NSMaxRange(match.range(at: 1))).trimmingCharacters(in: .whitespaces)
                    storage.addAttributes(label.isEmpty ? fenceGap : fenceLabel, range: line)
                }
                return
            }
            if inFence {
                storage.addAttributes([.font: codeFont, .paragraphStyle: codeParagraph, .markdownCodeBlock: block], range: line)
                for (range, color) in SyntaxHighlighter.colors(for: raw, language: language) {
                    storage.addAttribute(.foregroundColor, value: color, range: absolute(range))
                }
                return
            }
            styleLine(storage, raw: raw, line: line, isActive: isActive)
        }
        storage.endEditing()
    }

    private static var codeBackground: NSColor { NSColor.secondaryLabelColor.withAlphaComponent(0.12) }

    /// A fence line with a language, away from the caret: the language, small.
    private static let fenceLabel: [NSAttributedString.Key: Any] = {
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = codePadding
        style.headIndent = codePadding
        style.maximumLineHeight = 16
        style.paragraphSpacingBefore = 8
        return [.font: NSFont.monospacedSystemFont(ofSize: 10, weight: .medium), .paragraphStyle: style]
    }()

    /// An empty fence line, away from the caret: a sliver, so the panel hugs its code.
    private static let fenceGap: [NSAttributedString.Key: Any] = {
        let style = NSMutableParagraphStyle()
        style.maximumLineHeight = 6
        style.minimumLineHeight = 6
        return [.font: NSFont.systemFont(ofSize: 4), .paragraphStyle: style]
    }()

    /// Lines of a code block sit inset in their panel.
    static let codePadding: CGFloat = 12
    private static let codeParagraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = codePadding
        style.headIndent = codePadding
        style.tailIndent = -codePadding
        style.lineSpacing = 2
        return style
    }()

    static func headingFont(level: Int) -> NSFont {
        let size: CGFloat = [22, 18, 16, 15, 14, 14][min(max(level, 1), 6) - 1]
        return NSFont.systemFont(ofSize: size, weight: .semibold)
    }

    private static func styleLine(_ storage: NSTextStorage, raw: String, line: NSRange, isActive: Bool) {
        let local = NSRange(location: 0, length: (raw as NSString).length)
        func absolute(_ range: NSRange) -> NSRange { NSRange(location: line.location + range.location, length: range.length) }
        func hide(_ range: NSRange) {
            if !isActive, range.length > 0 { storage.addAttribute(.markdownHidden, value: true, range: absolute(range)) }
        }
        func dim(_ range: NSRange) {
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: absolute(range))
        }
        var contentStart = 0

        if let match = heading.firstMatch(in: raw, range: local) {
            let level = match.range(at: 1).length
            storage.addAttribute(.font, value: headingFont(level: level), range: line)
            dim(match.range)
            hide(match.range)
            contentStart = match.range.length
        } else if let match = check.firstMatch(in: raw, range: local) {
            let isDone = (raw as NSString).substring(with: match.range(at: 3)) != " "
            let box = NSRange(location: match.range(at: 2).location, length: match.range.length - match.range(at: 2).location + match.range.location)
            dim(box)
            if !isActive {
                // "- [ ] " becomes one box: the dash draws the symbol, the rest takes no room.
                storage.addAttribute(.markdownSymbol, value: isDone ? "☑" : "□", range: absolute(NSRange(location: box.location, length: 1)))
                storage.addAttribute(.foregroundColor, value: isDone ? NSColor.controlAccentColor : NSColor.secondaryLabelColor, range: absolute(NSRange(location: box.location, length: 1)))
                hide(NSRange(location: box.location + 1, length: box.length - 2))
            }
            let rest = NSRange(location: match.range.length, length: local.length - match.range.length)
            if isDone, rest.length > 0 {
                storage.addAttributes([
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .foregroundColor: NSColor.secondaryLabelColor,
                ], range: absolute(rest))
            }
            contentStart = match.range.length
        } else if let match = bullet.firstMatch(in: raw, range: local) {
            let marker = match.range(at: 2)
            dim(marker)
            if !isActive {
                storage.addAttribute(.markdownSymbol, value: "•", range: absolute(marker))
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: absolute(marker))
            }
            contentStart = match.range.length
        } else if let match = numbered.firstMatch(in: raw, range: local) {
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: absolute(match.range))
            contentStart = match.range.length
        } else if let match = quote.firstMatch(in: raw, range: local) {
            dim(match.range)
            hide(match.range)
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: absolute(NSRange(location: match.range.length, length: local.length - match.range.length)))
            let style = NSMutableParagraphStyle()
            style.firstLineHeadIndent = 10
            style.headIndent = 10
            storage.addAttribute(.paragraphStyle, value: style, range: line)
            contentStart = match.range.length
        } else if rule.firstMatch(in: raw, range: local) != nil {
            storage.addAttributes([.foregroundColor: NSColor.tertiaryLabelColor], range: line)
            if !isActive {
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: line)
                storage.addAttribute(.strikethroughColor, value: NSColor.separatorColor, range: line)
            }
            return
        }

        let content = NSRange(location: contentStart, length: local.length - contentStart)
        guard content.length > 0 else { return }

        // Inline code first; nothing else applies inside it.
        var codeRanges: [NSRange] = []
        for match in code.matches(in: raw, range: content) {
            codeRanges.append(match.range)
            storage.addAttributes([.font: codeFont, .backgroundColor: codeBackground], range: absolute(match.range(at: 1)))
            let open = NSRange(location: match.range.location, length: 1)
            let close = NSRange(location: NSMaxRange(match.range) - 1, length: 1)
            for marker in [open, close] {
                dim(marker)
                hide(marker)
            }
        }
        func outsideCode(_ range: NSRange) -> Bool {
            !codeRanges.contains { NSIntersectionRange($0, range).length > 0 }
        }
        func markers(_ match: NSTextCheckingResult, inner: Int) {
            let body = match.range(at: inner)
            let open = NSRange(location: match.range.location, length: body.location - match.range.location)
            let close = NSRange(location: NSMaxRange(body), length: NSMaxRange(match.range) - NSMaxRange(body))
            for marker in [open, close] {
                dim(marker)
                hide(marker)
            }
        }
        func addTrait(_ trait: NSFontTraitMask, to range: NSRange) {
            storage.enumerateAttribute(.font, in: absolute(range)) { value, subrange, _ in
                let font = value as? NSFont ?? bodyFont
                storage.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: trait), range: subrange)
            }
        }

        for match in bold.matches(in: raw, range: content) where outsideCode(match.range) {
            addTrait(.boldFontMask, to: match.range(at: 2))
            markers(match, inner: 2)
        }
        for match in italic.matches(in: raw, range: content) where outsideCode(match.range) {
            addTrait(.italicFontMask, to: match.range(at: 2))
            markers(match, inner: 2)
        }
        for match in strike.matches(in: raw, range: content) where outsideCode(match.range) {
            storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: absolute(match.range(at: 1)))
            markers(match, inner: 1)
        }
        for match in link.matches(in: raw, range: content) where outsideCode(match.range) {
            let label = match.range(at: 1)
            let target = (raw as NSString).substring(with: match.range(at: 2))
            // A reference to a work item or module: only its label shows, even on the line being
            // edited, and the caret steps over it as one piece (`MarkdownEditor.Coordinator`).
            if let url = URL(string: target), NoteReference(url: url) != nil {
                storage.addAttributes([
                    .link: url, .foregroundColor: NSColor.controlAccentColor, .markdownReference: true,
                ], range: absolute(label))
                let open = NSRange(location: match.range.location, length: 1)
                let close = NSRange(location: NSMaxRange(label), length: NSMaxRange(match.range) - NSMaxRange(label))
                for marker in [open, close] {
                    storage.addAttribute(.markdownHidden, value: true, range: absolute(marker))
                }
                continue
            }
            if let url = URL(string: target) {
                storage.addAttribute(.link, value: url, range: absolute(label))
            }
            storage.addAttributes([
                .foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue,
            ], range: absolute(label))
            let open = NSRange(location: match.range.location, length: 1)
            let close = NSRange(location: NSMaxRange(label), length: NSMaxRange(match.range) - NSMaxRange(label))
            for marker in [open, close] {
                dim(marker)
                hide(marker)
            }
        }
    }
}

/// Colors code by language, a line at a time: keywords, strings, numbers, comments, and the keys and
/// tags of YAML, JSON, HTML, and CSS. Enough to read code in a note; not a parser.
enum SyntaxHighlighter {
    private struct Language {
        var keywords: Set<String> = []
        var caseInsensitive = false
        var lineComments: [String] = []
        var keys: NSRegularExpression?
        var tags = false
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern)
    }

    private static let cLike = ["//"]
    private static let languages: [String: Language] = {
        func words(_ list: String) -> Set<String> { Set(list.split(separator: " ").map(String.init)) }
        let swift = Language(keywords: words("let var func if else guard return struct class enum protocol extension import for in while repeat switch case default break continue true false nil self Self init deinit throw throws rethrows try catch async await static private public internal fileprivate open some any where as is inout mutating final override lazy weak defer do"), lineComments: cLike)
        let script = Language(keywords: words("const let var function return if else for of in while do switch case default break continue new class extends import from export as async await try catch finally throw true false null undefined this typeof instanceof interface type enum implements readonly public private protected static yield delete void"), lineComments: cLike)
        let python = Language(keywords: words("def class return if elif else for while in import from as with try except finally raise True False None and or not is lambda yield pass break continue async await global nonlocal assert del self"), lineComments: ["#"])
        let go = Language(keywords: words("func package import var const type struct interface map chan go defer return if else for range switch case default break continue fallthrough select nil true false"), lineComments: cLike)
        let rust = Language(keywords: words("fn let mut pub struct enum impl trait use mod match if else for while loop return true false self Self as ref where async await crate super const static move dyn unsafe type in break continue"), lineComments: cLike)
        let jvm = Language(keywords: words("public private protected class interface extends implements static final abstract void int long double float boolean char byte short new return if else for while do switch case default break continue try catch finally throw throws import package true false null this super fun val var object when is in out data sealed override open companion suspend"), lineComments: cLike)
        let c = Language(keywords: words("int long short char float double void unsigned signed const static struct union enum typedef return if else for while do switch case default break continue sizeof include define class public private protected virtual template typename namespace using new delete true false nullptr auto"), lineComments: cLike)
        let ruby = Language(keywords: words("def end class module if elsif else unless do while until for in return require require_relative true false nil self yield begin rescue ensure then case when attr_accessor"), lineComments: ["#"])
        let shell = Language(keywords: words("if then else elif fi for do done while until case esac function return export local in echo cd exit source set unset readonly"), lineComments: ["#"])
        let sql = Language(keywords: words("select from where insert into update set delete create table alter drop join left right inner outer full on as and or not null is in order by group having limit offset values primary key foreign references distinct union all case when then else end count sum avg min max"), caseInsensitive: true, lineComments: ["--"])
        let yaml = Language(keywords: words("true false null yes no on off"), lineComments: ["#"], keys: regex(#"^\s*-?\s*([\w.-]+)\s*:"#))
        let json = Language(keywords: words("true false null"), keys: regex(#"("[^"\n]*")\s*:"#))
        let css = Language(lineComments: [], keys: regex(#"([\w-]+)\s*:"#))
        let html = Language(tags: true)
        return [
            "swift": swift, "js": script, "javascript": script, "ts": script, "typescript": script, "jsx": script, "tsx": script,
            "python": python, "py": python, "go": go, "golang": go, "rust": rust, "rs": rust,
            "java": jvm, "kotlin": jvm, "kt": jvm, "scala": jvm, "c": c, "cpp": c, "c++": c, "h": c, "objc": c, "cs": jvm, "csharp": jvm,
            "ruby": ruby, "rb": ruby, "sh": shell, "bash": shell, "zsh": shell, "shell": shell, "console": shell,
            "sql": sql, "yaml": yaml, "yml": yaml, "json": json, "css": css, "scss": css,
            "html": html, "xml": html, "svg": html, "vue": html,
        ]
    }()

    private static let string = regex(#""(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'|`[^`\n]*`"#)
    private static let number = regex(#"\b\d+(?:\.\d+)?\b"#)
    private static let word = regex(#"\b[A-Za-z_][A-Za-z0-9_]*\b"#)
    private static let tag = regex(#"</?([\w:-]+)|/?>"#)
    private static let attribute = regex(#"\s([\w:-]+)="#)
    private static let htmlComment = regex(#"<!--.*?(-->|$)"#)

    static func colors(for line: String, language name: String) -> [(NSRange, NSColor)] {
        let language = languages[name] ?? Language(lineComments: ["//", "#"])
        let text = line as NSString
        let all = NSRange(location: 0, length: text.length)
        var colors: [(NSRange, NSColor)] = []

        for match in number.matches(in: line, range: all) { colors.append((match.range, .systemPurple)) }
        for match in word.matches(in: line, range: all) {
            let token = text.substring(with: match.range)
            if language.keywords.contains(language.caseInsensitive ? token.lowercased() : token) {
                colors.append((match.range, .systemPink))
            } else if token.first?.isUppercase == true, !language.caseInsensitive, !language.tags {
                colors.append((match.range, .systemTeal))
            }
        }
        if language.tags {
            for match in tag.matches(in: line, range: all) { colors.append((match.range, .systemBlue)) }
            for match in attribute.matches(in: line, range: all) { colors.append((match.range(at: 1), .systemOrange)) }
        }
        if let keys = language.keys {
            for match in keys.matches(in: line, range: all) { colors.append((match.range(at: 1), .systemTeal)) }
        }
        let strings = string.matches(in: line, range: all).map(\.range)
        for range in strings { colors.append((range, .systemRed)) }

        // Comments last: they win over anything inside them, but a marker inside a string isn't one.
        for marker in language.lineComments {
            var search = NSRange(location: 0, length: text.length)
            while case let found = text.range(of: marker, range: search), found.location != NSNotFound {
                if !strings.contains(where: { NSLocationInRange(found.location, $0) }) {
                    colors.append((NSRange(location: found.location, length: text.length - found.location), .secondaryLabelColor))
                    break
                }
                search = NSRange(location: NSMaxRange(found), length: text.length - NSMaxRange(found))
            }
        }
        if language.tags {
            for match in htmlComment.matches(in: line, range: all) { colors.append((match.range, .secondaryLabelColor)) }
        }
        return colors
    }
}
