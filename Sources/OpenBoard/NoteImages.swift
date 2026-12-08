import AppKit
import OpenBoardCore
import UniformTypeIdentifiers

/// Pictures in a project's notes. Pasting or dropping a picture keeps its bytes in the store
/// (`note_image`) and puts `![](openboard://image/<id>)` on a line of its own; the editor shows the
/// picture there (`MarkdownEditor`), and the Markdown once the caret is on that line.
final class NoteImages {
    static let address = "openboard://image/"
    /// A picture line: the whole line is the Markdown, its id in group 1.
    static let line = try! NSRegularExpression(pattern: #"^[ \t]*!\[[^\]\n]*\]\(openboard://image/([A-Za-z0-9-]+)\)[ \t]*$"#)

    let projectID: String
    private let load: (String) -> NoteImage?
    private let save: (String, Data) -> NoteImage?

    /// Decoded pictures by id, shared by every editor; the system empties it when memory runs short.
    private static let cache = NSCache<NSString, NSImage>()
    /// Ids the store doesn't have, so a missing picture isn't looked up on every key press.
    private var missing: Set<String> = []

    init(projectID: String, load: @escaping (String) -> NoteImage?, save: @escaping (String, Data) -> NoteImage?) {
        self.projectID = projectID
        self.load = load
        self.save = save
    }

    static func markdown(_ id: String) -> String { "![](\(address)\(id))" }

    func image(_ id: String) -> NSImage? {
        if let cached = Self.cache.object(forKey: id as NSString) { return cached }
        guard !missing.contains(id) else { return nil }
        guard let stored = load(id), let image = NSImage(data: stored.data) else {
            missing.insert(id)
            return nil
        }
        Self.cache.setObject(image, forKey: id as NSString)
        return image
    }

    /// Keeps a picture and gives its id, or `nil` when the store refused it (the model shows why).
    func add(_ picture: Picture) -> String? {
        guard let stored = save(picture.mime, picture.data) else { return nil }
        if let image = NSImage(data: picture.data) { Self.cache.setObject(image, forKey: stored.id as NSString) }
        missing.remove(stored.id)
        return stored.id
    }

    /// The size a picture takes in a note `width` wide: its own size in points, smaller to fit.
    static func displaySize(of image: NSImage, width: CGFloat, maxHeight: CGFloat = 560) -> NSSize {
        let natural = image.size
        guard natural.width > 0, natural.height > 0, width > 0 else { return .zero }
        let scale = min(1, width / natural.width, maxHeight / natural.height)
        return NSSize(width: (natural.width * scale).rounded(), height: (natural.height * scale).rounded())
    }

    // MARK: Pasteboard

    struct Picture {
        let data: Data
        let mime: String
    }

    /// The pictures on a pasteboard, or `nil` when it holds text (or files) to paste as usual.
    /// Picture files copied in Finder count; so does a copied picture, unless real text comes with it.
    static func pictures(on pasteboard: NSPasteboard) -> [Picture]? {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            let pictures = urls.compactMap { url -> Picture? in
                guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
                      let data = try? Data(contentsOf: url)
                else { return nil }
                return picture(data, type: type)
            }
            return pictures.isEmpty ? nil : pictures
        }
        if let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            // A picture copied from a browser can come with its address; other text wins.
            let isAddress = !text.contains(where: \.isWhitespace) && (text.hasPrefix("http") || text.hasPrefix("/"))
            if !isAddress { return nil }
        }
        let types: [(NSPasteboard.PasteboardType, UTType)] = [
            (.png, .png), (NSPasteboard.PasteboardType(UTType.jpeg.identifier), .jpeg),
            (NSPasteboard.PasteboardType(UTType.gif.identifier), .gif), (.tiff, .tiff),
            (NSPasteboard.PasteboardType(UTType.heic.identifier), .heic),
        ]
        for (pasteboardType, type) in types {
            if let data = pasteboard.data(forType: pasteboardType), let picture = picture(data, type: type) {
                return [picture]
            }
        }
        return nil
    }

    /// A quick look for a drag in progress, without reading any file: picture files, or a picture
    /// with no text.
    static func mayHoldPictures(_ pasteboard: NSPasteboard) -> Bool {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return urls.contains { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }
        }
        return pasteboard.availableType(from: pasteboardTypes) != nil && pasteboard.string(forType: .string) == nil
    }

    /// The pasteboard types a drop or paste may carry pictures on.
    static let pasteboardTypes: [NSPasteboard.PasteboardType] = [
        .png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier), NSPasteboard.PasteboardType(UTType.gif.identifier),
        NSPasteboard.PasteboardType(UTType.heic.identifier), .fileURL,
    ]

    /// PNG, JPEG, GIF, and WebP stay as they are; anything else (TIFF, HEIC) becomes PNG.
    private static func picture(_ data: Data, type: UTType) -> Picture? {
        for (kept, mime) in [(UTType.png, "image/png"), (.jpeg, "image/jpeg"), (.gif, "image/gif"), (.webP, "image/webp")]
        where type.conforms(to: kept) {
            return Picture(data: data, mime: mime)
        }
        guard let image = NSImage(data: data), let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return nil }
        return Picture(data: png, mime: "image/png")
    }
}

extension AppModel {
    /// The pictures of a project's notes, for its note editor.
    func noteImages(forProject projectID: String) -> NoteImages {
        NoteImages(
            projectID: projectID,
            load: { [store] id in try? store.noteImage(id: id) },
            save: { [weak self] mime, data in
                guard let self else { return nil }
                return attempt { try store.addNoteImage(projectId: projectID, mime: mime, data: data) }
            }
        )
    }
}
