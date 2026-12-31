import AppKit
import SwiftUI

// Line tools chosen from the real Edit menu's items, through the palette, on
// the text that was selected before it opened; and the keys, through a real
// window. The rules are in tests/LineToolsTests.swift.

private final class LineMenuTarget: NSObject {
    static let shared = LineMenuTarget()
    @objc func noop() {}
}

@MainActor
private func realMainMenu() -> NSMenu {
    let noop = #selector(LineMenuTarget.noop)
    return MainMenu.build(
        target: LineMenuTarget.shared, preferencesAction: noop, checkForUpdatesAction: noop, newNoteAction: noop,
        deleteNoteAction: noop, globalSearchAction: noop, commandPaletteAction: noop, moveNoteUpAction: noop,
        moveNoteDownAction: noop, nextNoteAction: noop, previousNoteAction: noop, toggleChromeAction: noop,
        toggleChecklistAction: noop, toggleHighlightAction: noop, textSizeAction: noop, showHelpAction: noop
    )
}

func runLineToolsUITests() {
    MainActor.assumeIsolated { lineToolsSuites() }
}

@MainActor
private func lineToolsSuites() {
    let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
    let window = NSWindow(contentRect: content.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let other = ChecklistTextView(frame: NSRect(x: 0, y: 200, width: 400, height: 200))
    let note = ChecklistTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    note.allowsUndo = true
    content.addSubview(other)
    content.addSubview(note)
    window.contentView = content
    let name = "jot-line-tools-ui-tests"
    let defaults = UserDefaults(suiteName: name)!
    let savedMenu = NSApp.mainMenu
    NSApp.mainMenu = realMainMenu()
    defer {
        NSApp.mainMenu = savedMenu
        window.orderOut(nil)
        defaults.removePersistentDomain(forName: name)
    }

    func press(_ characters: String, code: UInt16 = 0, flags: NSEvent.ModifierFlags = []) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ) else { return }
        if flags.contains(.command) { _ = window.performKeyEquivalent(with: event) } else { window.sendEvent(event) }
        pump(0.1)
    }

    func runFromPalette(_ typed: String) {
        var overlay: NSView?
        let model = CommandPaletteModel(
            items: CommandPalette.commandItems(MenuCommands.actions(in: NSApp.mainMenu!)), recents: PaletteRecents(defaults: defaults)
        ) { _ in check(false, "\"\(typed)\" should find a command") }
        let view = NSHostingView(rootView: CommandPaletteView(model: model, settings: SettingsManager(defaults: defaults)) {
            overlay?.removeFromSuperview()
        })
        overlay = view
        view.frame = content.bounds
        content.addSubview(view)
        pump(0.3)
        typed.forEach { press(String($0)) }
        press("\r", code: 36)
        pump(0.2)
        view.removeFromSuperview()
    }

    suite("line tools: chosen in the palette, they work on what was selected in the note") {
        bringUpAndWaitUntilKey(window)
        other.string = "z\ny"
        note.string = "top\nitem 10\nitem 2\nitem 2\nend"
        window.makeFirstResponder(note)
        note.setSelectedRange((note.string as NSString).range(of: "item 10\nitem 2\nitem 2"))
        runFromPalette("sort lines a")
        equal(note.string, "top\nitem 2\nitem 2\nitem 10\nend", "sorted, only there")
        runFromPalette("remove dup")
        equal(note.string, "top\nitem 2\nitem 10\nend", "still selected, so the next tool carries on")
        runFromPalette("uppercase")
        equal(note.string, "top\nITEM 2\nITEM 10\nend", "and the next")
        equal(other.string, "z\ny", "the other note is untouched")
        note.undoManager?.undo()
        equal(note.string, "top\nitem 2\nitem 10\nend", "one undo each")
        note.undoManager?.undo()
        note.undoManager?.undo()
        equal(note.string, "top\nitem 10\nitem 2\nitem 2\nend", "back to the start")
    }

    suite("line tools: Cmd+D and Ctrl+Cmd+arrows reach the note with the keyboard, once") {
        reassertKey(window)
        note.string = "one\ntwo"
        window.makeFirstResponder(note)
        note.setSelectedRange(NSRange(location: 1, length: 0))
        press("d", code: 2, flags: [.command])
        equal(note.string, "one\none\ntwo", "duplicated once")
        press("\u{F701}", code: 125, flags: [.command, .control, .function, .numericPad])
        equal(note.string, "one\ntwo\none", "moved down once")
        press("\u{F700}", code: 126, flags: [.command, .control, .function, .numericPad])
        equal(note.string, "one\none\ntwo", "and back up")
        equal(other.string, "z\ny", "the other note is untouched")
    }
}
