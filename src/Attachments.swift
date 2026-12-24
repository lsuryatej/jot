import Foundation
import AppKit

/// The image files themselves: where they are, reading and writing them.
/// The markdown that points at them is in `ImageReference.swift`.
extension Attachments {
    /// The folder image paths are relative to.
    ///
    /// The notes folder once notes live in one; until then (a migration that
    /// did not verify, a test with only `JOT_NOTES_FILE` set) the directory
    /// `notes.json` is in, which is where 1.7 kept them.
    static var baseURL: URL {
        NoteStore.activeNotesFolder ?? NoteStore.defaultFileURL().deletingLastPathComponent()
    }

    static func directoryURL(base: URL = Attachments.baseURL) -> URL {
        base.appendingPathComponent(directoryName, isDirectory: true)
    }

    // MARK: - Writing

    /// Saves image data and returns the note-relative path.
    @discardableResult
    static func save(_ image: NSImage, in directory: URL = Attachments.directoryURL()) throws -> String {
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:])
        else {
            throw CocoaError(.fileWriteUnknown)
        }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = "\(UUID().uuidString).png"
        try png.write(to: directory.appendingPathComponent(name), options: .atomic)
        return "\(directoryName)/\(name)"
    }

    static func image(at path: String, in base: URL = Attachments.baseURL) -> NSImage? {
        if let image = NSImage(contentsOf: base.appendingPathComponent(path)) { return image }
        // An image added by 1.7 after this version copied the folder is only
        // in the old place. A backup can bring back a note that points at one.
        let old = NoteStore.defaultFileURL().deletingLastPathComponent()
        guard old != base, NoteStore.activeNotesFolder == base else { return nil }
        return NSImage(contentsOf: old.appendingPathComponent(path))
    }

    /// Natural display width for a freshly pasted image, capped so a screenshot
    /// does not arrive three times wider than the note.
    static func defaultWidth(for image: NSImage, maximum: CGFloat = 320) -> CGFloat {
        max(48, min(image.size.width, maximum))
    }
}
