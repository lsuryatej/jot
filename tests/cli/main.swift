import Foundation

// Stands in for the running app in tests/cli-check.sh: keeps its own list of
// notes, as NotesManager does, and types, pins and saves while `jot` writes to
// the same folder from other processes. Runs until a file called "stop" turns
// up, then prints every line it wrote so that the script can look for them.

guard let path = ProcessInfo.processInfo.environment["JOT_NOTES_FILE"] else { fatalError("JOT_NOTES_FILE is not set") }
let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
let store = NoteStore(allowsLegacyMigration: false)
var notes = store.load()
var written: [String] = []
var conflicts = 0
var slowest = 0.0

func take(_ body: () -> NoteLibrary.Outcome) {
    let start = Date()
    let outcome = body()
    slowest = max(slowest, Date().timeIntervalSince(start))
    if let list = outcome.notes { notes = list }
    conflicts += outcome.conflicts.count
}
func type(_ line: String, in title: String) {
    guard let at = notes.firstIndex(where: { $0.title == title }) else { return }
    notes[at].text += "\n" + line
    written.append(line)
}

var round = 0
while !FileManager.default.fileExists(atPath: directory.appendingPathComponent("stop").path) {
    round += 1
    type("app-own-\(round)", in: "App")
    // Now and then in the note the tool is adding to, which cannot always end
    // in one note but must never end in a missing line.
    if round % 10 == 0 { type("app-shared-\(round)", in: "Shared") }
    if round % 7 == 0 {
        notes.append(Note(text: "app-note-\(round)"))
        written.append("app-note-\(round)")
    }
    if let at = notes.firstIndex(where: { $0.title == "App" }) { notes[at].pin = round % 9 + 1 }
    usleep(UInt32.random(in: 0...20_000))
    take { store.persist(notes, editing: Set(notes.last.map { [$0.id] } ?? [])) }
    if round % 3 == 0 { take { store.check(notes) } }
}
take { store.check(notes) }
if let at = notes.firstIndex(where: { $0.title == "App" }) { notes[at].pin = 9 }
take { store.persist(notes) }
print(written.joined(separator: "\n"))
FileHandle.standardError.write(Data(
    "       app: \(round) rounds, \(conflicts) conflicts, longest wait \(Int(slowest * 1000)) ms\n".utf8))
