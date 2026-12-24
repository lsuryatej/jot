import Foundation

// Opening on a new note after Jot has not been used for a while.

func runFreshNoteTests() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func situation(_ delay: FreshNote.Delay, minutes: Double?) -> FreshNote.Situation {
        FreshNote.Situation(delay: delay, lastUsed: minutes.map { now.addingTimeInterval(-$0 * 60) }, now: now)
    }

    suite("fresh note: how long is long enough") {
        equal(FreshNote.Delay.default, .off, "off unless asked for")
        equal(FreshNote.Delay.allCases.map(\.rawValue), [0, 5, 15, 60], "the choices")
        equal(FreshNote.answer(for: situation(.off, minutes: 10_000)), .stay, "off means off")
        for delay in FreshNote.Delay.allCases.dropFirst() {
            let limit = Double(delay.rawValue)
            equal(FreshNote.answer(for: situation(delay, minutes: limit - 0.1)), .stay, "just under \(delay.rawValue)")
            equal(FreshNote.answer(for: situation(delay, minutes: limit)), .freshNote, "\(delay.rawValue) minutes")
        }
        equal(FreshNote.answer(for: situation(.fiveMinutes, minutes: nil)), .stay, "never while on screen")
        equal(FreshNote.answer(for: situation(.fiveMinutes, minutes: -90)), .stay, "nor after the clock went back")
    }

    suite("fresh note: what comes first") {
        let changes: [(String, (inout FreshNote.Situation) -> Void)] = [
            ("a tied note", { $0.tiedNoteMatched = true }),
            ("a ringing timer", { $0.isTimerRinging = true }),
            ("something half typed", { $0.isEditing = true }),
            ("a note that is blank already", { $0.isOpenNoteBlank = true }),
        ]
        for (name, change) in changes {
            var s = situation(.fiveMinutes, minutes: 30)
            change(&s)
            equal(FreshNote.answer(for: s), .stay, name)
        }
    }

    suite("a fresh note is a blank one, not one more") {
        let m = makeManager(seed: ["a", "b"])
        m.openFreshNote()
        equal(m.texts, ["a", "b", ""], "made when there is none")
        m.openFreshNote()
        equal(m.notes.count, 3, "already there")
        let blank = m.currentNoteID
        m.currentIndex = 0
        m.openFreshNote()
        equal(m.currentNoteID, blank, "the one that is there is used")
        equal(m.notes.count, 3, "and not added to")

        m.setPin(1, forNoteWithID: m.notes[2].id)
        m.openFreshNote()
        check(m.currentNoteID != blank && m.currentText.isEmpty, "a pinned blank note is not up for grabs")
        equal(m.notes.compactMap(\.pin), [1], "and keeps its pin")
    }

    suite("a fresh note if Jot has been idle") {
        let m = makeManager(seed: ["a"])
        let later = Date(timeIntervalSinceNow: 1200), hidden = Date(timeIntervalSinceNow: -10)
        func open(_ delay: FreshNote.Delay = .fifteenMinutes, hiddenSince: Date? = hidden, tied: Bool = false,
                  editing: Bool = false, now: Date = later) -> Bool {
            m.openFreshNoteIfIdle(after: delay, hiddenSince: hiddenSince, tiedNoteMatched: tied, isEditing: editing, now: now)
        }
        check(!open(.off), "off")
        check(!open(.oneHour), "not long enough")
        check(!open(hiddenSince: nil), "on screen")
        check(!open(tied: true), "a tied note wins")
        check(!open(editing: true), "half typed")
        m.clipboardCollectionCount = 0
        check(!open(), "collecting the clipboard into the open note")
        m.clipboardCollectionCount = nil
        equal(m.texts, ["a"], "none of which added a note")
        check(open(), "idle")
        equal(m.texts, ["a", ""], "a fresh note")
        check(!open(), "and only one")
    }

    suite("writing to a note is using Jot, even while it is hidden") {
        let m = makeManager(seed: ["a"])
        let hidden = Date(timeIntervalSinceNow: -3600)
        m.append("b", toNoteWithID: m.notes[0].id)
        check(!m.openFreshNoteIfIdle(after: .fifteenMinutes, hiddenSince: hidden, tiedNoteMatched: false), "just added to")
        check(m.openFreshNoteIfIdle(after: .fifteenMinutes, hiddenSince: hidden, tiedNoteMatched: false,
                                    now: Date(timeIntervalSinceNow: 1000)), "a while after that")
    }

    suite("a timer that rings keeps its note") {
        let m = makeManager(seed: ["a"])
        let hidden = Date(timeIntervalSinceNow: -3600)
        m.currentText = "20m timer"
        func open(in minutes: Double) -> Bool {
            m.openFreshNoteIfIdle(after: .fiveMinutes, hiddenSince: hidden, tiedNoteMatched: false,
                                  now: Date(timeIntervalSinceNow: minutes * 60))
        }
        check(!open(in: 21), "at its end and not yet seen to")
        m.timerDidFire()
        check(!open(in: 0.5), "just rung")
        check(open(in: 6), "but not for ever")
    }

    suite("a countdown still running does not hold the note") {
        let m = makeManager(seed: ["a"])
        m.currentText = "60m timer"
        let end = m.activeTimerEnd
        check(m.openFreshNoteIfIdle(after: .fiveMinutes, hiddenSince: Date(), tiedNoteMatched: false,
                                    now: Date(timeIntervalSinceNow: 600)), "a fresh note")
        equal(m.activeTimerEnd, end, "and it keeps counting")
    }
}
