import Foundation

/// `jot install-cli`: a link to the tool inside Jot.app, somewhere a terminal
/// looks for commands. A link rather than a copy, so that updating Jot updates
/// the command. Never asks for a password and never replaces anything that is
/// not a link to a Jot.app.
///
/// Foundation only: Settings and the command-line tool both use it.
struct CommandLink {
    /// Why no link was made, in words for the user.
    struct Problem: LocalizedError {
        var message: String
        /// The folder would not take it, rather than the place being wrong.
        var isWriteFailure = false
        var errorDescription: String? { message.prefix(1).uppercased() + message.dropFirst() }
    }

    /// For the app itself to make the link. Nil in a build without the tool.
    static func inApp(_ bundle: Bundle = .main) -> CommandLink? {
        let tool = bundle.bundleURL.appendingPathComponent("Contents/Helpers/jot")
        guard FileManager.default.isExecutableFile(atPath: tool.path) else { return nil }
        return CommandLink(executable: tool, home: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// The running tool, with any link to it followed.
    var executable: URL
    var home: URL
    /// The folders of `PATH`. Nil when Jot itself is asking: an app does not
    /// have the user's.
    var path: [String]?
    var shared = "/usr/local/bin"

    /// `place` is a folder, or the link itself for another name; nil picks
    /// one. Returns what to tell the user. Throws a `Problem`.
    func install(at place: String?) throws -> String {
        let target = executable.path
        // macOS runs a freshly downloaded app from a made-up path until it is
        // moved, and that path is gone by the next launch.
        guard !target.contains("/AppTranslocation/") else {
            throw Problem(message: "move Jot to the Applications folder and open it once, then try again.")
        }
        let link = try location(place)

        switch try Self.existing(link.path) {
        case .none: break
        case .link(target): return "\(link.path) is already there.\n" + advice(for: link)
        case .link(let old) where old.hasSuffix("/Jot.app/Contents/Helpers/jot"):
            guard unlink(link.path) == 0 else { throw Self.cannotWrite(link) }
        case .link, .other:
            throw Problem(message: "\(link.path) is already there and is not Jot's, so it was left alone. "
                + "Give another place, such as \(link.path)notes.")
        }
        // Fails if something has turned up there since.
        guard symlink(target, link.path) == 0 else { throw Self.cannotWrite(link) }
        return "\(link.path) now runs \(target).\n" + advice(for: link)
    }

    private func location(_ place: String?) throws -> URL {
        let files = FileManager.default
        var isDirectory: ObjCBool = false
        guard let place else {
            // In every terminal's path already, but often missing on a new Mac
            // or not writable. Homebrew's own folder is left to Homebrew: a
            // link there would stop the cask from making its own.
            if files.isWritableFile(atPath: shared), files.fileExists(atPath: shared, isDirectory: &isDirectory), isDirectory.boolValue {
                return URL(fileURLWithPath: shared).appendingPathComponent("jot")
            }
            let own = home.appendingPathComponent(".local/bin", isDirectory: true)
            guard (try? files.createDirectory(at: own, withIntermediateDirectories: true)) != nil else { throw Self.cannotWrite(own) }
            return own.appendingPathComponent("jot")
        }
        var url = URL(fileURLWithPath: place.hasPrefix("~/") ? home.path + place.dropFirst() : place).standardizedFileURL
        if files.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            url.appendPathComponent("jot", isDirectory: false)
        }
        guard files.fileExists(atPath: url.deletingLastPathComponent().path) else {
            throw Problem(message: "there is no folder \(url.deletingLastPathComponent().path).")
        }
        return url
    }

    private enum Existing {
        case none
        case link(String)
        case other
    }

    /// What is at `path` itself, without following a link.
    private static func existing(_ path: String) throws -> Existing {
        var info = stat()
        guard lstat(path, &info) == 0 else { return .none }
        guard info.st_mode & S_IFMT == S_IFLNK,
              let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { return .other }
        return .link(target)
    }

    private static func cannotWrite(_ url: URL) -> Problem {
        Problem(message: "can't write to \(url.deletingLastPathComponent().path). Give a folder of your own, such as ~/.local/bin.",
                isWriteFailure: true)
    }

    /// What is still needed before typing `jot` runs this one. macOS has
    /// another `jot`, in /usr/bin, and whichever folder comes first wins.
    private func advice(for link: URL) -> String {
        let folder = link.deletingLastPathComponent().path
        guard link.lastPathComponent == "jot" else { return path?.contains(folder) == true ? "" : line(folder) }
        if let path, let mine = path.firstIndex(of: folder) {
            if mine < path.firstIndex(of: "/usr/bin") ?? path.count {
                return "In scripts, the jot that comes with macOS is still /usr/bin/jot.\n"
            }
        } else if path == nil, folder == "/usr/local/bin" {
            return ""
        }
        return "macOS has a jot of its own, which runs unless this folder comes first. " + line(folder)
    }

    private func line(_ folder: String) -> String {
        "Add this to ~/.zshrc and open a new terminal:\n  export PATH=\"\(folder):$PATH\"\n"
    }
}
