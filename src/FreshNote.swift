import Foundation

/// Whether the hotkey opens a new note because Jot has not been used for a
/// while. The rule alone; `NotesManager.openFreshNoteIfIdle` carries it out.
enum FreshNote {
    /// The setting. Raw values are minutes and are what gets stored.
    enum Delay: Int, CaseIterable {
        case off = 0
        case fiveMinutes = 5
        case fifteenMinutes = 15
        case oneHour = 60

        static let `default`: Delay = .off

        var title: String {
            switch self {
            case .off: return "Off"
            case .fiveMinutes: return "After 5 Minutes"
            case .fifteenMinutes: return "After 15 Minutes"
            case .oneHour: return "After 1 Hour"
            }
        }
    }

    enum Answer: Equatable {
        case stay
        case freshNote
    }

    /// How long after a countdown ends the hotkey is taken as an answer to it.
    static let ringingTime: TimeInterval = 60

    struct Situation {
        var delay: Delay
        /// Jot is in use for as long as it is on screen, and whenever a note
        /// is written to, even while hidden (Collect Clipboard, `jot://append`).
        /// Nil while it is on screen.
        var lastUsed: Date?
        var now: Date
        /// A note tied to what the user is doing is about to be shown.
        var tiedNoteMatched = false
        var isTimerRinging = false
        /// Something is half written: an input method's unfinished word, or
        /// Collect Clipboard adding to a note.
        var isEditing = false
        var isOpenNoteBlank = false
    }

    static func answer(for situation: Situation) -> Answer {
        guard situation.delay != .off, let lastUsed = situation.lastUsed,
              !situation.tiedNoteMatched, !situation.isTimerRinging,
              !situation.isEditing, !situation.isOpenNoteBlank
        else { return .stay }
        // A clock set back gives a negative time, which is not a long one.
        let idle = situation.now.timeIntervalSince(lastUsed)
        return idle >= TimeInterval(situation.delay.rawValue * 60) ? .freshNote : .stay
    }
}
