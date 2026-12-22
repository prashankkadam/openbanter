import AppKit
import Foundation
import UniformTypeIdentifiers

/// A picture or file added to a message before it is sent.
struct Attachment: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    var name: String { url.lastPathComponent }

    /// Picture kinds every assistant accepts directly, with the name each is known by.
    static let pictureKinds = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp"]

    var isPicture: Bool {
        if Attachment.pictureKinds[url.pathExtension.lowercased()] != nil { return true }
        return UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
    }

    /// Where pasted pictures are kept. Files you attach from disk stay where they are.
    static var folder: URL { Setup.supportFolder.appendingPathComponent("attachments") }

    /// Saves a pasted picture as a PNG file and returns where it went.
    static func save(_ image: NSImage) -> URL? {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:])
        else { return nil }
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let directory = folder.appendingPathComponent(UUID().uuidString.prefix(8).lowercased())
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("Pasted \(stamp.string(from: Date())).png")
            try png.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    /// What is on the clipboard that can be attached: copied files, or else a copied picture such as a screenshot.
    /// Plain copied text gives nothing, so it is pasted into the message as usual.
    static func fromPasteboard(_ pasteboard: NSPasteboard) -> [Attachment] {
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let files = urls.filter { url in
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && !isFolder.boolValue
        }
        if !files.isEmpty { return files.map { Attachment(url: $0) } }
        if !urls.isEmpty { return [] }
        let types = pasteboard.types ?? []
        guard types.contains(.png) || types.contains(.tiff), pasteboard.string(forType: .string) == nil,
              let image = NSImage(pasteboard: pasteboard), let saved = save(image)
        else { return [] }
        return [Attachment(url: saved)]
    }

    /// Removes pasted pictures older than a month, so the folder does not grow for ever.
    static func tidy() {
        let files = FileManager.default
        guard let entries = try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let cutoff = Date().addingTimeInterval(-30 * 24 * 3600)
        for entry in entries {
            let changed = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            if changed < cutoff { try? files.removeItem(at: entry) }
        }
    }
}
