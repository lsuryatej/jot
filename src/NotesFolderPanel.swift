import AppKit

/// Choosing where the notes folder is, from Settings, the palette or the
/// banner that says it is missing.
@MainActor
enum NotesFolderPanel {
    static func move(_ notesManager: NotesManager) {
        guard let folder = choose(
            prompt: "Move Here",
            message: "Your notes are copied here and checked before Jot switches. The old folder is left as it is."
        ) else { return }
        // Notes loose among somebody's other documents would be a mess, and
        // every Markdown file already there would turn into a note.
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let isInUse = contents.contains { !$0.hasPrefix(".") } && !NoteLibrary.hasIndex(in: folder)
        let destination = isInUse ? folder.appendingPathComponent("Jot Notes", isDirectory: true) : folder
        run(notesManager, "Your notes weren't moved") {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try notesManager.moveNotesFolder(to: destination)
            notesManager.reminderConfirmation = "Notes are now in \(destination.lastPathComponent)"
        }
    }

    /// For a folder that was moved or renamed in Finder.
    static func locate(_ notesManager: NotesManager) {
        guard let folder = choose(
            prompt: "Use This Folder", message: "Choose the folder your notes are in. Nothing is copied."
        ) else { return }
        run(notesManager, "Jot couldn't use that folder") { try notesManager.useNotesFolder(at: folder) }
    }

    private static func choose(prompt: String, message: String) -> URL? {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = prompt
        panel.message = message
        return panel.runModal() == .OK ? panel.url : nil
    }

    private static func run(_ notesManager: NotesManager, _ failure: String, _ work: () throws -> Void) {
        do { try work() } catch {
            let alert = NSAlert()
            alert.messageText = failure
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}
