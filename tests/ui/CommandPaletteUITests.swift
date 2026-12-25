import AppKit
import SwiftUI

// The Cmd+K overlay in a real window: that the keys and clicks reach it, and
// that the editor has the keyboard back by the time a command runs. The
// matching and the list's contents are covered in tests/CommandPaletteTests.swift.

@MainActor
private final class PaletteStage {
    let window: NSWindow
    let first = ChecklistTextView(frame: NSRect(x: 0, y: 200, width: 400, height: 200))
    let second = ChecklistTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    private(set) var ran: [String] = []
    private(set) var editorHadFocus: [Bool] = []
    private(set) var overlay: NSView?
    private let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
    private static let defaultsName = "jot-palette-ui-tests"
    private let defaults = UserDefaults(suiteName: PaletteStage.defaultsName)!

    init() {
        defaults.removePersistentDomain(forName: Self.defaultsName)
        window = NSWindow(contentRect: content.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        content.addSubview(first)
        content.addSubview(second)
        window.contentView = content
    }

    func open() {
        func item(_ title: String) -> PaletteItem {
            PaletteItem(id: title, kind: .command, title: title) { [weak self] in
                guard let self else { return }
                self.ran.append(title)
                self.editorHadFocus.append(self.window.firstResponder === self.second)
            }
        }
        let model = CommandPaletteModel(
            items: ["Alpha one", "Alpha two", "Beta"].map(item), recents: PaletteRecents(defaults: defaults)
        ) { [weak self] in self?.ran.append("new: \($0)") }
        let view = NSHostingView(rootView: CommandPaletteView(model: model, settings: SettingsManager(defaults: defaults)) {
            [weak self] in
            self?.overlay?.removeFromSuperview()
            self?.overlay = nil
        })
        view.frame = content.bounds
        content.addSubview(view)
        overlay = view
        pump(0.3)
    }

    func press(_ characters: String, code: UInt16 = 0, flags: NSEvent.ModifierFlags = []) {
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: kind, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            ) else { continue }
            if kind == .keyDown, flags.contains(.command), window.performKeyEquivalent(with: event) { return }
            window.sendEvent(event)
        }
        pump(0.1)
    }

    func type(_ text: String) { text.forEach { press(String($0)) } }
    func down() { press("\u{F701}", code: 125, flags: [.function, .numericPad]) }
    func enter() { press("\r", code: 36); pump(0.1) }
    func escape() { press("\u{1b}", code: 53); pump(0.1) }

    func close() {
        window.orderOut(nil)
        defaults.removePersistentDomain(forName: Self.defaultsName)
    }
}

func runCommandPaletteUITests() {
    MainActor.assumeIsolated { commandPaletteSuites() }
}

@MainActor
private func commandPaletteSuites() {
    suite("command palette: opens with the keyboard, runs the chosen row, and hands the keyboard back first") {
        let stage = PaletteStage()
        bringUpAndWaitUntilKey(stage.window)
        defer { stage.close() }
        stage.window.makeFirstResponder(stage.second)
        stage.open()
        check(stage.window.firstResponder !== stage.second, "the field takes the keyboard")
        stage.type("alpha")
        stage.down()
        stage.enter()
        equal(stage.ran, ["Alpha two"], "typing, Down, Return runs the second match")
        equal(stage.editorHadFocus, [true], "with the editor it was opened from focused again")
        check(stage.overlay == nil, "and the overlay gone")
        equal(stage.second.string, "", "none of it was typed into the note")
    }

    suite("command palette: Escape and a second Cmd+K close it without running anything") {
        let stage = PaletteStage()
        bringUpAndWaitUntilKey(stage.window)
        defer { stage.close() }
        stage.window.makeFirstResponder(stage.second)
        stage.open()
        stage.type("be")
        stage.escape()
        check(stage.overlay == nil, "Escape closes it")
        check(stage.window.firstResponder === stage.second, "and the note has the keyboard")
        stage.open()
        stage.press("k", code: 40, flags: [.command])
        pump(0.1)
        check(stage.overlay == nil, "so does Cmd+K")
        check(stage.window.firstResponder === stage.second, "likewise")
        equal(stage.ran, [], "nothing ran")
    }

    suite("command palette: a row can be clicked, and two quick clicks run it once") {
        let stage = PaletteStage()
        bringUpAndWaitUntilKey(stage.window)
        defer { stage.close() }
        stage.window.makeFirstResponder(stage.second)
        stage.open()
        stage.type("beta")
        // The first row: under the field, its divider and the list's top gap.
        let point = NSPoint(x: 200, y: 400 - 58)
        click(stage.window, at: point)
        click(stage.window, at: point)
        equal(stage.ran, ["Beta"], "once")
        equal(stage.editorHadFocus, [true], "with the editor focused")
    }

    suite("command palette: leaving the window closes it") {
        let stage = PaletteStage()
        bringUpAndWaitUntilKey(stage.window)
        defer { stage.close() }
        stage.open()
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: stage.window)
        pump(0.1)
        check(stage.overlay == nil, "so the next hot key press does not type into a note behind it")
    }
}
