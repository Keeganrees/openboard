import AppKit
import OpenBoardCore
import SwiftUI

/// A link in a note to a work item (typed with `#`) or a module (typed with `/`). Notes keep it as a
/// Markdown link with an `openboard:` address, `[WEB-12 Fix the header](openboard://task/<id>)`, so it
/// survives export and reads as a link anywhere. The editor shows only its label, as a chip.
struct NoteReference: Equatable {
    enum Kind: String {
        case task, module
    }

    let kind: Kind
    let id: String

    static let scheme = "openboard"
    /// A reference as Markdown: its label (group 1) and address (group 2).
    static let pattern = try! NSRegularExpression(pattern: #"\[([^\]\n]+)\]\((openboard://(?:task|module)/[^)\s]+)\)"#)

    init(kind: Kind, id: String) {
        self.kind = kind
        self.id = id
    }

    init?(url: URL) {
        guard url.scheme == Self.scheme, let host = url.host(), let kind = Kind(rawValue: host) else { return nil }
        let id = url.lastPathComponent
        guard !id.isEmpty, id != "/" else { return nil }
        self.init(kind: kind, id: id)
    }

    var address: String { "\(Self.scheme)://\(kind.rawValue)/\(id)" }

    /// The Markdown for this reference. Brackets in the label would end it early, so they go.
    func markdown(label: String) -> String {
        let clean = label.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
            .replacingOccurrences(of: "\n", with: " ")
        return "[\(clean)](\(address))"
    }

    /// The references in `line`: their whole ranges and their labels' ranges.
    static func ranges(in line: String) -> [(whole: NSRange, label: NSRange)] {
        let all = NSRange(location: 0, length: (line as NSString).length)
        return pattern.matches(in: line, range: all).map { ($0.range, $0.range(at: 1)) }
    }
}

/// One line in the `#` or `/` list.
struct ReferenceChoice: Identifiable, Equatable {
    let reference: NoteReference
    /// The text the reference shows in the note.
    let label: String
    let title: String
    /// The work item's id, like `WEB-12`.
    var detail: String?
    let symbol: String
    var isDone = false

    var id: String { reference.id }
}

/// What the editor is completing: `#` or `/`, the text typed after it, and where it is.
struct ReferenceQuery: Equatable {
    let kind: NoteReference.Kind
    let text: String
    /// From the `#` or `/` to the caret: what a choice replaces.
    let range: NSRange
    /// The trigger character's line, in the editor's coordinates, to place the list under.
    let anchor: CGRect
}

/// Links a note editor (`MarkdownEditor`) to the list of work items or modules shown under the caret
/// while you type `#` or `/`. The editor fills in `query`; the list reads `choices` and `selection`;
/// arrows, Return, Tab, and Escape reach it through the editor.
@Observable
final class ReferenceCompleter {
    var query: ReferenceQuery? {
        didSet {
            guard query?.kind != oldValue?.kind || query?.text != oldValue?.text else { return }
            choices = query.map { suggest($0.kind, $0.text) } ?? []
            selection = 0
        }
    }
    private(set) var choices: [ReferenceChoice] = []
    var selection = 0

    /// The choices for a kind and the text typed after its trigger.
    @ObservationIgnored var suggest: (NoteReference.Kind, String) -> [ReferenceChoice] = { _, _ in [] }
    /// Opens a reference clicked in the note.
    @ObservationIgnored var open: (NoteReference) -> Void = { _ in }
    @ObservationIgnored weak var coordinator: MarkdownEditor.Coordinator?

    func moveSelection(by offset: Int) {
        guard !choices.isEmpty else { return }
        selection = (selection + offset + choices.count) % choices.count
    }

    func choose(_ index: Int) {
        guard choices.indices.contains(index) else { return }
        coordinator?.insert(choices[index])
    }

    /// Puts the caret at the end of the note's first line, its title.
    func focusTitle() {
        coordinator?.focusFirstLine()
    }
}

extension AppModel {
    /// What `#` (work items) or `/` (modules) offers in a note of `projectID`.
    func referenceChoices(_ kind: NoteReference.Kind, matching query: String, inProject projectID: String) -> [ReferenceChoice] {
        switch kind {
        case .task:
            referenceTasks(matching: query, inProject: projectID).map { task in
                let id = identifier(of: task)
                return ReferenceChoice(
                    reference: NoteReference(kind: .task, id: task.id), label: "\(id) \(task.title)", title: task.title,
                    detail: id, symbol: task.kind.symbol, isDone: task.status == .done
                )
            }
        case .module:
            referenceModules(matching: query, inProject: projectID).map { module in
                ReferenceChoice(
                    reference: NoteReference(kind: .module, id: module.id), label: module.name, title: module.name,
                    symbol: "shippingbox"
                )
            }
        }
    }
}

/// The list under the caret while typing `#` or `/` in a note.
struct ReferencePopup: View {
    let completer: ReferenceCompleter
    static let width: CGFloat = 340

    var body: some View {
        if let query = completer.query {
            GeometryReader { geometry in
                list(for: query)
                    .offset(
                        x: max(0, min(query.anchor.minX - 8, geometry.size.width - Self.width)),
                        y: query.anchor.maxY + 6
                    )
            }
        }
    }

    private func list(for query: ReferenceQuery) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(query.kind == .task ? "Link a Work Item" : "Link a Module")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            if completer.choices.isEmpty {
                Text(emptyText(query))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
            }
            ForEach(Array(completer.choices.enumerated()), id: \.element.id) { index, choice in
                row(choice, isSelected: index == completer.selection)
                    .onTapGesture { completer.choose(index) }
                    .onHover { if $0 { completer.selection = index } }
            }
        }
        .padding(6)
        .frame(width: Self.width, alignment: .leading)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
    }

    private func emptyText(_ query: ReferenceQuery) -> String {
        switch query.kind {
        case .task: query.text.isEmpty ? "No work items in this project yet" : "No work item matches “\(query.text)”"
        case .module: query.text.isEmpty ? "No modules in this project yet" : "No module matches “\(query.text)”"
        }
    }

    private func row(_ choice: ReferenceChoice, isSelected: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: choice.symbol)
                .foregroundStyle(.secondary)
                .frame(width: 16)
            if let detail = choice.detail {
                Text(detail)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Text(choice.title)
                .lineLimit(1)
                .strikethrough(choice.isDone, color: .secondary)
                .foregroundStyle(choice.isDone ? .secondary : .primary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.2) : .clear)
        )
        .contentShape(Rectangle())
    }
}
