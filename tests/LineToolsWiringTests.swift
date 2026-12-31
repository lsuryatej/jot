import AppKit
import Carbon.HIToolbox

// Line tools in the editor, the menu and the timers. The rules themselves are
// in `LineToolsTests`.

private final class LineUndoProvider: NSObject, NSTextViewDelegate {
    let manager: UndoManager = {
        let manager = UndoManager()
        manager.groupsByEvent = false
        return manager
    }()
    func undoManager(for view: NSTextView) -> UndoManager? { manager }
}

private func press(_ view: ChecklistTextView, _ characters: String, _ modifiers: NSEvent.ModifierFlags, keyCode: Int = 0) -> Bool {
    view.performKeyEquivalent(with: NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
        characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(keyCode)
    )!)
}

private func messages(_ body: () -> Void) -> [String] {
    var texts: [String] = []
    let token = NotificationCenter.default.addObserver(forName: .jotLineToolMessage, object: nil, queue: nil) {
        texts.append($0.object as? String ?? "?")
    }
    defer { NotificationCenter.default.removeObserver(token) }
    body()
    return texts
}

func runLineToolsWiringTests() {
    suite("Cmd+D duplicates the line") {
        let view = makeTextView("one\ntwo")
        view.setSelectedRange(NSRange(location: 1, length: 0))
        check(press(view, "d", [.command], keyCode: kVK_ANSI_D), "handled")
        equal(view.string, "one\none\ntwo", "a copy below")
        equal(view.selectedRange(), NSRange(location: 5, length: 0), "with the caret in it")
        check(press(view, "d", [.command, .capsLock], keyCode: kVK_ANSI_D), "Caps Lock makes no difference")
        check(!press(view, "d", [.command, .shift], keyCode: kVK_ANSI_D), "Shift does")
    }

    suite("the line keys leave the note alone when something else has the keyboard") {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let view = makeTextView("one\ntwo")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        window.contentView?.addSubview(view)
        window.contentView?.addSubview(field)
        window.makeFirstResponder(field)
        _ = press(view, "d", [.command], keyCode: kVK_ANSI_D)
        _ = press(view, "", [.command, .control, .numericPad, .function], keyCode: kVK_DownArrow)
        equal(view.string, "one\ntwo", "untouched")
        window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        _ = press(view, "d", [.command], keyCode: kVK_ANSI_D)
        equal(view.string, "one\none\ntwo", "until the note has it")
        window.close()
    }

    suite("each tool is one undo step, and says what it did") {
        let view = makeTextView("b\na\nb\n")
        let provider = LineUndoProvider()
        view.delegate = provider
        view.allowsUndo = true
        func run(_ tool: LineTools.Tool) -> [String] {
            provider.manager.beginUndoGrouping()
            defer { provider.manager.endUndoGrouping() }
            return messages { view.run(tool) }
        }
        equal(run(.removeDuplicates), ["Removed 1 duplicate line"], "message")
        equal(view.string, "b\na\n", "removed")
        equal(provider.manager.undoActionName, "Remove Duplicate Lines", "named for the Edit menu")
        equal(run(.sortAscending), ["Lines sorted"], "sorted")
        equal(view.string, "a\nb\n", "in order")
        provider.manager.undo()
        equal(view.string, "b\na\n", "one undo for the sort")
        provider.manager.undo()
        equal(view.string, "b\na\nb\n", "one for the duplicates")
        check(!provider.manager.canUndo, "and nothing else")
        view.delegate = nil
    }

    suite("a tool with nothing to do says so and adds no undo step") {
        let view = makeTextView("a\nb")
        let provider = LineUndoProvider()
        view.delegate = provider
        view.allowsUndo = true
        equal(messages { view.run(.sortAscending) }, ["Already sorted"], "message")
        check(!provider.manager.canUndo, "nothing to undo")
        var beeps = 0
        view.beep = { beeps += 1 }
        view.setSelectedRange(NSRange(location: 0, length: 0))
        equal(messages { view.run(.moveUp) }, [], "the first line cannot go up")
        equal(beeps, 1, "it beeps")
        view.delegate = nil
    }

    suite("the note's own keywords are respected") {
        let view = makeTextView("todo\nb\na")
        view.listKeyword = "todo"
        view.run(.sortAscending)
        equal(view.string.components(separatedBy: "\n").first, "todo", "a renamed list keyword stays first")
    }

    suite("Edit › Lines has every tool, for the note with the keyboard") {
        guard let edit = submenu("Edit", of: makeTestMainMenu()), let lines = submenu("Lines", of: edit) else {
            return check(false, "Edit › Lines exists")
        }
        let items = lines.items.filter { !$0.isSeparatorItem }
        equal(items.map(\.tag).sorted(), LineTools.Tool.allCases.map(\.rawValue).sorted(), "each once")
        check(items.allSatisfy { $0.target == nil && $0.action == #selector(ChecklistTextView.runLineTool(_:)) }, "sent up the responder chain")

        let view = makeTextView("b\na")
        guard let sort = menuItem("Sort Lines A to Z", in: lines) else { return check(false, "sort item") }
        check(view.validateUserInterfaceItem(sort), "available")
        view.runLineTool(sort)
        equal(view.string, "a\nb", "and does what it says")
        check(!makeTextView("").validateUserInterfaceItem(sort), "not in an empty note")

        guard let join = menuItem("Join Lines", in: lines) else { return check(false, "join item") }
        check(view.validateUserInterfaceItem(join), "text can be joined")
        let picture = makeTextView("a\n![](Attachments/x.png)")
        picture.setSelectedRange(NSRange(location: 0, length: 0))
        check(!picture.validateUserInterfaceItem(join), "an image cannot")
    }

    // MARK: - Timers

    suite("rearranging timer lines never starts one") {
        let m = makeManager()
        m.currentText = "5m timer"
        m.currentText = "5m timer\n10m timer"
        let end = m.activeTimerEnd
        check(end != nil, "the first is counting")
        m.currentText = "10m timer\n5m timer"
        equal(m.activeTimerEnd, end, "still the same countdown with the other one first")
        m.currentText = "5m timer\n10m timer"
        equal(m.activeTimerEnd, end, "and after undoing that")
        m.currentText = "5M TIMER\n10m timer"
        equal(m.activeTimerEnd, end, "or changing its case")
        m.currentText = "10m timer\n5M TIMER\n5M TIMER"
        equal(m.activeTimerEnd, end, "or duplicating it")
        m.timerDidFire()
        m.currentText = "5m timer\n10m timer"
        check(m.activeTimerEnd == nil, "one that has rung stays rung")
        m.currentText = "7m timer\n5m timer\n10m timer"
        check(m.activeTimerEnd != nil, "a new one still starts")
    }

    suite("a rearranged timer still stops when its line goes") {
        let m = makeManager()
        m.currentText = "5m timer"
        m.currentText = "5m timer\nnotes"
        m.currentText = "notes\n5m timer"
        check(m.activeTimerEnd != nil, "counting")
        m.currentText = "notes"
        check(m.activeTimerEnd == nil, "stopped")
    }

    suite("timers from an earlier session do not start when rearranged") {
        let m = makeManager(seed: ["5m timer\n10m timer"])
        m.currentText = "10m timer\n5m timer"
        check(m.activeTimerEnd == nil, "neither starts")
    }

    suite("rearranging Pomodoro lines never restarts the cycle") {
        let m = makeManager()
        m.currentText = "pomodoro 25/5"
        m.currentText = "pomodoro 25/5\npomodoro 50/10"
        let end = m.activeTimerEnd
        m.currentText = "pomodoro 50/10\npomodoro 25/5"
        equal(m.activeTimerEnd, end, "the same cycle goes on")
    }

    suite("a timer typed above still starts when the note has the same one further down") {
        let m = makeManager()
        m.currentText = "5m timer"
        m.currentText = "5m timer\n10m timer"
        let end = m.activeTimerEnd!
        m.currentText = "10m timer\n5m timer\n10m timer"
        check(m.activeTimerEnd!.timeIntervalSince(end) > 200, "the ten minutes start")
        let ten = m.activeTimerEnd
        m.currentText = "10m timer\n5m timer"
        equal(m.activeTimerEnd, ten, "removing its duplicate changes nothing")
        m.currentText = "10m timer\n5m timer\n10m timer"
        equal(m.activeTimerEnd, ten, "nor does undoing that")
        m.timerDidFire()
        m.currentText = "5m timer\n10m timer\n5m timer\n10m timer"
        check(m.activeTimerEnd != nil, "and one typed after it rang starts too")
    }

    suite("deleting a counted line that is not the first starts nothing") {
        let m = makeManager()
        m.currentText = "5m timer"
        m.currentText = "5m timer\n10m timer"
        m.currentText = "10m timer\n5m timer"
        m.currentText = "10m timer\n"
        check(m.activeTimerEnd == nil && m.activeTimerOwnerID == nil, "stopped, and the ten minutes do not start")
        m.currentText = "10m timer\nnotes"
        check(m.activeTimerEnd == nil, "nor on the next edit")
        m.currentText = "50m timer\nnotes"
        check(m.activeTimerEnd != nil, "changing it starts it")

        let p = makeManager()
        p.currentText = "pomodoro 25/5"
        p.currentText = "pomodoro 25/5\npomodoro 50/10"
        p.currentText = "pomodoro 50/10\npomodoro 25/5"
        p.currentText = "pomodoro 50/10"
        check(p.activeTimerEnd == nil && p.activePomodoroPhase == nil, "the same for a Pomodoro")
    }

    suite("changing another keyword keeps track of the timer being counted") {
        for change in [{ $0.reminderKeywordDidChange(to: "nudge") }, { $0.codeKeywordDidChange(to: "src") }] as [(NotesManager) -> Void] {
            let p = makeManager()
            p.currentText = "pomodoro 25/5"
            p.currentText = "pomodoro 25/5\npomodoro 50/10"
            p.currentText = "pomodoro 50/10\npomodoro 25/5"
            let end = p.activeTimerEnd
            change(p)
            p.currentText = "pomodoro 50/10\npomodoro 25/5\n"
            equal(p.activeTimerEnd, end, "still counting")
            p.currentText = "pomodoro 50/10\n"
            check(p.activeTimerEnd == nil, "and stops with its own line")

            let t = makeManager()
            t.currentText = "5m timer"
            t.currentText = "5m timer\n10m timer"
            t.currentText = "10m timer\n5m timer"
            change(t)
            t.currentText = "10m timer\n"
            check(t.activeTimerEnd == nil, "a plain timer too")
        }
    }

    // MARK: - Reminders

    suite("changing the case of a reminder keeps its time") {
        let scheduler = SpyReminderScheduler()
        let m = makeManager(reminderScheduler: scheduler)
        m.currentText = "remind in 1 hour"
        m.reminderConfirmation = nil
        m.currentText = "REMIND IN 1 HOUR"
        m.currentText = "remind in 1 hour"
        m.currentText = "Remind In 1 Hour"
        equal(scheduler.scheduled.count, 1, "scheduled once")
        check(scheduler.cancelled.isEmpty && m.reminderConfirmation == nil, "nothing cancelled, nothing announced")
        m.currentText = "Remind In 2 Hours"
        equal(scheduler.scheduled.count, 2, "another time is another reminder")
        equal(scheduler.cancelled, [scheduler.scheduled[0].identifier], "in place of the first")
    }

    suite("a reminder whose case changed is still cancelled after a relaunch") {
        let scheduler = SpyReminderScheduler()
        let note = Note(text: "Remind tomorrow 9am")
        let first = makeManager(seed: [""], reminderScheduler: scheduler)
        first.currentText = note.text
        let second = SpyReminderScheduler()
        let m = makeManager(seed: ["REMIND TOMORROW 9AM"], reminderScheduler: second)
        m.currentText = ""
        func tail(_ identifier: String) -> String { String(identifier.dropFirst(reminderIdentifierPrefix.count + 36)) }
        check(second.cancelled.map(tail).contains(tail(scheduler.scheduled[0].identifier)), "by the identifier it was scheduled with")
        check(second.cancelled.contains { $0.hasSuffix("-REMIND TOMORROW 9AM") }, "and by the one Jot 2.0 would have used")
    }
}
