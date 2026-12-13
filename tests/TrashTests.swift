import Foundation

// Tests for the Recently Deleted store. The list logic is exercised through
// the pure static helpers; disk behaviour uses a throwaway directory so a run
// never touches real Application Support.

private func makeTrashTempDirectory() -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("JotTrashTests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

func runTrashTests() {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000.25)
    let day: TimeInterval = 86_400

    suite("TrashStore.adding") {
        let blank = Note(text: "  \n\t ")
        equal(TrashStore.adding(blank, at: 0, now: now, to: []).count, 0, "blank note is not added")

        let a = Note(text: "alpha")
        let b = Note(text: "beta")
        var items = TrashStore.adding(a, at: 2, now: now, to: [])
        items = TrashStore.adding(b, at: 0, now: now.addingTimeInterval(5), to: items)
        equal(items.map(\.id), [b.id, a.id], "newest first")
        equal(items.last?.originalIndex, 2, "original index kept")
        equal(items.last?.deletedAt, now, "deletedAt is the given now")

        // Same timestamp: the just-added one still leads.
        let c = Note(text: "gamma")
        let sameTime = TrashStore.adding(c, at: 0, now: now.addingTimeInterval(5), to: items)
        equal(sameTime.first?.id, c.id, "just-added wins a timestamp tie")

        var edited = a
        edited.text = "alpha, edited"
        let replaced = TrashStore.adding(edited, at: 4, now: now.addingTimeInterval(10), to: items)
        equal(replaced.count, 2, "re-trashing same id does not duplicate")
        equal(replaced.first?.note.text, "alpha, edited", "re-trashed entry replaces old one")
        equal(replaced.first?.originalIndex, 4, "re-trashed entry carries new index")
        equal(replaced.filter { $0.id == a.id }.count, 1, "exactly one entry for the id")

        var full: [TrashedNote] = []
        var notes: [Note] = []
        for i in 0..<TrashStore.capacity {
            let n = Note(text: "note \(i)")
            notes.append(n)
            full = TrashStore.adding(n, at: i, now: now.addingTimeInterval(Double(i)), to: full)
        }
        equal(full.count, 200, "cap is 200")
        let extra = Note(text: "one too many")
        let capped = TrashStore.adding(extra, at: 0, now: now.addingTimeInterval(1_000), to: full)
        equal(capped.count, 200, "cap holds after one more add")
        equal(capped.first?.id, extra.id, "newest kept at cap")
        check(!capped.contains { $0.id == notes[0].id }, "oldest dropped at cap")
        check(capped.contains { $0.id == notes[1].id }, "second oldest survives")
    }

    suite("TrashStore.purged") {
        func item(_ ageDays: Double, _ text: String) -> TrashedNote {
            TrashedNote(note: Note(text: text), deletedAt: now.addingTimeInterval(-ageDays * day), originalIndex: 0)
        }
        let fresh = item(1, "fresh")
        let atWeek = item(7, "exactly a week")
        let pastWeek = TrashedNote(note: Note(text: "just past a week"),
                                   deletedAt: now.addingTimeInterval(-7 * day - 1), originalIndex: 0)
        let atMonth = item(30, "exactly a month")
        let pastMonth = item(31, "past a month")
        let pastQuarter = item(91, "past a quarter")
        let ancient = item(5_000, "ancient")
        let all = [fresh, atWeek, pastWeek, atMonth, pastMonth, pastQuarter, ancient]

        equal(TrashStore.purged(all, retention: .week, now: now).map(\.id),
              [fresh.id, atWeek.id], "week keeps up to exactly 7 days")
        equal(TrashStore.purged(all, retention: .month, now: now).map(\.id),
              [fresh.id, atWeek.id, pastWeek.id, atMonth.id], "month keeps up to exactly 30 days")
        equal(TrashStore.purged(all, retention: .quarter, now: now).map(\.id),
              [fresh.id, atWeek.id, pastWeek.id, atMonth.id, pastMonth.id], "quarter drops 91 days")
        equal(TrashStore.purged(all, retention: .never, now: now), all, "never keeps everything")
        equal(TrashStore.purged([], retention: .week, now: now).count, 0, "purging empty is empty")
    }

    suite("TrashRetention") {
        equal(TrashRetention.week.days, 7, "week is 7 days")
        equal(TrashRetention.month.days, 30, "month is 30 days")
        equal(TrashRetention.quarter.days, 90, "quarter is 90 days")
        equal(TrashRetention.never.days, nil, "never has no days")
        equal(TrashRetention.default, .month, "default is 30 days")
        check(TrashRetention.allCases.allSatisfy { !$0.title.isEmpty }, "every case has a title")
        equal(TrashRetention(rawValue: "quarter"), .quarter, "raw value round-trips")
    }

    suite("TrashStore.removing") {
        let a = TrashedNote(note: Note(text: "a"), deletedAt: now, originalIndex: 0)
        let b = TrashedNote(note: Note(text: "b"), deletedAt: now, originalIndex: 1)
        equal(TrashStore.removing(id: a.id, from: [a, b]).map(\.id), [b.id], "removes matching id")
        equal(TrashStore.removing(id: UUID(), from: [a, b]).count, 2, "unknown id is a no-op")
    }

    suite("TrashStore disk") {
        let dir = makeTrashTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("trash.json")
        let store = TrashStore(fileURL: url)

        equal(store.load().count, 0, "missing file loads as empty")

        let styled = Note(text: "keep me\nsecond line", fontName: "Menlo", fontSize: 15.5, cardHeight: 212)
        let plain = Note(text: "plain")
        var items = TrashStore.adding(plain, at: 3, now: now, to: [])
        items = TrashStore.adding(styled, at: 1, now: now.addingTimeInterval(60), to: items)
        store.save(items)
        let loaded = store.load()
        equal(loaded, items, "round-trip preserves every field")
        equal(loaded.first?.note.id, styled.id, "round-trip keeps id")
        equal(loaded.first?.note.text, styled.text, "round-trip keeps text")
        equal(loaded.first?.note.fontName, "Menlo", "round-trip keeps fontName")
        equal(loaded.first?.note.fontSize, 15.5, "round-trip keeps fontSize")
        equal(loaded.first?.note.cardHeight, 212, "round-trip keeps cardHeight")
        equal(loaded.last?.originalIndex, 3, "round-trip keeps originalIndex")

        // Saved oldest first on purpose: load must still return newest first.
        store.save(items.reversed())
        equal(store.load().map(\.id), [styled.id, plain.id], "load sorts newest first")

        // Nested directory that does not exist yet.
        let nested = TrashStore(fileURL: dir.appendingPathComponent("a/b/trash.json"))
        nested.save(items)
        equal(nested.load().count, 2, "save creates missing directories")

        let notesURL = dir.appendingPathComponent("notes.json")
        let notesBytes = Data("[{\"id\":\"\(UUID().uuidString)\",\"text\":\"live\"}]".utf8)
        try? notesBytes.write(to: notesURL)
        let garbage = Data("{ not json".utf8)
        try? garbage.write(to: url)
        equal(store.load().count, 0, "corrupt file loads as empty")
        check(!FileManager.default.fileExists(atPath: url.path), "corrupt file moved out of the way")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let quarantined = names.filter { $0.hasPrefix("trash.unreadable-") && $0.hasSuffix(".json") }
        equal(quarantined.count, 1, "corrupt file quarantined as trash.unreadable-<stamp>.json")
        if let name = quarantined.first {
            equal(try? Data(contentsOf: dir.appendingPathComponent(name)), garbage, "quarantined bytes intact")
        }
        equal(try? Data(contentsOf: notesURL), notesBytes, "notes.json untouched by trash failure")

        // A second corrupt load in the same second must not overwrite the first.
        try? garbage.write(to: url)
        _ = store.load()
        let names2 = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        equal(names2.filter { $0.hasPrefix("trash.unreadable-") }.count, 2, "second quarantine keeps the first")

        try? Data().write(to: url)
        equal(store.load().count, 0, "empty file loads as empty")
        check(FileManager.default.fileExists(atPath: url.path), "empty file is not quarantined")
    }

    suite("TrashStore.defaultFileURL") {
        let expected = NoteStore.defaultFileURL().deletingLastPathComponent()
            .appendingPathComponent("trash.json")
        equal(TrashStore.defaultFileURL(), expected, "trash.json sits beside notes.json")
        if let override = ProcessInfo.processInfo.environment["JOT_NOTES_FILE"] {
            equal(TrashStore.defaultFileURL().deletingLastPathComponent().path,
                  URL(fileURLWithPath: override).deletingLastPathComponent().path,
                  "JOT_NOTES_FILE override redirects trash.json")
        }
    }
}
