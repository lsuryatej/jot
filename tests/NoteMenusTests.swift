import AppKit

// The Pinned Notes and Tie Note submenus and their palette commands.

private final class SilentScripting: ContextScripting {
    func permission(for app: FrontApp, askingUser: Bool) -> AutomationPermission { .denied }
    func ask(_ question: ContextQuestion, of app: FrontApp, timeout: TimeInterval) -> ScriptAnswer { .noAnswer }
}

@MainActor
func runNoteMenusTests() {
    @MainActor func stage(front: FrontApp?) -> (NotesManager, NoteMenus, () -> [UUID]) {
        let manager = makeManager(seed: ["Groceries", "Plan"])
        let ties = TiedNotes(
            scripting: SilentScripting(), front: { front }, notes: { manager.notes }, apply: { manager.applyContexts($0) }
        )
        final class Opened { var ids: [UUID] = [] }
        let opened = Opened()
        let menus = NoteMenus(
            notesManager: manager, tiedNotes: ties,
            target: { manager.currentNoteID }, open: { opened.ids.append($0) }
        )
        return (manager, menus, { opened.ids })
    }
    @MainActor func menu(_ title: String, _ menus: NoteMenus, for id: UUID? = nil) -> NSMenu {
        let menu = menus.items(for: id).first { $0.title == title }!.submenu!
        menus.menuNeedsUpdate(menu)
        return menu
    }
    @MainActor func choose(_ title: String, in menu: NSMenu) {
        guard let item = menu.items.first(where: { $0.title == title }), let action = item.action else {
            return check(false, "\(title) can be chosen")
        }
        NSApplication.shared.sendAction(action, to: item.target, from: item)
    }
    let xcode = FrontApp(bundleID: "com.apple.dt.Xcode", name: "Xcode", pid: 1)

    suite("pinned notes menu: pins, opens with the number's key, and unpins") {
        let (manager, menus, opened) = stage(front: nil)
        let plan = manager.notes[1].id
        choose("Pin Note to ⌘3", in: menu("Pinned Notes", menus))
        equal(manager.notes.map(\.pin), [nil, 3], "the open note takes the number")
        let after = menu("Pinned Notes", menus)
        equal(after.items.first?.title, "Plan", "and is listed first")
        equal(after.items.first?.keyEquivalent, "3", "under its key")
        equal(after.items.first { $0.title == "Pin Note to ⌘3" }?.state, .on, "with its number ticked")
        choose("Plan", in: after)
        equal(opened(), [plan], "choosing it opens it")
        choose("Unpin Note", in: after)
        equal(manager.notes.map(\.pin), [nil, nil], "unpinned")
        check(menu("Pinned Notes", menus).items.last?.action == nil, "and Unpin Note then has nothing to do")
    }

    suite("a card's context menu acts on that card") {
        let (manager, menus, _) = stage(front: xcode)
        let groceries = manager.notes[0].id
        choose("Pin Note to ⌘1", in: menu("Pinned Notes", menus, for: groceries))
        choose("Tie Note to Xcode", in: menu("Tie Note", menus, for: groceries))
        equal(manager.notes.map(\.pin), [1, nil], "not on the current note")
        equal(manager.notes.map { $0.context?.label }, ["Xcode", nil], "likewise the tie")
    }

    suite("tie menu: ties, ticks, unties, and says when there is no app to tie to") {
        let (manager, menus, _) = stage(front: xcode)
        choose("Tie Note to Xcode", in: menu("Tie Note", menus))
        equal(manager.reminderConfirmation, "Opens with Xcode", "says what will happen")
        equal(menu("Tie Note", menus).items.first?.state, .on, "ticked")
        choose("Untie Note from Xcode", in: menu("Tie Note", menus))
        equal(manager.notes.compactMap(\.context).count, 0, "untied")
        let none = menu("Tie Note", stage(front: nil).1)
        equal(none.items.map(\.title), ["Switch to Jot from Another App First"], "no app")
        check(none.items[0].action == nil, "which is not a command")
    }

    suite("palette: pin and tie commands follow the note") {
        let (manager, menus, _) = stage(front: xcode)
        let plan = manager.notes[1].id
        manager.setPin(2, forNoteWithID: plan)
        var actions: [PaletteCommandID: PaletteAction] = [:]
        menus.addPaletteActions(to: &actions, noteID: plan)
        equal(actions[.pin2]?.isAvailable, false, "already there")
        equal(actions[.pin2]?.subtitle, "Now “Plan”", "a taken number says by what")
        equal(actions[.unpinNote]?.isAvailable, true, "can be unpinned")
        equal(actions[.tieToApp]?.title, "Tie Note to Xcode", "the app by name")
        check(actions[.tieToWebsite] == nil && actions[.untieNote] == nil, "nothing that can't be done")
        actions[.tieToApp]?.run()
        actions = [:]
        menus.addPaletteActions(to: &actions, noteID: plan)
        equal(actions[.untieNote]?.title, "Untie Note from Xcode", "then the way back")
        check(actions[.tieToApp] == nil, "and not the same tie again")
        actions = [:]
        menus.addPaletteActions(to: &actions, noteID: nil)
        check(!actions.values.contains { $0.isAvailable }, "nothing without a note")
    }
}
