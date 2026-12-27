import Foundation

// One note a day, found by its date and not by what it says.

func runDailyNoteTests() {
    func calendar(_ identifier: Calendar.Identifier = .gregorian, zone: String = "Asia/Kolkata") -> Calendar {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }
    let india = calendar()
    let british = Locale(identifier: "en_GB")
    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        india.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }
    func files(_ base: URL) -> [String] {
        NoteLibrary.markdownFiles(in: base.appendingPathComponent("Notes")).sorted()
    }

    suite("the day's key") {
        equal(DailyNote.key(for: at(24, 0), calendar: india), "2026-12-24", "midnight starts the day")
        equal(DailyNote.key(for: at(24, 23, 59), calendar: india), "2026-12-24", "and it lasts until the next")
        equal(DailyNote.key(for: at(24, 1), calendar: calendar(zone: "America/New_York")), "2026-12-23",
              "it is the day on the user's clock")
        for other in [Calendar.Identifier.buddhist, .japanese, .hebrew, .islamicUmmAlQura] {
            equal(DailyNote.key(for: at(24, 12), calendar: calendar(other)), "2026-12-24", "the same in the \(other) calendar")
        }
    }

    suite("the heading") {
        func text(_ locale: String, _ calendar: Calendar) -> String {
            DailyNote.text(for: at(24, 12), calendar: calendar, locale: Locale(identifier: locale))
        }
        equal(text("en_US", india), "# Thursday, December 24, 2026\n", "written the way the user writes dates")
        check(text("en_GB", india).contains("24 December 2026"), "day first in Britain")
        check(text("th_TH", calendar(.buddhist)).contains("2569"), "in the user's own calendar")
        let note = Note(text: text("en_US", india))
        equal(note.title, "Thursday, December 24, 2026", "a heading, so it is the title")
        for locale in ["en_US", "en_GB", "de_DE", "ja_JP", "fr_FR"] {
            let results = MathExpression.evaluateLines([text(locale, india).trimmingCharacters(in: .newlines)])
            check(results.allSatisfy { $0 == nil }, "and not a sum (\(locale))")
        }
    }

    suite("found again, whatever it says") {
        withScratchFolder { base in
            let m = managerOver(base)
            m.currentText = "other"
            let id = m.openDailyNote(on: at(24, 9), calendar: india, locale: british)
            equal(m.currentNoteID, id, "it is on screen")
            check(m.currentText.hasSuffix("2026\n"), "with its heading")
            m.currentText = "# Thursday, retitled\nmilk"
            m.previousNote()
            equal(m.openDailyNote(on: at(24, 22), calendar: india, locale: british), id, "the same note that evening")
            equal(m.currentText, "# Thursday, retitled\nmilk", "as it was left")
            equal(m.notes.count, 2, "and no other")
            m.flush()

            let next = managerOver(base)
            equal(next.openDailyNote(on: at(24, 23), calendar: calendar(.buddhist), locale: Locale(identifier: "th_TH")), id,
                  "nor after a relaunch in another calendar and language")
            equal(next.currentText, "# Thursday, retitled\nmilk", "still as it was left")
        }
    }

    suite("Jot left open past midnight") {
        let m = makeManager(seed: ["other"])
        let yesterday = m.openDailyNote(on: at(24, 23, 59), calendar: india, locale: british)
        m.currentText += "last thing"
        let before = m.currentText
        let today = m.openDailyNote(on: at(25, 0, 1), calendar: india, locale: british)
        check(today != yesterday, "a new day is a new note")
        equal(m.notes.first { $0.id == yesterday }?.text, before, "yesterday's is not touched")
        equal(m.notes.map(\.daily), [nil, "2026-12-24", "2026-12-25"], "each with its own day")
    }

    suite("looking at today's note leaves nothing behind") {
        withScratchFolder { base in
            let m = managerOver(base)
            m.currentText = "other"
            var synced: [Note] = []
            m.onPersist = { synced = $0 }
            let id = m.openDailyNote(on: at(24, 9), calendar: india, locale: british)
            m.flush()
            equal(files(base), ["other.md"], "no file for a note with only its heading")
            check(synced.first { $0.id == id }?.isBlank == true, "sync sees a blank note, which it skips")
            check(m.currentText.hasPrefix("# "), "though the heading is on screen")
            overwrite(base.appendingPathComponent("Notes/other.md"), "other, elsewhere")
            m.checkForExternalChanges()
            check(m.currentNoteID == id && m.currentText.hasPrefix("# "), "and stays there when the folder changes")

            for day in 25...28 { m.openDailyNote(on: at(day, 9), calendar: india, locale: british) }
            equal(m.notes.compactMap(\.daily), ["2026-12-27", "2026-12-28"], "the ones moved on from go, as blank notes do")
            m.flushForTermination()
            equal(managerOver(base).notes.map(\.text), ["other, elsewhere"], "and nothing is there next time")
        }
    }

    suite("moving the notes folder with an untouched daily note open") {
        withScratchFolder { base in
            let m = managerOver(base)
            m.currentText = "other"
            let id = m.openDailyNote(on: at(24, 9), calendar: india, locale: british)
            let folder = base.appendingPathComponent("Elsewhere")
            try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            do { try m.moveNotesFolder(to: folder) } catch { check(false, "moved: \(error)") }
            check(m.currentNoteID == id && m.currentText.hasPrefix("# "), "it stays on screen")
            equal(NoteLibrary.markdownFiles(in: folder), ["other.md"], "and still has no file")
        }
    }

    suite("a daily note is kept once there is something to keep") {
        withScratchFolder { base in
            let m = managerOver(base)
            m.currentText = "other"
            let id = m.openDailyNote(on: at(24, 9), calendar: india, locale: Locale(identifier: "en_US"))
            check(m.append("milk", toNoteWithID: id), "added to, as jot://today?text= would")
            equal(m.currentText, "# Thursday, December 24, 2026\nmilk", "under the heading")
            m.flush()
            equal(files(base), ["Thursday, December 24, 2026.md", "other.md"], "it gets a file")
            m.currentText = "# Thursday, December 24, 2026\n"
            m.previousNote()
            m.goToNote(id: id)
            equal(m.currentNoteID, id, "and is not thrown away for being back to a heading")
            equal(files(base).count, 2, "nor is its file")

            let pinned = m.openDailyNote(on: at(25, 9), calendar: india, locale: british)
            m.setPin(1, forNoteWithID: pinned)
            m.flush()
            equal(files(base).count, 3, "a pin is something to keep")
        }
    }

    suite("a daily note made elsewhere is used") {
        withScratchFolder { base in
            let m = managerOver(base)
            m.currentText = "other"
            m.flush()
            let tool = managerOver(base)
            let made = tool.openDailyNote(on: at(24, 8), calendar: india, locale: british)
            tool.currentText += "from the tool"
            tool.flush()
            equal(m.openDailyNote(on: at(24, 9), calendar: india, locale: british), made, "even before Jot has noticed it")
            equal(m.notes.count, 2, "no second one")
        }
        withScratchFolder { base in
            let m = managerOver(base)
            m.currentText = "other"
            m.flush()
            m.openDailyNote(on: at(24, 9), calendar: india, locale: british)
            let tool = managerOver(base)
            let made = tool.openDailyNote(on: at(24, 10), calendar: india, locale: british)
            tool.currentText += "from the tool"
            tool.flush()
            m.checkForExternalChanges()
            equal(m.notes.compactMap(\.daily), ["2026-12-24"], "one that arrives while an untouched one is open replaces it")
            equal(m.currentNoteID, made, "on screen too")
        }
        withScratchFolder { base in
            let m = managerOver(base)
            m.currentText = "other"
            m.flush()
            let mine = m.openDailyNote(on: at(24, 9), calendar: india, locale: british)
            m.currentText += "typed here"
            let tool = managerOver(base)
            tool.openDailyNote(on: at(24, 10), calendar: india, locale: british)
            tool.currentText += "from the tool"
            tool.flush()
            m.flush()
            equal(m.notes.filter { $0.daily != nil }.map(\.id), [mine], "with text in both, the open one stays today's")
            equal(m.notes.filter { $0.text.contains("typed here") || $0.text.contains("from the tool") }.count, 2,
                  "and both texts are kept")
        }
    }

    suite("deleting today's note") {
        let m = makeManager(seed: ["other"])
        let first = m.openDailyNote(on: at(24, 9), calendar: india, locale: british)
        m.currentText += "written"
        m.deleteNote(at: m.currentIndex)
        let second = m.openDailyNote(on: at(24, 10), calendar: india, locale: british)
        check(first != second, "asking again makes a new one")
        m.noteUndoManager.undo()
        equal(m.notes.filter { $0.daily != nil }.map(\.id), [first], "undo puts the old one back in place of an untouched one")

        m.deleteNote(at: m.currentIndex)
        let third = m.openDailyNote(on: at(24, 11), calendar: india, locale: british)
        m.currentText += "new"
        m.restoreTrashed(id: first)
        equal(m.notes.filter { $0.daily != nil }.map(\.id), [third], "but not of one that has been written in")
        check(m.currentText.hasSuffix("written"), "the old text is still back")

        let empty = makeManager(seed: ["other"])
        empty.openDailyNote(on: at(24, 9), calendar: india, locale: british)
        empty.deleteNote(at: empty.currentIndex)
        equal(empty.trashedNotes.count, 0, "an untouched one does not go to Recently Deleted")
    }

    suite("today's note emptied, heading and all") {
        let m = makeManager(seed: ["other"])
        let id = m.openDailyNote(on: at(24, 9), calendar: india, locale: british)
        m.currentText = ""
        equal(m.openDailyNote(on: at(24, 10), calendar: india, locale: british), id, "is the same note")
        check(m.currentText.hasPrefix("# "), "with its heading back")
    }
}
