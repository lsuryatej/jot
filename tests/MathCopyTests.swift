import AppKit

// Clicking a math result copies it (EditorMath.swift). Every copy here goes
// to a private pasteboard, never the real clipboard.

func runMathCopyTests() {
    func makeView(_ text: String) -> ChecklistTextView {
        let view = makeTextView(text)
        view.recomputeMathResults()
        return view
    }
    func center(_ rect: NSRect) -> NSPoint { NSPoint(x: rect.midX, y: rect.midY) }
    let board = NSPasteboard(name: NSPasteboard.Name("JotTests.mathCopy-\(UUID().uuidString)"))
    defer { board.releaseGlobally() }

    suite("clicking a math result copies it as shown") {
        let view = makeView("words\n1200 * 2\n3 + 4")
        let placed = view.placedMathResults()
        equal(placed.count, 2, "both results have a place")
        view.setSelectedRange(NSRange(location: 2, length: 0))

        var reported: NSPasteboard?
        let previous = ChecklistTextView.didWritePasteboard
        ChecklistTextView.didWritePasteboard = { reported = $0 }
        defer { ChecklistTextView.didWritePasteboard = previous }

        check(view.handleSpecialClick(at: center(placed[0].rect), pasteboard: board), "the click is claimed")
        equal(board.string(forType: .string), placed[0].text, "the result is on the clipboard")
        check(reported === board, "reported as Jot's own write, so Collect Clipboard skips it")
        equal(view.selectedRange(), NSRange(location: 2, length: 0), "the caret stays put")
        equal(view.string, "words\n1200 * 2\n3 + 4", "the text is untouched")
        equal(view.placedMathResults().map(\.label), ["Copied", "7"], "only the clicked one says so")

        view.handleSpecialClick(at: center(view.placedMathResults()[0].rect), pasteboard: board)
        equal(board.string(forType: .string), placed[0].text, "clicking \"Copied\" copies the result, not the word")

        RunLoop.main.run(until: Date(timeIntervalSinceNow: ChecklistTextView.copiedMathDuration + 0.2))
        equal(view.placedMathResults().map(\.label), placed.map(\.text), "and it changes back by itself")
    }

    suite("an edit ends the acknowledgement") {
        let view = makeView("1 + 1")
        view.copyMathResult("2", onLineAt: 0, to: board)
        view.setSelectedRange(NSRange(location: 5, length: 0))
        view.insertText("0", replacementRange: view.selectedRange())
        equal(view.placedMathResults().map(\.label), ["11"], "the new answer shows at once")
    }

    suite("clicks beside a result, or with a modifier, are ordinary clicks") {
        let view = makeView("3 + 4")
        let rect = view.placedMathResults()[0].rect
        board.clearContents()
        check(!view.handleSpecialClick(at: NSPoint(x: rect.minX - 30, y: rect.midY), pasteboard: board), "left of it")
        check(!view.handleSpecialClick(at: center(rect), modifiers: .shift, pasteboard: board), "Shift+click extends the selection")
        check(board.string(forType: .string) == nil, "nothing was copied")
        check(view.wantsHandCursor(at: center(rect), modifiers: []), "hand over the result")
        check(view.wantsHandCursor(at: center(rect), modifiers: .capsLock), "Caps Lock does not count")
        check(!view.wantsHandCursor(at: NSPoint(x: rect.minX - 30, y: rect.midY), modifiers: []), "not beside it")
    }

    suite("VoiceOver can copy the caret line's result") {
        VoiceOver.override = true
        defer { VoiceOver.override = nil }
        let view = makeView("words\n3 + 4")
        var spoken: [String] = []
        view.mathSpeech.post = { spoken.append($0) }
        view.setSelectedRange(NSRange(location: 1, length: 0))
        check(!(view.accessibilityCustomActions() ?? []).contains { $0.name.hasPrefix("Copy result") }, "no action without a result")
        view.setSelectedRange(NSRange(location: 8, length: 0))
        check((view.accessibilityCustomActions() ?? []).contains { $0.name == "Copy result 7" }, "the action names the result")
        view.copyMathResult("7", onLineAt: 6, to: board)
        equal(spoken, ["Copied 7"], "and copying is spoken")
    }
}
