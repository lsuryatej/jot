import AppKit
import Foundation

// Coverage for ordered-list markers: the pure parser in OrderedList.swift,
// its coexistence rules inside Checklist, and the two places ChecklistTextView
// acts on it — marker painting and Return continuation.

func runOrderedListTests() {

    // MARK: - Parsing

    suite("parses a plain numbered item") {
        let parsed = OrderedList.item(in: "1. eggs")
        check(parsed != nil, "1. eggs is an ordered item")
        equal(parsed?.number, 1, "the value is parsed, not just matched")
        equal(parsed?.body, "eggs", "the body is what follows the separator")
        equal(parsed?.markerRange, NSRange(location: 0, length: 2), "marker range covers '1.' dot included")
    }

    suite("parses indent") {
        let indented = OrderedList.item(in: "    2. flour")
        equal(indented?.indent, "    ", "leading whitespace is captured")
        equal(indented?.number, 2, "indentation does not disturb the number")
        equal(indented?.markerRange, NSRange(location: 4, length: 2), "range starts after the indent, dot included")
    }

    suite("rejects prose that merely looks numeric") {
        check(OrderedList.item(in: "3.14 is pi") == nil, "no space after the dot means it stays prose")
        check(OrderedList.item(in: "hello world") == nil, "plain prose")
        check(OrderedList.item(in: "1") == nil, "a bare number with no dot")
        check(OrderedList.item(in: "12345. x") == nil, "five digits exceeds the four-digit cap")
        check(OrderedList.item(in: "- [ ] task") == nil, "checkbox lines are not ordered items")
        check(OrderedList.item(in: "# Heading") == nil, "headings are their own structure")
        check(OrderedList.item(in: "5m timer") == nil, "timer directives stay timers")
        check(OrderedList.item(in: "") == nil, "the empty line")
    }

    suite("accepts bare markers with no body") {
        let bare = OrderedList.item(in: "1.")
        equal(bare?.number, 1, "1. on its own still parses")
        equal(bare?.body, "", "with nothing after it")
        let tabbed = OrderedList.item(in: "2.\tstart")
        equal(tabbed?.body, "start", "a tab separates as well as a space")
    }

    suite("a letter or a roman numeral is ordinary text") {
        for line in ["a. x", "B. x", "h. x", "i. x", "ii. x", "iv. x", "IV. x", "x. x", "z. done", "cd. x", "a.", "  iv. "] {
            check(OrderedList.item(in: line) == nil, "\(line) is not an item")
            check(OrderedList.newline(inLine: line) == nil, "\(line): Return is an ordinary newline")
        }
    }

    suite("numbers count up to four digits") {
        equal(OrderedList.number(after: 1), 2, "numbers count up")
        equal(OrderedList.number(after: 9998), 9999, "to the last four-digit one")
        equal(OrderedList.number(after: 9999), nil, "and stop there")
    }

    // MARK: - Return behaviour

    suite("newline continues the sequence") {
        equal(OrderedList.newline(inLine: "1. eggs"), OrderedList.Newline.continueList("\n2. "), "numbers increment")
        equal(
            OrderedList.newline(inLine: "    3. deep"),
            OrderedList.Newline.continueList("\n    4. "),
            "the new line keeps the item's indent"
        )
    }

    suite("newline exits on empty items and passes prose through") {
        equal(OrderedList.newline(inLine: "  3.   "), .exitList(""), "an empty indented item exits")
        equal(OrderedList.newline(inLine: "3. "), OrderedList.Newline.exitList(""), "an empty item exits")
        equal(OrderedList.newline(inLine: "3."), OrderedList.Newline.exitList(""), "even with the space missing")
        check(OrderedList.newline(inLine: "9999. done") == nil, "past four digits Return inserts an ordinary newline")
        check(OrderedList.newline(inLine: "plain text") == nil, "prose keeps its ordinary newline")
    }

    // MARK: - Coexistence with checkboxes

    suite("Checklist leaves ordered lines alone") {
        equal(Checklist.toggled(block: "1. eggs\nplain"), "1. eggs\n- [ ] plain",
              "toggling a mixed selection converts only the convertible line")
        equal(Checklist.toggled(block: "1. eggs\n2. flour"), "1. eggs\n2. flour",
              "a selection of nothing but ordered items never becomes checkboxes")
        equal(Checklist.itemized(line: "1. x"), "1. x", "an ordered line is already shaped")
        equal(Checklist.itemized(line: "iv. x"), "- [ ] iv. x", "a lettered line is text, so it becomes an item, every character kept")

        let note = "list\nmilk\n1. eggs"
        equal(Checklist.convertedToList(note, keyword: "list"),
              "list\n- [ ] milk\n1. eggs",
              "list-mode conversion preserves existing ordered items")

        if let pasted = Checklist.pastedAsListItems("step one\n1. already numbered", into: "list", keyword: "list") {
            equal(pasted, "- [ ] step one\n1. already numbered", "ordered lines survive pasting into a list note")
        } else {
            check(false, "multi-line paste into a list note should be itemised")
        }
    }

    // MARK: - The view layer

    suite("markers are painted bold secondary while bodies stay ordinary") {
        let view = makeTextView("1. eggs")

        guard let markerFont = view.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont else {
            check(false, "a font exists on the marker")
            return
        }
        check(markerFont.fontDescriptor.symbolicTraits.contains(.bold),
              "the marker itself is bold — the number IS the content here")

        guard let bodyFont = view.textStorage?.attribute(.font, at: 3, effectiveRange: nil) as? NSFont,
              let markerColor = view.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
              let bodyColor = view.textStorage?.attribute(.foregroundColor, at: 3, effectiveRange: nil) as? NSColor
        else {
            check(false, "body attributes exist")
            return
        }
        check(!bodyFont.fontDescriptor.symbolicTraits.contains(.bold), "the body is not bold")
        check(markerColor != bodyColor, "the marker reads as secondary ink against the body")
    }

    suite("Return at the end of an item continues it through the real editor") {
        let view = makeTextView("note\n1. eggs")
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        view.insertNewline(nil)

        equal(view.string, "note\n1. eggs\n2. ", "the next marker is generated, not typed")
        equal(view.selectedRange(), NSRange(location: (view.string as NSString).length, length: 0),
              "the caret lands ready for the item body")
    }

    suite("Return on an empty item leaves the list through the real editor") {
        let view = makeTextView("3. ")
        view.setSelectedRange(NSRange(location: 3, length: 0))
        view.insertNewline(nil)

        equal(view.string, "", "no stacked empty markers; the line empties out")
    }

    suite("Return on an emptied continuation ends the list through the real editor") {
        let view = makeTextView("1. eggs")
        view.setSelectedRange(NSRange(location: 7, length: 0))
        view.insertNewline(nil)
        view.insertNewline(nil)

        equal(view.string, "1. eggs\n", "the second Return clears the generated marker instead of adding 3.")
    }

    suite("the stored text keeps exactly what was typed") {
        let view = makeTextView("5. eggs\n2. flour\n7. milk")
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        view.insertNewline(nil)

        equal(view.string, "5. eggs\n2. flour\n7. milk\n8. ", "earlier markers are never renumbered")
    }

    suite("lettered lines keep every character and nothing continues them") {
        // h. then i. was the old bug: i. read as the numeral, so it went to ii.
        let text = "g. one\nh. two\ni. three\niv. four\nIV. five"
        let view = makeTextView(text)
        equal(view.string, text, "opening the note changes nothing")
        view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        view.insertNewline(nil)
        equal(view.string, text + "\n", "Return adds a line break and nothing else")

        let marker = view.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        check(marker?.fontDescriptor.symbolicTraits.contains(.bold) == false, "and the letter is not painted as a marker")
        check(view.listMarkerHit(at: NSPoint(x: 6, y: 6)) == nil, "nor can it be grabbed and dragged")
    }

    suite("typing 1. inside a checklist note survives Return") {
        // List mode would wrap any plain line as `- [ ] …` when you leave it;
        // the ordered branch must win so `1.` keeps its own shape.
        let view = makeTextView("list\n1. eggs")
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        view.insertNewline(nil)

        equal(view.string, "list\n1. eggs\n2. ", "the ordered branch outranks list-mode wrapping")
    }
}
