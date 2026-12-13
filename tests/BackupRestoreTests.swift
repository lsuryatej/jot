import Foundation

// Restoring from Backups/: listing, the pre-restore safety copy, and the swap.

func runBackupRestoreTests() {
    func tempStore() -> (NoteStore, URL) {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("jot-backup-\(UUID().uuidString)")
        return (NoteStore(fileURL: dir.appendingPathComponent("notes.json"), allowsLegacyMigration: false), dir)
    }

    suite("loading writes a dated backup that is then listed with its count") {
        let (store, _) = tempStore()
        store.save([Note(text: "a"), Note(text: "b"), Note(text: " ")])
        _ = store.load()
        let backups = store.backups()
        equal(backups.count, 1, "one dated backup")
        equal(backups.first?.noteCount, 2, "blank notes aren't counted")
        check(backups.first?.isPreRestore == false, "an ordinary backup")
    }

    suite("restore returns the backup's notes and keeps a pre-restore copy of the current ones") {
        let (store, dir) = tempStore()
        store.save([Note(text: "old one")])
        _ = store.load()
        let backup = store.backups()[0]
        let current = [Note(text: "new work"), Note(text: "more new work")]
        let restored = try? store.restore(backup, replacing: current, now: Date(timeIntervalSince1970: 2_000_000_000))
        equal(restored?.map(\.text), ["old one"], "the backup's notes come back")
        let pre = store.backups().filter(\.isPreRestore)
        equal(pre.count, 1, "a pre-restore copy exists")
        equal(pre.first?.noteCount, 2, "holding the notes that were replaced")
        let unreadable = NoteStore.Backup(url: dir.appendingPathComponent("Backups/missing.json"), date: Date(), noteCount: 0, isPreRestore: false)
        check((try? store.restore(unreadable, replacing: current)) == nil, "a missing backup throws")
    }

    suite("pre-restore copies keep their own rotation of five") {
        let (store, _) = tempStore()
        store.save([Note(text: "seed")])
        _ = store.load()
        let backup = store.backups()[0]
        for i in 0..<8 {
            _ = try? store.restore(backup, replacing: [Note(text: "v\(i)")], now: Date(timeIntervalSince1970: 2_000_000_000 + Double(i)))
        }
        equal(store.backups().filter(\.isPreRestore).count, NoteStore.preRestoreKept, "only the newest five are kept")
        check(store.backups().contains { !$0.isPreRestore }, "and they never push out the ordinary backups")
    }

    suite("NotesManager swaps every note and can switch back") {
        let m = makeManager(seed: ["first", "second"])
        m.setText("edited", at: 0)
        m.flush()
        let original = m.availableBackups().first { !$0.isPreRestore }!
        check(m.restoreBackup(original), "restore succeeds")
        equal(m.notes.map(\.text), ["first", "second"], "the backed-up notes are back")
        let undo = m.availableBackups().first(where: \.isPreRestore)!
        check(m.restoreBackup(undo), "the pre-restore copy restores too")
        equal(m.notes.map(\.text), ["edited", "second"], "which undoes the restore")
    }
}
