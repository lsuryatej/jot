import Foundation

/// Where a note was left: its selection and how far it was scrolled.
struct NoteViewState: Equatable {
    var selection: NSRange
    var scrollOrigin: CGPoint
}

/// Each note's `NoteViewState` for this session, so switching back to a note
/// puts the caret and the scroll where they were (design review H7).
///
/// Deliberately never persisted: a relaunch opens every note fresh, caret at
/// the end, which is where a quick note is most often continued. Owned by
/// `NotesManager` rather than the editor so it outlives the editor view,
/// which SwiftUI rebuilds when the display mode changes.
final class NoteViewStateStore {
    private var states: [UUID: NoteViewState] = [:]
    /// A note that carries on from another: new id, same text.
    private var continues: [UUID: UUID] = [:]

    subscript(id: UUID) -> NoteViewState? {
        get { states[id] ?? continues[id].flatMap { states[$0] } }
        set { states[id] = newValue }
    }

    /// `id` is the text that was on screen as `previous`, so it opens with the
    /// caret where that was. Looked up when asked, not copied now: the editor
    /// records the note it is leaving just before it opens the next one.
    func carryOn(from previous: UUID, as id: UUID) {
        continues[id] = previous
    }

    func forget(_ id: UUID) {
        states[id] = nil
    }
}
