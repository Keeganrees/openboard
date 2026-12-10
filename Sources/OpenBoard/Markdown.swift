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
/// With `images` (project notes), pasted or dropped pictures go in the note (`NoteImages.swift`).
///
/// Code blocks: `///` on an empty line opens one (it becomes a ```` ``` ```` fence; type a language
/// after it), and a line of only `///` closes it on Return. Inside, Return keeps the indent and Tab
/// indents; the code is colored by `CodeHighlighter` in the code font (`CodeFont`), with ligatures.
struct MarkdownEditor: NSViewRepresentable {
    @Binding var text: String
    var placeholder = ""
    /// Drawn on an empty `# ` first line, like "Untitled".
    var titlePlaceholder: String?
    /// Type sizes: `.compact` for work item notes, `.document` for project notes.
    var scale: MarkdownScale = .compact
    var completer: ReferenceCompleter?
    var images: NoteImages?
    @AppStorage(SettingKey.codeFont) private var codeFont = ""
    @AppStorage(SettingKey.codeLigatures) private var codeLigatures = true
    /// Called when the editor gains (true) or loses (false) the keyboard.
    var onFocusChange: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// The type sizes with the code font from Settings.
    private var effectiveScale: MarkdownScale {
        var effective = scale
        effective.codeFamily = codeFont
        effective.ligatures = codeLigatures
        return effective
    }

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
        view.scale = effectiveScale
        view.images = images
        // Links take their look from the styler: a plain link is underlined there, a reference is a chip.
        view.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        view.string = text
        view.typingAttributes = MarkdownStyler.baseAttributes(effectiveScale)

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
        guard let view = scroll.documentView as? NSTextView, var layout = view.layoutManager, var container = view.textContainer,
              let width = proposal.width, width > 0
        else { return nil }
        // SwiftUI also asks about widths the editor doesn't have (its smallest, on every key press).
        // Those are measured aside: re-wrapping the text on screen for each made typing lag.
        if abs(width - view.frame.width) > 0.5 {
            (layout, container) = context.coordinator.measuring(view, width: width - view.textContainerInset.width * 2)
        }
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
        if view.images?.projectID != images?.projectID || (view.images == nil) != (images == nil) {
            view.images = images
            context.coordinator.restyle()
        }
        if view.scale != effectiveScale {
            view.scale = effectiveScale
            context.coordinator.restyle()
        }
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

        /// The text's length when last styled.
        private var styledLength = 0
        /// A second layout of the same text, for `sizeThatFits`.
        private var measure: (layout: NSLayoutManager, container: NSTextContainer)?

        init(_ parent: MarkdownEditor) { self.parent = parent }

        func measuring(_ view: NSTextView, width: CGFloat) -> (NSLayoutManager, NSTextContainer) {
            let size = NSSize(width: width, height: .greatestFiniteMagnitude)
            if let measure {
                if measure.container.size.width != width { measure.container.size = size }
                return measure
            }
            let layout = NSLayoutManager()
            layout.delegate = self
            let container = NSTextContainer(size: size)
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            view.textStorage?.addLayoutManager(layout)
            measure = (layout, container)
            return (layout, container)
        }

        func textDidChange(_ notification: Notification) {
            guard let view else { return }
            parent.text = view.string
            restyle()
            updateCompletion()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view else { return }
            // While typing, this arrives before `textDidChange`, which styles: once is enough.
            if view.textStorage?.length == styledLength, currentActiveRange(view) != activeRange { restyle() }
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
            styledLength = storage.length
            let images = view.images
            let changed = MarkdownStyler.update(storage, active: activeRange, scale: view.scale) { images?.image($0) != nil }
            // The caret's line too: an edit can move lines without changing any attribute.
            for range in changed + [activeRange].compactMap({ $0 }) {
                // A hidden or shown character needs new glyphs, which an attribute change alone doesn't make.
                let lines = linesToLayOut(range, in: storage)
                for layout in storage.layoutManagers {
                    layout.invalidateGlyphs(forCharacterRange: lines, changeInLength: 0, actualCharacterRange: nil)
                    layout.invalidateLayout(forCharacterRange: lines, actualCharacterRange: nil)
                }
            }
            view.typingAttributes = MarkdownStyler.baseAttributes(view.scale)
            // Not `needsDisplay`: that makes the text view lay out the whole note before it returns, once
            // per selection change, and TextKit then regenerates the glyphs again and again (about 4 s
            // for a 23,000-character note, long enough to freeze the app while selecting text to copy).
            view.redraw()
        }

        /// The lines of `range` and one before, widened over neighbors that start with hidden
        /// characters: TextKit lays those out with the line above, so the two go together.
        private func linesToLayOut(_ range: NSRange, in storage: NSTextStorage) -> NSRange {
            let text = storage.string as NSString
            func startsHidden(_ location: Int) -> Bool {
                location < text.length && storage.attribute(.markdownHidden, at: location, effectiveRange: nil) != nil
            }
            var lines = text.paragraphRange(for: range)
            while lines.location > 0 {
                lines = NSUnionRange(text.paragraphRange(for: NSRange(location: lines.location - 1, length: 0)), lines)
                if !startsHidden(lines.location) { break }
            }
            while NSMaxRange(lines) < text.length, startsHidden(NSMaxRange(lines)) {
                lines = NSUnionRange(lines, text.paragraphRange(for: NSRange(location: NSMaxRange(lines), length: 0)))
            }
            return lines
        }

        /// A picture line's last line fragment grows to hold the picture: under the Markdown while the
        /// caret is on the line, in its place otherwise.
        func layoutManager(
            _ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
            lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
            in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange
        ) -> Bool {
            guard let storage = layoutManager.textStorage, let view, let images = view.images else { return false }
            let characters = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            guard characters.location < storage.length else { return false }
            var run = NSRange()
            guard let id = storage.attribute(.markdownImage, at: characters.location, effectiveRange: &run) as? String,
                  NSMaxRange(characters) >= NSMaxRange(run), let image = images.image(id)
            else { return false }
            let size = NoteImages.displaySize(of: image, width: textContainer.size.width)
            let gap = MarkdownTextView.pictureGap
            let hidden = storage.attribute(.markdownHidden, at: NSMaxRange(run) - 1, effectiveRange: nil) != nil
            if hidden {
                lineFragmentRect.pointee.size.height = size.height + gap * 2
                lineFragmentUsedRect.pointee.size = NSSize(width: size.width, height: size.height + gap * 2)
            } else {
                lineFragmentRect.pointee.size.height += size.height + gap * 2
                lineFragmentUsedRect.pointee.size.height += size.height + gap * 2
            }
            return true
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
    var scale = MarkdownScale.compact
    /// Pictures of the note's project; `nil` where pictures can't go (work item notes).
    var images: NoteImages? {
        didSet { updateDragTypeRegistration() }
    }
    /// Space above and below a picture.
    static let pictureGap: CGFloat = 6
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

    // MARK: Code blocks

    /// The language of the code block holding `location`'s line (`""` without one), or `nil` when the
    /// line isn't inside a block. A fence line itself isn't inside.
    func codeBlockLanguage(at location: Int) -> String? {
        let text = string as NSString
        let target = text.paragraphRange(for: NSRange(location: min(location, text.length), length: 0)).location
        var language: String?
        var index = 0
        while index < target {
            let line = text.paragraphRange(for: NSRange(location: index, length: 0))
            let raw = text.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.hasPrefix("```") {
                if language != nil {
                    language = nil
                } else if !(raw.count > 6 && raw.hasSuffix("```")) {
                    // ```code``` on one line is inline code, not a fence.
                    language = String(raw.dropFirst(3)).trimmingCharacters(in: .whitespaces).lowercased()
                }
            }
            index = NSMaxRange(line)
        }
        return language
    }

    /// The line holding `location`, without its line break.
    private func lineContent(at location: Int) -> NSRange {
        let text = string as NSString
        var line = text.paragraphRange(for: NSRange(location: min(location, text.length), length: 0))
        while line.length > 0, text.character(at: NSMaxRange(line) - 1) == 10 || text.character(at: NSMaxRange(line) - 1) == 13 {
            line.length -= 1
        }
        return line
    }

    /// `///` typed on an empty line outside code becomes a fence that opens a block.
    override func insertText(_ insertion: Any, replacementRange: NSRange) {
        super.insertText(insertion, replacementRange: replacementRange)
        let typed = (insertion as? String) ?? (insertion as? NSAttributedString)?.string
        guard typed == "/" else { return }
        let caret = selectedRange()
        let line = lineContent(at: caret.location)
        guard caret.length == 0, caret.location == NSMaxRange(line), (string as NSString).substring(with: line) == "///",
              codeBlockLanguage(at: line.location) == nil
        else { return }
        super.insertText("```", replacementRange: line)
    }

    /// In a code block Return keeps the line's indent (one more after an opening bracket), and a line
    /// of only `///` closes the block, unless it carries on a `///` doc comment from the line above.
    override func insertNewline(_ sender: Any?) {
        let selection = selectedRange()
        guard selection.length == 0, let language = codeBlockLanguage(at: selection.location) else {
            super.insertNewline(sender)
            return
        }
        let text = string as NSString
        let line = lineContent(at: selection.location)
        let raw = text.substring(with: line)
        if raw.trimmingCharacters(in: .whitespaces) == "///" {
            var continuesDocComment = false
            if line.location > 0 {
                let above = text.substring(with: lineContent(at: line.location - 1)).trimmingCharacters(in: .whitespaces)
                continuesDocComment = above.hasPrefix("///")
            }
            if !continuesDocComment {
                insertText("```", replacementRange: line)
                setSelectedRange(NSRange(location: line.location + 3, length: 0))
                super.insertNewline(sender)
                return
            }
        }
        let beforeCaret = text.substring(with: NSRange(location: line.location, length: selection.location - line.location))
        let indent = String(beforeCaret.prefix { $0 == " " || $0 == "\t" })
        let trimmed = beforeCaret.trimmingCharacters(in: .whitespaces)
        let opens = trimmed.last.map { "{[(".contains($0) } == true
            || (["python", "py", "yaml", "yml"].contains(language) && trimmed.hasSuffix(":"))
        let extra = opens ? String(repeating: " ", count: CodeHighlighter.indent(for: language)) : ""
        super.insertNewline(sender)
        if !(indent + extra).isEmpty { insertText(indent + extra, replacementRange: selectedRange()) }
    }

    /// Tab indents in a code block (every selected line, if several), with spaces.
    override func insertTab(_ sender: Any?) {
        guard let language = codeBlockLanguage(at: selectedRange().location) else {
            super.insertTab(sender)
            return
        }
        let unit = String(repeating: " ", count: CodeHighlighter.indent(for: language))
        let selection = selectedRange()
        let text = string as NSString
        if selection.length == 0 || text.substring(with: selection).contains("\n") == false {
            insertText(unit, replacementRange: selection)
        } else {
            shiftLines(in: selection, by: unit)
        }
    }

    /// ⇧Tab takes one indent off the selected lines of a code block.
    override func insertBacktab(_ sender: Any?) {
        guard let language = codeBlockLanguage(at: selectedRange().location) else {
            super.insertBacktab(sender)
            return
        }
        shiftLines(in: selectedRange(), by: nil, width: CodeHighlighter.indent(for: language))
    }

    /// Adds `unit` before each line of `selection`, or with `nil` removes up to `width` leading spaces.
    private func shiftLines(in selection: NSRange, by unit: String?, width: Int = 0) {
        let text = string as NSString
        let lines = text.paragraphRange(for: selection)
        var starts: [Int] = []
        text.enumerateSubstrings(in: lines, options: [.byParagraphs, .substringNotRequired]) { _, line, _, _ in starts.append(line.location) }
        var shifted = 0
        // Last line first, so earlier positions stay right.
        for start in starts.reversed() {
            if let unit {
                insertText(unit, replacementRange: NSRange(location: start, length: 0))
                shifted += (unit as NSString).length
            } else {
                var count = 0
                while count < width, start + count < text.length, text.character(at: start + count) == 32 { count += 1 }
                if count == 0, start < text.length, text.character(at: start) == 9 { count = 1 }
                if count > 0 {
                    insertText("", replacementRange: NSRange(location: start, length: count))
                    shifted -= count
                }
            }
        }
        setSelectedRange(NSRange(location: lines.location, length: max(0, lines.length + shifted)))
    }

    /// Puts a fenced block of `code` on lines of its own in place of `range`. With no code the caret
    /// waits inside the block; otherwise it goes to the line after.
    func insertFencedBlock(_ code: String, language: String, replacing range: NSRange) {
        let text = string as NSString
        let lineStart = text.paragraphRange(for: NSRange(location: range.location, length: 0)).location
        let before = range.location > lineStart ? "\n" : ""
        let end = NSMaxRange(range)
        let nextIsNewline = end < text.length && text.character(at: end) == 10
        let body = code.trimmingCharacters(in: .newlines)
        let opening = before + "```" + language + "\n"
        insertText(opening + body + "\n```" + (nextIsNewline ? "" : "\n"), replacementRange: range)
        if body.isEmpty {
            setSelectedRange(NSRange(location: range.location + (opening as NSString).length, length: 0))
        } else if nextIsNewline {
            setSelectedRange(NSRange(location: selectedRange().location + 1, length: 0))
        }
    }

    /// Format › Code Block: fences the selected lines (naming their language when it's clear), or
    /// opens an empty block at the caret.
    static func insertCodeBlock() {
        guard let view = styleTarget else { return }
        view.window?.makeFirstResponder(view)
        let selection = view.selectedRange()
        guard view.codeBlockLanguage(at: selection.location) == nil else { return }
        if selection.length == 0 {
            view.insertFencedBlock("", language: "", replacing: selection)
        } else {
            let text = view.string as NSString
            let lines = view.lineContent(at: NSMaxRange(selection) - 1)
            let range = NSUnionRange(view.lineContent(at: selection.location), lines)
            let code = text.substring(with: range)
            view.insertFencedBlock(code, language: CodeHighlighter.guess(code) ?? "", replacing: range)
        }
    }

    /// Format › Paste as Code Block: the clipboard's text as a fenced block, with its language when
    /// the copy says it (VS Code) or the code makes it clear.
    static func pasteAsCodeBlock() {
        guard let view = styleTarget, let code = NSPasteboard.general.string(forType: .string) else { return }
        view.window?.makeFirstResponder(view)
        if view.codeBlockLanguage(at: view.selectedRange().location) != nil {
            view.insertText(code, replacementRange: view.selectedRange())
            return
        }
        let language = editorLanguage(on: .general) ?? CodeHighlighter.guess(code) ?? ""
        view.insertFencedBlock(code, language: language, replacing: view.selectedRange())
    }

    /// The language VS Code (and editors built on it, like Cursor) records with a copy.
    static func editorLanguage(on pasteboard: NSPasteboard) -> String? {
        guard let data = pasteboard.data(forType: NSPasteboard.PasteboardType("vscode-editor-data")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let mode = object["mode"] as? String
        else { return nil }
        let names = ["typescriptreact": "tsx", "javascriptreact": "jsx", "shellscript": "bash", "plaintext": "", "markdown": "md"]
        return names[mode] ?? mode
    }

    // MARK: Pasting and dropping

    /// Pictures go in the note, and multi-line code copied from VS Code goes in as a code block.
    override func paste(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        if images != nil, let pictures = NoteImages.pictures(on: pasteboard) {
            insertPictures(pictures)
            return
        }
        let selection = selectedRange()
        if let code = pasteboard.string(forType: .string), code.contains("\n"), let language = Self.editorLanguage(on: pasteboard),
           codeBlockLanguage(at: selection.location) == nil,
           !(string as NSString).substring(with: lineContent(at: selection.location)).trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            insertFencedBlock(code, language: language, replacing: selection)
            return
        }
        super.paste(sender)
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        let types = super.readablePasteboardTypes
        guard images != nil else { return types }
        return types + NoteImages.pasteboardTypes.filter { !types.contains($0) }
    }

    override func dragOperation(for dragInfo: NSDraggingInfo, type: NSPasteboard.PasteboardType) -> NSDragOperation {
        if images != nil, NoteImages.mayHoldPictures(dragInfo.draggingPasteboard) { return .copy }
        return super.dragOperation(for: dragInfo, type: type)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard images != nil, let pictures = NoteImages.pictures(on: sender.draggingPasteboard) else {
            return super.performDragOperation(sender)
        }
        window?.makeFirstResponder(self)
        let point = convert(sender.draggingLocation, from: nil)
        setSelectedRange(NSRange(location: characterIndexForInsertion(at: point), length: 0))
        insertPictures(pictures)
        return true
    }

    /// Keeps the pictures and puts their Markdown on lines of their own at the caret, the caret on
    /// the line after.
    func insertPictures(_ pictures: [NoteImages.Picture]) {
        guard let images else { return }
        let ids = pictures.compactMap(images.add)
        guard !ids.isEmpty else { return }
        let text = string as NSString
        let range = selectedRange()
        let lineStart = text.paragraphRange(for: NSRange(location: range.location, length: 0)).location
        let before = range.location > lineStart ? "\n" : ""
        let end = NSMaxRange(range)
        let nextIsNewline = end < text.length && text.character(at: end) == 10
        insertText(before + ids.map(NoteImages.markdown).joined(separator: "\n") + (nextIsNewline ? "" : "\n"), replacementRange: range)
        if nextIsNewline { setSelectedRange(NSRange(location: selectedRange().location + 1, length: 0)) }
    }

    /// On a picture's line the caret stays as tall as the text, not the picture under it.
    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        var rect = rect
        let line = lineContent(at: selectedRange().location)
        if let storage = textStorage, line.length > 0,
           storage.attribute(.markdownImage, at: line.location, effectiveRange: nil) != nil {
            let font = storage.attribute(.font, at: line.location, effectiveRange: nil) as? NSFont ?? scale.bodyFont
            rect.size.height = min(rect.height, ceil(font.ascender - font.descender + font.leading))
        }
        super.drawInsertionPoint(in: rect, color: color, turnedOn: flag)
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

    /// Nothing, on purpose. On a Mac with a Touch Bar, AppKit calls this for nearly every line it lays
    /// out (about 500 times per selection in a long note), and each call walks the selected text's
    /// fonts: 25 s for one selection in an 18,700-character note, which froze the app around every
    /// copy. The editor is plain text, so there are no Touch Bar formatting controls to keep current.
    override func updateTextTouchBarItems() {}

    /// Repaints the editor without making TextKit lay out the whole note first.
    func redraw() { setNeedsDisplay(bounds, avoidAdditionalLayout: true) }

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
        drawNumberGuides(layout: layout, container: container, storage: storage)
        drawPictures(in: rect)
        window?.invalidateCursorRects(for: self)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let index = codeBlocks.firstIndex(where: { copyButtonRect(for: $0.panel).insetBy(dx: -4, dy: -4).contains(point) }) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(codeBlocks[index].code, forType: .string)
            copiedBlock = index
            redraw()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.copiedBlock = nil
                self?.redraw()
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
            .font: scale.bodyFont,
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        (placeholder as NSString).draw(at: NSPoint(x: textContainerInset.width, y: textContainerInset.height), withAttributes: attributes)
    }
}

extension MarkdownTextView {
    /// A line under each list number, down beside the lines its item owns to just above the next
    /// number at its indent (1. to 2.), or to the foot of the last item's last line. The styler indents
    /// those lines past the number (`MarkdownStyler.styleNumberedItems`), so the line runs unbroken;
    /// it pauses only beside a code block or picture, which span the note.
    fileprivate func drawNumberGuides(layout: NSLayoutManager, container: NSTextContainer, storage: NSTextStorage) {
        let origin = textContainerOrigin
        let gap: CGFloat = 4
        func digitRect(at location: Int) -> NSRect {
            let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: location, length: 1), actualCharacterRange: nil)
            return layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
        }
        var wide = codeBlocks.map(\.panel)
        storage.enumerateAttribute(.markdownImage, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value != nil, let frame = pictureFrame(for: range) { wide.append(frame) }
        }
        let path = NSBezierPath()
        storage.enumerateAttribute(.markdownNumber, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let guide = value as? NumberGuide, range.location + guide.length < storage.length else { return }
            let end = range.location + guide.length
            let digit = digitRect(at: range.location)
            let lineX = digit.midX
            let top = digit.maxY + gap
            let bottom: CGFloat
            if guide.toNumber {
                bottom = digitRect(at: end).minY - gap
            } else {
                let glyph = layout.glyphIndexForCharacter(at: end)
                bottom = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).maxY + origin.y
            }
            guard bottom - top > 2 else { return }
            // Code blocks and pictures span the note, so the line pauses beside them.
            let gaps = wide.filter { $0.minX <= lineX + 3 && $0.maxX >= lineX - 3 }.map { ($0.minY - gap)...($0.maxY + gap) }
            var y = top
            for pause in gaps.sorted(by: { $0.lowerBound < $1.lowerBound }) where pause.upperBound > y && pause.lowerBound < bottom {
                if pause.lowerBound - y > 2 {
                    path.move(to: NSPoint(x: lineX, y: y))
                    path.line(to: NSPoint(x: lineX, y: pause.lowerBound))
                }
                y = max(y, pause.upperBound)
            }
            if bottom - y > 2 {
                path.move(to: NSPoint(x: lineX, y: y))
                path.line(to: NSPoint(x: lineX, y: bottom))
            }
        }
        guard !path.isEmpty else { return }
        path.lineWidth = 1.5
        path.lineCapStyle = .round
        NSColor.tertiaryLabelColor.withAlphaComponent(0.8).setStroke()
        path.stroke()
    }

    /// Where a picture line's picture is drawn: at the foot of its line fragment, as wide as fits.
    fileprivate func pictureFrame(for range: NSRange) -> NSRect? {
        guard range.length > 0, let layout = layoutManager, let container = textContainer, let storage = textStorage,
              let id = storage.attribute(.markdownImage, at: range.location, effectiveRange: nil) as? String,
              let image = images?.image(id) else { return nil }
        let glyph = layout.glyphIndexForCharacter(at: NSMaxRange(range) - 1)
        let fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let size = NoteImages.displaySize(of: image, width: container.size.width)
        return NSRect(
            x: textContainerOrigin.x + fragment.minX,
            y: textContainerOrigin.y + fragment.maxY - Self.pictureGap - size.height,
            width: size.width, height: size.height
        )
    }

    /// Each picture line's picture, at the foot of its line fragment (`layoutManager(_:shouldSetLineFragmentRect:…)`).
    fileprivate func drawPictures(in dirty: NSRect) {
        guard let images, let storage = textStorage else { return }
        storage.enumerateAttribute(.markdownImage, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let id = value as? String, let image = images.image(id), let frame = pictureFrame(for: range), frame.intersects(dirty) else { return }
            let shape = NSBezierPath(roundedRect: frame, xRadius: 8, yRadius: 8)
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            NSGraphicsContext.restoreGraphicsState()
            // A hairline edge, so a white screenshot doesn't melt into a white page.
            let edge = NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: 7.5, yRadius: 7.5)
            edge.lineWidth = 1
            NSColor.separatorColor.setStroke()
            edge.stroke()
        }
    }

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
            .font: scale.titleFont,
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
    /// A picture line: the id of the picture drawn under (or in place of) its Markdown.
    static let markdownImage = NSAttributedString.Key("OAMarkdownImage")
    /// A numbered list item's number (on its digits): a `NumberGuide`, for the line drawn under it.
    static let markdownNumber = NSAttributedString.Key("OAMarkdownNumber")
}

/// Where the line under a list number ends: just above the next number (`toNumber`), or at the foot
/// of the line holding the last character the item owns. `length` counts from the number to there.
nonisolated final class NumberGuide: NSObject {
    let length: Int
    let toNumber: Bool
    init(length: Int, toNumber: Bool) {
        self.length = length
        self.toNumber = toNumber
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? NumberGuide else { return false }
        return other.length == length && other.toNumber == toNumber
    }

    override var hash: Int { length }
}

/// The editor's type sizes. A `# ` first line is the title (a project note's name).
struct MarkdownScale: Equatable {
    var body: CGFloat
    var code: CGFloat
    var title: CGFloat
    /// `#` to `######`.
    var headings: [CGFloat]
    /// Settings › Appearance › Code font (`SettingKey.codeFont`) and ligatures.
    var codeFamily = ""
    var ligatures = true

    /// Work item notes: room is short in the task panel and sheet.
    static let compact = MarkdownScale(body: NSFont.systemFontSize + 1, code: NSFont.systemFontSize, title: 22, headings: [22, 18, 16, 15, 14, 14])
    /// Project notes: a page of their own, read like a document.
    static let document = MarkdownScale(body: 17, code: 15, title: 34, headings: [30, 24, 20, 18, 17, 17])

    /// Every size times `factor`, for zooming project notes.
    func zoomed(_ factor: CGFloat) -> MarkdownScale {
        func sized(_ size: CGFloat) -> CGFloat { (size * factor).rounded() }
        var zoomed = self
        zoomed.body = sized(body)
        zoomed.code = sized(code)
        zoomed.title = sized(title)
        zoomed.headings = headings.map(sized)
        return zoomed
    }

    var bodyFont: NSFont { NSFont.systemFont(ofSize: body) }
    var codeFont: NSFont { CodeFont.font(codeFamily, size: code, ligatures: ligatures) }
    /// The `.ligature` value for code: 1 lets the font join `=>` and the like, 0 keeps them apart.
    var codeLigature: Int { ligatures ? 1 : 0 }
    var titleFont: NSFont { NSFont.systemFont(ofSize: title, weight: title > headings[0] ? .bold : .semibold) }
    func headingFont(level: Int) -> NSFont {
        NSFont.systemFont(ofSize: headings[min(max(level, 1), 6) - 1], weight: .semibold)
    }
}

/// Sets the attributes Live Preview needs: styles everywhere, and hidden characters and symbols on
/// lines outside `active`.
enum MarkdownStyler {
    static func baseAttributes(_ scale: MarkdownScale) -> [NSAttributedString.Key: Any] {
        [.font: scale.bodyFont, .foregroundColor: NSColor.labelColor]
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // The patterns are constants; a typo should fail loudly in development.
        try! NSRegularExpression(pattern: pattern)
    }

    private static let heading = regex(#"^(#{1,6})\s+"#)
    private static let check = regex(#"^(\s*)([-*+])\s+\[([ xX])\]\s+"#)
    private static let bullet = regex(#"^(\s*)([-*+])\s+"#)
    private static let numbered = regex(#"^(\s*)(\d+)[.)]\s+"#)
    private static let quote = regex(#"^>\s?"#)
    private static let rule = regex(#"^\s*(-{3,}|\*{3,}|_{3,})\s*$"#)
    private static let code = regex(#"`([^`\n]+)`"#)
    private static let fence = regex(#"^\s*(```)"#)
    private static let oneLineFence = regex(#"^\s*(```)(.+?)(```)\s*$"#)
    private static let bold = regex(#"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
    private static let italic = regex(#"(?<![*_\w])([*_])(?=[^\s*_])(.+?)(?<=[^\s*_])\1(?![*_\w])"#)
    private static let strike = regex(#"~~(?=\S)(.+?)(?<=\S)~~"#)
    private static let link = regex(#"\[([^\]\n]+)\]\(([^)\s]+)\)"#)

    /// Styles a copy of the text and moves only what differs into `storage`, so a key press lays out
    /// the lines it changed instead of the whole note. Returns the changed ranges.
    static func update(
        _ storage: NSTextStorage, active: NSRange?, scale: MarkdownScale, hasImage: @escaping (String) -> Bool
    ) -> [NSRange] {
        let styled = NSTextStorage(string: storage.string)
        style(styled, active: active, scale: scale, hasImage: hasImage)
        var changes: [NSRange] = []
        var index = 0
        while index < storage.length {
            // Core Foundation's calls compare the dictionaries as they are, without copying each into Swift.
            var old = CFRange(), new = CFRange()
            let current = CFAttributedStringGetAttributes(storage, index, &old)
            let wanted = CFAttributedStringGetAttributes(styled, index, &new)
            let end = min(old.location + old.length, new.location + new.length)
            if !CFEqual(current, wanted) { changes.append(NSRange(location: index, length: end - index)) }
            index = end
        }
        // Grouped edits count as one range from the first to the last, so a few go one by one.
        let grouped = changes.count > 32
        if grouped { storage.beginEditing() }
        for range in changes { storage.setAttributes(styled.attributes(at: range.location, effectiveRange: nil), range: range) }
        if grouped { storage.endEditing() }
        return changes
    }

    /// `hasImage` says whether a picture id can be shown; a picture line without one stays text.
    static func style(
        _ storage: NSTextStorage, active: NSRange?, scale: MarkdownScale = .compact, hasImage: @escaping (String) -> Bool = { _ in false }
    ) {
        let codeFont = scale.codeFont
        let ligature = scale.codeLigature
        let text = storage.string as NSString
        let all = NSRange(location: 0, length: text.length)
        storage.beginEditing()
        storage.setAttributes(baseAttributes(scale), range: all)
        var inFence = false
        var language = ""
        var block = 0
        // Each block's code (between its fences) and language, colored once the lines are styled.
        var codeStart = 0
        var blocks: [(range: NSRange, language: String)] = []
        text.enumerateSubstrings(in: all, options: [.byParagraphs, .substringNotRequired]) { _, line, enclosing, _ in
            let isActive = active.map { NSIntersectionRange($0, line).length > 0 || ($0.length == 0 && $0.location == line.location) } ?? false
            let raw = text.substring(with: line)
            let local = NSRange(location: 0, length: (raw as NSString).length)
            func absolute(_ range: NSRange) -> NSRange { NSRange(location: line.location + range.location, length: range.length) }
            // ```code``` on one line is inline code, not a fence.
            if !inFence, let match = oneLineFence.firstMatch(in: raw, range: local) {
                storage.addAttributes([.font: codeFont, .ligature: ligature, .backgroundColor: codeBackground], range: absolute(match.range(at: 2)))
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
                    codeStart = NSMaxRange(enclosing)
                } else {
                    blocks.append((NSRange(location: codeStart, length: max(0, line.location - codeStart)), language))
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
                storage.addAttributes([.font: codeFont, .ligature: ligature, .paragraphStyle: codeParagraph, .markdownCodeBlock: block], range: line)
                return
            }
            // A picture: its Markdown shows only with the caret on the line; the picture shows always.
            if let match = NoteImages.line.firstMatch(in: raw, range: local) {
                let id = (raw as NSString).substring(with: match.range(at: 1))
                if hasImage(id) {
                    storage.addAttributes([.markdownImage: id, .foregroundColor: NSColor.secondaryLabelColor], range: line)
                    if !isActive {
                        // All but the first character take no room; that one stays as a clear glyph,
                        // since a line with no glyphs at all is laid out inside the line before it.
                        storage.addAttribute(.foregroundColor, value: NSColor.clear, range: NSRange(location: line.location, length: 1))
                        storage.addAttribute(.markdownHidden, value: true, range: NSRange(location: line.location + 1, length: line.length - 1))
                    }
                    return
                }
            }
            styleLine(storage, raw: raw, line: line, isActive: isActive, scale: scale)
        }
        if inFence { blocks.append((NSRange(location: codeStart, length: max(0, text.length - codeStart)), language)) }
        styleNumberedItems(storage)
        for (range, language) in blocks where range.length > 0 {
            for token in CodeHighlighter.tokens(in: text.substring(with: range), language: language) {
                let colored = NSRange(location: range.location + token.range.location, length: token.range.length)
                storage.addAttribute(.foregroundColor, value: token.kind.color, range: colored)
            }
        }
        storage.endEditing()
    }

    private static let codeBackground = NSColor.secondaryLabelColor.withAlphaComponent(0.12)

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

    /// A numbered item owns the lines under it: every line up to the next number at its indent
    /// (1. to 2.), or, for the last item, the lines indented under it (and a paragraph running on
    /// straight after it). Those lines are indented to start where the item's text starts, so the
    /// guide under the number (`MarkdownTextView.drawNumberGuides`) runs down beside them unbroken.
    /// Code blocks and pictures keep their place; the guide pauses beside them.
    private static func styleNumberedItems(_ storage: NSTextStorage) {
        struct Line {
            let range: NSRange
            /// Leading spaces and tabs.
            let leading: NSRange
            let isBlank: Bool
            let codeBlock: Int?
            let isPicture: Bool
            /// The digits and the whole marker ("2. "), in the document.
            let number: (value: Int, digits: NSRange, marker: NSRange)?
            /// A heading, list item, quote, rule, fence, or picture: never a paragraph running on.
            let startsBlock: Bool
        }
        let text = storage.string as NSString
        var lines: [Line] = []
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: [.byParagraphs, .substringNotRequired]) { _, range, _, _ in
            let raw = text.substring(with: range)
            let local = NSRange(location: 0, length: (raw as NSString).length)
            func absolute(_ r: NSRange) -> NSRange { NSRange(location: range.location + r.location, length: r.length) }
            let codeBlock = range.length > 0 ? storage.attribute(.markdownCodeBlock, at: range.location, effectiveRange: nil) as? Int : nil
            let isPicture = range.length > 0 && storage.attribute(.markdownImage, at: range.location, effectiveRange: nil) != nil
            var number: (value: Int, digits: NSRange, marker: NSRange)?
            if codeBlock == nil, !isPicture, let match = numbered.firstMatch(in: raw, range: local),
               let value = Int((raw as NSString).substring(with: match.range(at: 2))) {
                let digits = match.range(at: 2)
                number = (value, absolute(digits), absolute(NSRange(location: digits.location, length: NSMaxRange(match.range) - digits.location)))
            }
            let startsBlock = codeBlock != nil || isPicture || number != nil
                || [heading, check, bullet, quote, rule, fence].contains { $0.firstMatch(in: raw, range: local) != nil }
            let leading = (raw as NSString).range(of: "^[ \\t]*", options: .regularExpression)
            lines.append(Line(
                range: range, leading: absolute(leading), isBlank: raw.trimmingCharacters(in: .whitespaces).isEmpty,
                codeBlock: codeBlock, isPicture: isPicture, number: number, startsBlock: startsBlock
            ))
        }
        guard lines.contains(where: { $0.number != nil }) else { return }

        // Widths as drawn, trailing spaces included (a measured string drops them, so measure with an x after).
        func width(_ range: NSRange) -> CGFloat {
            guard range.length > 0 else { return 0 }
            let measured = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
            let x = NSAttributedString(string: "x", attributes: storage.attributes(at: NSMaxRange(range) - 1, effectiveRange: nil))
            let plain = x.size().width
            measured.append(x)
            return measured.size().width - plain
        }
        var indent = [CGFloat](repeating: 0, count: lines.count)
        var hang = [CGFloat?](repeating: nil, count: lines.count)
        for (index, line) in lines.enumerated() {
            guard let number = line.number else { continue }
            // The next number at this indent, if the list goes on before a shallower number ends it.
            var sibling: Int?
            for next in lines.indices.dropFirst(index + 1) {
                guard let other = lines[next].number else { continue }
                if lines[next].leading.length < line.leading.length { break }
                if lines[next].leading.length == line.leading.length {
                    if other.value == number.value + 1 { sibling = next }
                    break
                }
            }
            // The lines the item owns.
            var last = index
            if let sibling {
                last = sibling - 1
                while last > index, lines[last].isBlank { last -= 1 }
            } else {
                var afterBlank = false
                var block: Int?
                for next in lines.indices.dropFirst(index + 1) {
                    let candidate = lines[next]
                    if candidate.isBlank { afterBlank = true; continue }
                    let owned = (block != nil && candidate.codeBlock == block)
                        || candidate.leading.length > line.leading.length
                        || (!afterBlank && !candidate.startsBlock)
                    guard owned else { break }
                    block = candidate.codeBlock ?? block
                    last = next
                    afterBlank = false
                }
            }
            // The item's text starts after its marker; its own lines wrap to there, and the lines it owns start there.
            let content = indent[index] + width(line.leading) + width(number.marker)
            hang[index] = content
            if last > index {
                for owned in (index + 1)...last where !lines[owned].isBlank && lines[owned].codeBlock == nil && !lines[owned].isPicture {
                    let start = indent[owned] + width(lines[owned].leading)
                    if start < content { indent[owned] += content - start }
                }
            }
            let guide: NumberGuide? = if let sibling, let next = lines[sibling].number {
                NumberGuide(length: next.digits.location - number.digits.location, toNumber: true)
            } else if last > index {
                NumberGuide(length: NSMaxRange(lines[last].range) - 1 - number.digits.location, toNumber: false)
            } else {
                nil
            }
            if let guide { storage.addAttribute(.markdownNumber, value: guide, range: number.digits) }
        }
        for (index, line) in lines.enumerated() where line.range.length > 0 && (indent[index] > 0 || hang[index] != nil) {
            let current = storage.attribute(.paragraphStyle, at: line.range.location, effectiveRange: nil) as? NSParagraphStyle ?? .default
            let style = current.mutableCopy() as! NSMutableParagraphStyle
            style.firstLineHeadIndent += indent[index]
            style.headIndent = max(style.headIndent + indent[index], hang[index] ?? indent[index] + width(line.leading))
            storage.addAttribute(.paragraphStyle, value: style, range: line.range)
        }
    }

    private static func styleLine(_ storage: NSTextStorage, raw: String, line: NSRange, isActive: Bool, scale: MarkdownScale) {
        let codeFont = scale.codeFont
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
            let font = level == 1 && line.location == 0 ? scale.titleFont : scale.headingFont(level: level)
            storage.addAttribute(.font, value: font, range: line)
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
            storage.addAttributes([.font: codeFont, .ligature: scale.codeLigature, .backgroundColor: codeBackground], range: absolute(match.range(at: 1)))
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
                let font = value as? NSFont ?? scale.bodyFont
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
