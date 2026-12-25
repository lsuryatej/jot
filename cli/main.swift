import Foundation

// The process around `JotCommand`: standard input, the terminal, exiting.

/// Where the tool really is, whatever link it was started through.
let executable = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()

/// The version of the Jot.app this is inside, two folders up.
let info = NSDictionary(contentsOf: executable.deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Info.plist"))

/// Standard input, all of it, or nil if there is none to wait for.
func standardInput(_ kind: JotCommand.Input) -> Data? {
    switch kind {
    case .expected:
        if isatty(STDIN_FILENO) != 0 { FileHandle.standardError.write(Data("Type the text, then Control-D.\n".utf8)) }
    case .ifPiped:
        // A pipe or a file. Not a terminal, and not the open socket some
        // programs give everything they start, which never ends.
        var status = stat()
        guard fstat(STDIN_FILENO, &status) == 0, [S_IFIFO, S_IFREG].contains(status.st_mode & S_IFMT) else { return nil }
    }
    return try? FileHandle.standardInput.readToEnd() ?? Data()
}

/// The terminal's width, nil when the output goes to a file or a program.
func terminalWidth() -> Int? {
    guard isatty(STDOUT_FILENO) != 0 else { return nil }
    var size = winsize()
    guard ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0, size.ws_col > 0 else { return 80 }
    return Int(size.ws_col)
}

let isInTerminal = isatty(STDIN_FILENO) != 0 || isatty(STDERR_FILENO) != 0
let command = JotCommand(
    folder: NotesFolder(notesFile: NoteStore.defaultFileURL(), onWait: {
        if isatty(STDERR_FILENO) != 0 { FileHandle.standardError.write(Data("Waiting for iCloud…\n".utf8)) }
    }),
    width: terminalWidth(),
    readInput: standardInput,
    link: CommandLink(
        executable: executable,
        home: FileManager.default.homeDirectoryForCurrentUser,
        path: isInTerminal ? ProcessInfo.processInfo.environment["PATH"]?.components(separatedBy: ":") : nil),
    version: info?["CFBundleShortVersionString"] as? String ?? "(not inside Jot.app)")

let result = command.run(Array(CommandLine.arguments.dropFirst()))
FileHandle.standardError.write(Data(result.errors.utf8))
FileHandle.standardOutput.write(Data(result.output.utf8))
exit(result.code)
