import Foundation

/// Notes on Cmd+1 to 9: which note a number opens, and moving numbers about.
/// Pinning says nothing about where a note sits in the list.
enum PinnedNotes {
    static let numbers = 1...9

    static func note(for number: Int, in notes: [Note]) -> Note? {
        numbers.contains(number) ? notes.first { $0.pin == number } : nil
    }

    /// The notes with `number` on this one and on no other. A note holds one
    /// number, so any it had before is free again. Nil when there is no such
    /// note or no such number.
    static func pinning(_ number: Int, to id: UUID, in notes: [Note]) -> [Note]? {
        guard numbers.contains(number), let at = notes.firstIndex(where: { $0.id == id }) else { return nil }
        var notes = notes
        for other in notes.indices where notes[other].pin == number { notes[other].pin = nil }
        notes[at].pin = number
        return notes
    }
}

/// The things only one note can have at a time: a pin, a tie, a day.
enum NoteClaims {
    /// The list with every pin, tie and date on one note only. Whichever note
    /// had it in `before` keeps it, so one that arrives (restored, or from the
    /// folder) never takes it from the note using it now; otherwise the first
    /// in the list does. Only ever takes a claim off, never touches text.
    static func oneOfEach(_ notes: [Note], before: [Note] = []) -> [Note] {
        let before = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var notes = notes
        settle(\.pin, in: &notes, before, same: ==)
        settle(\.context, in: &notes, before, same: ContextRules.isSame)
        settle(\.daily, in: &notes, before, same: ==)
        return notes
    }

    private static func settle<Claim>(
        _ claim: WritableKeyPath<Note, Claim?>, in notes: inout [Note], _ before: [UUID: Note],
        same: (Claim, Claim) -> Bool
    ) {
        let claimants = notes.indices.filter { notes[$0][keyPath: claim] != nil }
        guard claimants.count > 1 else { return }
        func hadIt(_ at: Int) -> Bool {
            guard let now = notes[at][keyPath: claim], let then = before[notes[at].id]?[keyPath: claim] else { return false }
            return same(now, then)
        }
        var taken: [Claim] = []
        for at in claimants.filter(hadIt) + claimants.filter({ !hadIt($0) }) {
            guard let wanted = notes[at][keyPath: claim] else { continue }
            if taken.contains(where: { same($0, wanted) }) {
                notes[at][keyPath: claim] = nil
            } else {
                taken.append(wanted)
            }
        }
    }
}
