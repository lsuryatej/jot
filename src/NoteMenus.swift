import AppKit

/// The Pinned Notes and Tie Note submenus, and the palette's versions of what
/// is in them. Both lists depend on the note and on the app the user came
/// from, so they are filled in as they open.
@MainActor
final class NoteMenus: NSObject, NSMenuDelegate {
    static let pinnedTitle = "Pinned Notes"
    static let tieTitle = "Tie Note"

    private let notesManager: NotesManager
    private let tiedNotes: TiedNotes
    /// The note a command means: the focused card in Screen Edge, where there
    /// is no current note.
    private let target: () -> UUID?
    private let open: (UUID) -> Void

    init(
        notesManager: NotesManager, tiedNotes: TiedNotes,
        target: @escaping () -> UUID?, open: @escaping (UUID) -> Void
    ) {
        self.notesManager = notesManager
        self.tiedNotes = tiedNotes
        self.target = target
        self.open = open
    }

    /// New items every time: the menu bar and the status item's menu each
    /// need their own. `noteID` fixes the note, for a card's context menu.
    func items(for noteID: UUID? = nil) -> [NSMenuItem] {
        [Self.pinnedTitle, Self.tieTitle].map { title in
            let menu = TargetedMenu(title: title)
            menu.noteID = noteID
            menu.delegate = self
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = menu
            return item
        }
    }

    private final class TargetedMenu: NSMenu { var noteID: UUID? }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let noteID = (menu as? TargetedMenu)?.noteID ?? target()
        menu.removeAllItems()
        if menu.title == Self.pinnedTitle { fillPins(menu, noteID) } else { fillTies(menu, noteID) }
    }

    private func note(_ id: UUID?) -> Note? { notesManager.notes.first { $0.id == id } }

    private static func label(_ note: Note) -> String { String(note.title.prefix(48)) }

    // MARK: - Pins

    private func fillPins(_ menu: NSMenu, _ noteID: UUID?) {
        for number in PinnedNotes.numbers {
            guard let pinned = PinnedNotes.note(for: number, in: notesManager.notes) else { continue }
            add(Self.label(pinned), to: menu, key: "\(number)") { [open] in open(pinned.id) }
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let current = note(noteID)
        for number in PinnedNotes.numbers {
            let item = add("Pin Note to ⌘\(number)", to: menu, isEnabled: current != nil) { [weak self] in
                self?.pin(number, noteID)
            }
            item.state = current?.pin == number ? .on : .off
        }
        menu.addItem(.separator())
        add("Unpin Note", to: menu, isEnabled: current?.pin != nil) { [weak self] in self?.unpin(noteID) }
    }

    private func pin(_ number: Int, _ noteID: UUID?) {
        guard let noteID, notesManager.setPin(number, forNoteWithID: noteID) else { return }
        notesManager.reminderConfirmation = "Pinned to ⌘\(number)"
    }

    private func unpin(_ noteID: UUID?) {
        guard let noteID else { return }
        notesManager.unpin(noteWithID: noteID)
        notesManager.reminderConfirmation = "Note unpinned"
    }

    // MARK: - Ties

    private func fillTies(_ menu: NSMenu, _ noteID: UUID?) {
        guard let current = note(noteID) else {
            add("No Note Selected", to: menu, isEnabled: false) {}
            return
        }
        let offers = tiedNotes.offers(for: current.id)
        addTies(offers, to: menu, current.id)
        // The website or folder by name, if Jot may already ask for it. The
        // answer can come while the menu is open.
        tiedNotes.nameOffers(for: current.id) { [weak self, weak menu] named in
            guard let self, let menu else { return }
            menu.removeAllItems()
            self.addTies(named, to: menu, current.id)
        }
    }

    private func addTies(_ offers: [TieOffer], to menu: NSMenu, _ noteID: UUID) {
        for offer in offers {
            add(offer.title, to: menu) { [weak self] in self?.tie(offer, noteID) }.state = offer.isTied ? .on : .off
        }
        if offers.isEmpty { add("Switch to Jot from Another App First", to: menu, isEnabled: false) {} }
        if let blocked = tiedNotes.blockedApp {
            menu.addItem(.separator())
            add("Allow Jot to Ask \(blocked.name)…", to: menu) { NSWorkspace.shared.open(TieProblem.automationSettings) }
        }
        if let title = tiedNotes.untieTitle(for: noteID) {
            menu.addItem(.separator())
            add(title, to: menu) { [weak self] in self?.untie(noteID) }
        }
    }

    private func tie(_ offer: TieOffer, _ noteID: UUID) {
        tiedNotes.tie(offer, to: noteID) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .tied(let context, let movedFrom):
                self.notesManager.reminderConfirmation = movedFrom == nil
                    ? "Opens with \(context.label)" : "Opens with \(context.label), instead of another note"
            case .failed(let problem):
                self.show(problem)
            }
        }
    }

    private func untie(_ noteID: UUID) {
        tiedNotes.untie(noteID)
        notesManager.reminderConfirmation = "Note untied"
    }

    private func show(_ problem: TieProblem) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "The note wasn’t tied"
        alert.informativeText = problem.message
        alert.addButton(withTitle: "OK")
        if case .denied = problem { alert.addButton(withTitle: "Open System Settings") }
        if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.open(TieProblem.automationSettings) }
    }

    // MARK: - Palette

    func addPaletteActions(to actions: inout [PaletteCommandID: PaletteAction], noteID: UUID?) {
        let current = note(noteID)
        for number in PinnedNotes.numbers {
            guard let command = PaletteCommandID.pin(number) else { continue }
            let holder = PinnedNotes.note(for: number, in: notesManager.notes)
            actions[command] = PaletteAction(
                subtitle: holder.map { "Now “\(Self.label($0))”" }, isAvailable: current != nil && current?.pin != number
            ) { [weak self] in self?.pin(number, noteID) }
        }
        actions[.unpinNote] = PaletteAction(isAvailable: current?.pin != nil) { [weak self] in self?.unpin(noteID) }

        guard let current else { return }
        for offer in tiedNotes.offers(for: current.id) where !offer.isTied {
            let command: PaletteCommandID
            switch offer.kind {
            case .app: command = .tieToApp
            case .website: command = .tieToWebsite
            case .folder: command = .tieToFolder
            }
            actions[command] = PaletteAction(title: offer.title) { [weak self] in self?.tie(offer, current.id) }
        }
        if let title = tiedNotes.untieTitle(for: current.id) {
            actions[.untieNote] = PaletteAction(title: title) { [weak self] in self?.untie(current.id) }
        }
    }

    // MARK: - Items

    /// A menu item holds its target weakly, so the closure travels as its
    /// represented object.
    private final class Run { let body: () -> Void; init(_ body: @escaping () -> Void) { self.body = body } }

    @discardableResult
    private func add(
        _ title: String, to menu: NSMenu, key: String = "", isEnabled: Bool = true, _ body: @escaping () -> Void
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: isEnabled ? #selector(run(_:)) : nil, keyEquivalent: key)
        item.target = self
        item.isEnabled = isEnabled
        item.representedObject = Run(body)
        menu.addItem(item)
        return item
    }

    @objc private func run(_ sender: NSMenuItem) { (sender.representedObject as? Run)?.body() }
}
