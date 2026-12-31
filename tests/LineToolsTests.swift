import Foundation

// Line tools (sort, remove, trim, join, case, duplicate, move). The rules are
// at the top of `LineTools`; these check them on text alone. The keys, the
// menu and undo are in `LineToolsWiringTests`.

/// `text` with `[` and `]` marking the selection, or `|` the caret. Nothing
/// marked: the caret is at the start.
private func marked(_ text: String) -> (String, NSRange) {
    let ns = text as NSString
    let caret = ns.range(of: "‸")
    if caret.location != NSNotFound {
        return (ns.replacingCharacters(in: caret, with: ""), NSRange(location: caret.location, length: 0))
    }
    let open = ns.range(of: "⟦"), close = ns.range(of: "⟧")
    guard open.location != NSNotFound else { return (text, NSRange(location: 0, length: 0)) }
    let plain = text.replacingOccurrences(of: "⟦", with: "").replacingOccurrences(of: "⟧", with: "")
    return (plain, NSRange(location: open.location, length: close.location - open.location - 1))
}

private func run(_ tool: LineTools.Tool, _ input: String) -> LineTools.Outcome {
    let (text, selection) = marked(input)
    return LineTools.apply(tool, to: text, selection: selection)
}

/// The text after `tool`, its selection marked the way `marked` reads it.
private func after(_ tool: LineTools.Tool, _ input: String) -> String {
    let (text, _) = marked(input)
    guard case .edited(let edit, _) = run(tool, input) else { return "\(run(tool, input))" }
    let result = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement) as NSString
    guard NSMaxRange(edit.selection) <= result.length else { return "selection \(edit.selection) is outside \(result)" }
    if edit.selection.length == 0 { return result.replacingCharacters(in: edit.selection, with: "‸") }
    let selected = result.substring(with: edit.selection)
    return result.replacingCharacters(in: edit.selection, with: "⟦\(selected)⟧")
}

private func message(_ tool: LineTools.Tool, _ input: String) -> String? {
    switch run(tool, input) {
    case .edited(_, let message), .unchanged(let message): return message
    case .unavailable: return "unavailable"
    }
}

func runLineToolsTests() {

    // MARK: - Sort

    suite("sorting ignores case and counts numbers as numbers") {
        equal(after(.sortAscending, "⟦pear\nApple\nitem 10\nitem 2⟧"), "⟦Apple\nitem 2\nitem 10\npear⟧", "A to Z")
        equal(after(.sortDescending, "⟦pear\nApple\nitem 10\nitem 2⟧"), "⟦pear\nitem 10\nitem 2\nApple⟧", "Z to A")
        equal(after(.sortAscending, "c‸c\nb\na"), "a\nb\nc‸c", "the whole note with nothing selected, and the caret stays on its text")
        equal(after(.sortAscending, "z\n⟦c\nb⟧\na"), "z\n⟦b\nc⟧\na", "only the selected lines")
        equal(after(.sortAscending, "z\nc⟦c\nb⟧b\na"), "z\n⟦bb\ncc⟧\na", "a partly selected line counts as whole")
        equal(after(.sortAscending, "⟦b\na\n⟧0"), "⟦a\nb⟧\n0", "a selection ending at the start of a line leaves that line out")
        equal(message(.sortAscending, "a\nb"), "Already sorted", "nothing to do")
        equal(run(.sortAscending, "a\nb"), .unchanged(message: "Already sorted"), "and no edit for it")
        equal(after(.sortAscending, "‸b\na\n"), "a\n‸b\n", "the final newline stays final")
        equal(after(.sortAscending, "⟦éclair\nzebra\n🍎 apple\ndate⟧").contains("date\néclair"), true, "accents sort with their letter")
    }

    suite("equal lines keep their order, either way") {
        equal(after(.sortAscending, "⟦- [x] a\n- [ ] A\n- [x] a⟧"), "\(LineTools.Outcome.unchanged(message: "Already sorted"))", "ascending")
        equal(after(.sortDescending, "⟦- [x] a\n- [ ] A\n- [x] a⟧"), "\(LineTools.Outcome.unchanged(message: "Already sorted"))", "descending")
    }

    suite("blank lines, headings, rules and code blocks stay put when sorting") {
        equal(after(.sortAscending, "⟦d\nc\n\nb\na⟧"), "⟦c\nd\n\na\nb⟧", "each block on its own")
        equal(after(.sortAscending, "‸# Shopping\npear\napple\n## More\nz\ny"), "‸# Shopping\napple\npear\n## More\ny\nz", "headings")
        equal(after(.sortAscending, "⟦b\na\n---\nd\nc⟧"), "⟦a\nb\n---\nc\nd⟧", "a rule")
        equal(after(.sortAscending, "⟦b\na\n```\nz\ny\n```\nd\nc⟧"), "⟦a\nb\n```\nz\ny\n```\nc\nd⟧", "a code block, left alone inside")
        equal(after(.sortAscending, "‸Fruit\n- pear\n- apple\nVeg\n- leek\n- beet"), "‸Fruit\n- apple\n- pear\nVeg\n- beet\n- leek", "a line above a list labels it")
    }

    suite("list items sort by their text and take nested lines along") {
        equal(after(.sortAscending, "⟦- [x] pear\n- [ ] apple⟧"), "⟦- [ ] apple\n- [x] pear⟧", "not by their checkbox")
        equal(after(.sortAscending, "⟦- b\n    - b2\n    - b1\n- a\n    - a1⟧"), "⟦- a\n    - a1\n- b\n    - b2\n    - b1⟧", "children travel, in their own order")
        equal(after(.sortAscending, "- ⟦b\n- a⟧\n    - a1\n- 0"), "⟦- a\n    - a1\n- b⟧\n- 0", "including children the selection missed")
        equal(after(.sortAscending, "- b\n    - b⟦2\n- a⟧"), "⟦- a\n- b\n    - b2⟧", "and the parent, when the selection starts inside it")
        equal(after(.sortAscending, "- p\n    - ⟦b\n    - a⟧"), "- p\n⟦    - a\n    - b⟧", "nested items sort under their parent")
        equal(after(.sortAscending, "⟦- b\n  ```\n  code\n  ```\n- a⟧"), "⟦- a\n- b\n  ```\n  code\n  ```⟧", "a code block inside an item too")
        equal(after(.sortAscending, "⟦1. pear\n2. fig\n3. apple⟧\n4. z"), "⟦1. apple\n2. fig\n3. pear⟧\n4. z", "numbers stay in order")
        equal(after(.sortAscending, "⟦1. c\n1. a⟧"), "⟦1. a\n1. c⟧", "a list not in sequence keeps its numbers")
        equal(after(.sortAscending, "⟦- **pear**\n- fig⟧"), "⟦- fig\n- **pear**⟧", "bold markers do not count")
    }

    suite("a keyword on the first line stays first") {
        equal(after(.sortAscending, "‸list\n- [ ] b\n- [ ] a"), "‸list\n- [ ] a\n- [ ] b", "whole note")
        equal(after(.sortAscending, "⟦list\n- [ ] b\n- [ ] a⟧"), "list\n⟦- [ ] a\n- [ ] b⟧", "and when it is selected")
        equal(run(.sortAscending, "li⟦s⟧t\n- [ ] b"), .unavailable, "alone, there is nothing to sort")
        equal(run(.duplicate, "li‸st\n- [ ] b"), .unavailable, "it is not duplicated")
        equal(run(.moveDown, "li‸st\n- [ ] b"), .unavailable, "nor moved")
        equal(run(.moveUp, "code\n‸b\na"), .unavailable, "and nothing goes above it")
        equal(after(.uppercase, "⟦list\n- [ ] b⟧"), "⟦list\n- [ ] B⟧", "nor is its case changed")
    }

    // MARK: - Remove

    suite("removing duplicates keeps the first of each") {
        equal(after(.removeDuplicates, "⟦a\nb\na\nb \nA⟧"), "⟦a\nb\nA⟧", "spaces at the end do not count, case does")
        equal(message(.removeDuplicates, "a\nb\na\na"), "Removed 2 duplicate lines", "says how many")
        equal(message(.removeDuplicates, "a\na"), "Removed 1 duplicate line", "one")
        equal(message(.removeDuplicates, "a\nb"), "No duplicate lines", "none")
        equal(after(.removeDuplicates, "‸a\n\nb\n\na\n---\nc\n---"), "‸a\n\nb\n\n---\nc\n---", "blank lines and rules are not duplicates")
        equal(after(.removeDuplicates, "a\nb\na‸\nc"), "a\nb\n‸c", "a caret on a removed line goes to the next")
        equal(after(.removeDuplicates, "a\nb\na‸"), "a\nb‸", "or to the end")
    }

    suite("duplicates in lists") {
        equal(after(.removeDuplicates, "⟦- [ ] a\n- [x] a\n- [ ] a⟧"), "⟦- [ ] a\n- [x] a⟧", "checked and unchecked differ")
        equal(after(.removeDuplicates, "⟦1. a\n2. b\n3. a\n4. c⟧"), "⟦1. a\n2. b\n3. c⟧", "numbers do not count, and close up")
        equal(after(.removeDuplicates, "1. a\n⟦2. b\n3. b⟧\n4. c"), "1. a\n⟦2. b⟧\n3. c", "also below the selection")
        equal(after(.removeDuplicates, "⟦- x\n    - milk\n- y\n    - milk\n    - milk⟧"), "⟦- x\n    - milk\n- y\n    - milk⟧", "only within one parent")
        equal(message(.removeDuplicates, "- a\n    - 1\n- a\n    - 2"), "No duplicate lines", "items with different lines under them differ")
        equal(after(.removeDuplicates, "⟦- a\n    - 1\n- b\n- a\n    - 1⟧"), "⟦- a\n    - 1\n- b⟧", "the same ones do not")
        equal(message(.removeDuplicates, "```\nx\nx\n```"), "No duplicate lines", "code is left alone")
        equal(after(.removeDuplicates, "```\n⟦x\nx⟧\n```"), "```\n⟦x⟧\n```", "unless it is what is selected")
    }

    suite("removing blank lines") {
        equal(after(.removeBlankLines, "⟦a\n\n  \nb\n\nc⟧"), "⟦a\nb\nc⟧", "lines of only spaces are blank")
        equal(message(.removeBlankLines, "a\n\n  \nb\n"), "Removed 2 blank lines", "the end of the last line is not one")
        equal(message(.removeBlankLines, "a\nb\n"), "No blank lines", "so this has none")
        equal(after(.removeBlankLines, "‸a\n\n```\n\nx\n```"), "‸a\n```\n\nx\n```", "blank lines in code stay")
        equal(after(.removeBlankLines, "‸1. a\n\n2. b\n\n3. c"), "‸1. a\n2. b\n3. c", "numbers are kept")
    }

    suite("trimming spaces") {
        equal(after(.trimSpaces, "⟦  a  \n\tb\n   \nc⟧"), "⟦a\nb\n\nc⟧", "both ends")
        equal(message(.trimSpaces, "  a  \n\tb\n   \nc"), "Trimmed 3 lines", "counts lines that changed")
        equal(after(.trimSpaces, "⟦- a  \n    - b  \n      more  \n- [ ] ⟧"), "⟦- a\n    - b\n      more\n- [ ] ⟧", "nesting stays, and so does an empty item")
        equal(after(.trimSpaces, "   ab‸c  "), "ab‸c", "the caret stays on its text")
        equal(after(.trimSpaces, "code\n⟦  a  \n\tb ⟧"), "code\n⟦  a\n\tb⟧", "a code note keeps its indentation")
        equal(message(.trimSpaces, "```\n  x  \n```"), "No extra spaces", "a code block is left alone")
    }

    // MARK: - Join

    suite("joining lines") {
        equal(after(.join, "⟦a\n  b  \n\nc⟧\nd"), "⟦a b c⟧\nd", "one space between")
        equal(after(.join, "a‸a\nbb\ncc"), "aa‸ bb\ncc", "this line and the next, with nothing selected")
        equal(after(.join, "- [ ] a‸\n- [x] b\n- c"), "- [ ] a‸ b\n- c", "the joined line loses its marker")
        equal(after(.join, "⟦1. a\n2. b⟧\n3. c"), "⟦1. a b⟧\n2. c", "the rest of the list counts on")
        equal(run(.join, "a\nb‸"), .unchanged(message: "No line below to join"), "the last line")
        equal(run(.join, "a‸\n"), .unchanged(message: "No line below to join"), "or the last before a final newline")
        equal(after(.join, "a‸\n\nb"), "a‸\nb", "a blank line below is taken up")
        equal(run(.join, "⟦a\n![](Attachments/x.png)⟧"), .unavailable, "never an image")
        equal(run(.join, "⟦a\n```\nx\n```⟧"), .unavailable, "nor a code block")
        equal(run(.join, "```\nx‸\n```"), .unchanged(message: "No line below to join"), "nor the end of one")
        equal(after(.join, "```\nx‸\n  - y\n```"), "```\nx‸ - y\n```", "inside one, lines are only text")
    }

    // MARK: - Case

    suite("changing case") {
        equal(after(.uppercase, "a ⟦bc d⟧e"), "a ⟦BC D⟧e", "exactly the selection")
        equal(after(.lowercase, "HEL‸LO World"), "hel‸lo World", "or the word at the caret")
        equal(run(.uppercase, "a ‸ b"), .unavailable, "no word, nothing to do")
        equal(run(.uppercase, "⟦ABC⟧"), .unchanged(message: nil), "already so")
        equal(after(.titleCase, "⟦the 3rd DAY, don't stop⟧"), "⟦The 3rd Day, Don't Stop⟧", "Title Case")
        equal(after(.uppercase, "⟦straße⟧ x"), "⟦STRASSE⟧ x", "a longer result is still selected whole")
        equal(after(.uppercase, "⟦é🍎a⟧"), "⟦É🍎A⟧", "accents and emoji")
    }

    suite("changing case leaves links, images, code and checkboxes alone") {
        equal(after(.uppercase, "⟦see https://a.com/Path?q=x now⟧"), "⟦SEE https://a.com/Path?q=x NOW⟧", "an address")
        equal(after(.uppercase, "⟦a [b](notes/c.md) d⟧"), "⟦A [B](notes/c.md) D⟧", "a link's target")
        equal(after(.uppercase, "⟦a ![320](Attachments/x.png) b⟧"), "⟦A ![320](Attachments/x.png) B⟧", "an image")
        equal(after(.uppercase, "⟦run `ls -l` ok⟧"), "⟦RUN `ls -l` OK⟧", "inline code")
        equal(after(.uppercase, "⟦- [x] done⟧"), "⟦- [x] DONE⟧", "a checkbox")
        equal(after(.uppercase, "⟦a\n```\nb\n```\nc⟧"), "⟦A\n```\nb\n```\nC⟧", "a code block")
        equal(after(.uppercase, "```\n⟦let a⟧\n```"), "```\n⟦LET A⟧\n```", "unless it is what is selected")
        equal(after(.uppercase, "see https://a.com/⟦path x⟧"), "see https://a.com/⟦path X⟧", "a selection starting inside an address")
    }

    // MARK: - Duplicate

    suite("duplicating") {
        equal(after(.duplicate, "ab‸c\nd"), "abc\nab‸c\nd", "the copy is below, with the caret in it")
        equal(after(.duplicate, "x\nab‸c"), "x\nabc\nab‸c", "on the last line")
        equal(after(.duplicate, "a⟦b\nc⟧d\ne"), "ab\ncd\na⟦b\nc⟧d\ne", "every line selected")
        equal(after(.duplicate, "- a‸\n    - b\n- c"), "- a\n    - b\n- a‸\n    - b\n- c", "an item with what is under it")
        equal(after(.duplicate, "1. a‸\n2. b"), "1. a\n2. a‸\n3. b", "a list counts on")
        equal(after(.duplicate, "9. a‸\n10. b"), "9. a\n10. a‸\n11. b", "the caret allows for a longer number")
        equal(after(.duplicate, "```\nx‸\n```"), "```\nx\nx‸\n```", "one line of code")
        equal(after(.duplicate, "‸```\nx\n```"), "```\nx\n```\n‸```\nx\n```", "or the whole block from its first line")
        equal(after(.duplicate, "a\n‸\nb"), "a\n\n‸\nb", "a blank line")
        equal(after(.duplicate, "⟦list\nb⟧"), "list\nb\n⟦b⟧", "only the copy is selected when the keyword was too")
    }

    suite("a duplicated parent has its own numbered list") {
        equal(after(.duplicate, "1. p‸\n    1. a\n    2. b\n2. n"),
              "1. p\n    1. a\n    2. b\n2. p‸\n    1. a\n    2. b\n3. n", "the nested one starts again, the outer one counts on")
        equal(after(.duplicate, "- p‸\n    3. a\n        1. x\n    4. b"),
              "- p\n    3. a\n        1. x\n    4. b\n- p‸\n    3. a\n        1. x\n    4. b", "from its own first number, at every depth")
        equal(after(.duplicate, "1. p\n    1. a‸\n    2. b"), "1. p\n    1. a\n    2. a‸\n    3. b", "a nested item alone counts on")
    }

    // MARK: - Move

    suite("moving ordinary lines") {
        equal(after(.moveDown, "a‸a\nbb\ncc"), "bb\na‸a\ncc", "down")
        equal(after(.moveUp, "aa\nbb\nc‸c"), "aa\nc‸c\nbb", "up")
        equal(after(.moveUp, "aa\n⟦bb\ncc⟧"), "⟦bb\ncc⟧\naa", "a selection as one")
        equal(run(.moveUp, "a‸a\nbb"), .unavailable, "the first line")
        equal(run(.moveDown, "aa\nb‸b"), .unavailable, "the last line")
        equal(after(.moveDown, "a‸\n\nb"), "\na‸\nb", "past a blank line, one step")
    }

    suite("ordinary lines step over list items and code blocks, never into them") {
        equal(after(.moveDown, "a‸\n- b\n    - c\n- d"), "- b\n    - c\na‸\n- d", "down past an item and what is under it")
        equal(after(.moveUp, "- b\n    - c\n        - d\na‸"), "a‸\n- b\n    - c\n        - d", "and up")
        equal(after(.moveDown, "a‸\n```\nx\n```\nb"), "```\nx\n```\na‸\nb", "down past a code block")
        equal(after(.moveUp, "```\nx\n```\na‸"), "a‸\n```\nx\n```", "and up")
        equal(after(.moveDown, "‸```\nx\n```\nb"), "b\n‸```\nx\n```", "a code block moves whole from its first line")
        equal(after(.moveDown, "```\nx‸\ny\n```"), "```\ny\nx‸\n```", "a line inside one moves inside it")
        equal(run(.moveDown, "```\nx\ny‸\n```\nb"), .unavailable, "and no further")
        equal(after(.moveUp, "code\n- a\n- ‸b"), "code\n- ‸b\n- a", "in a code note every line is just a line")
        equal(after(.moveDown, "⟦a\n- b⟧\n    - c\nd"), "d\n⟦a\n- b⟧\n    - c", "a selection never cuts an item in two")
    }

    // MARK: - Any text

    suite("every tool leaves valid text and selections, whatever is selected") {
        let texts = [
            "a", "\n", "\n\n", "a\n", "- a\n    - b\n\n1. c\n2. d\n", "list\n- [ ] a\n  - [ ] b", "code\nx\n\nx",
            "# h\n```\nx\n```\n- a\n  ```\n  y\n  ```", "```\n```", "```\n\n```\n", "🍎🍎\n🍎", "- \n- \n1.\n2.", "\t- a\n- b\n  c",
        ]
        var bad: [String] = []
        for text in texts {
            let length = (text as NSString).length
            for location in 0...length {
                for size in 0...(length - location) {
                    let selection = (text as NSString).rangeOfComposedCharacterSequences(for: NSRange(location: location, length: size))
                    for tool in LineTools.Tool.allCases {
                        guard case .edited(let edit, _) = LineTools.apply(tool, to: text, selection: selection) else { continue }
                        guard NSMaxRange(edit.range) <= length else { bad.append("\(tool) \(selection) in \(text.debugDescription): range"); continue }
                        let result = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
                        if result == text { bad.append("\(tool) \(selection) in \(text.debugDescription): an edit that changes nothing") }
                        if NSMaxRange(edit.selection) > (result as NSString).length { bad.append("\(tool) \(selection) in \(text.debugDescription): selection") }
                        // Sorting and moving only rearrange; numbers aside, nothing is lost.
                        if [.sortAscending, .sortDescending, .moveUp, .moveDown].contains(tool) {
                            func letters(_ s: String) -> [Character] { s.filter { !$0.isNumber }.sorted() }
                            if letters(result) != letters(text) { bad.append("\(tool) \(selection) in \(text.debugDescription): text lost") }
                        }
                        if text.contains("```"), CodeFence.fences(in: text as NSString).count > 0, tool != .duplicate,
                           CodeFence.fences(in: result as NSString).count != CodeFence.fences(in: text as NSString).count {
                            bad.append("\(tool) \(selection) in \(text.debugDescription): a code block broke: \(result.debugDescription)")
                        }
                    }
                }
            }
        }
        equal(bad.prefix(5).joined(separator: "\n"), "", "\(bad.count) problems")
    }

    suite("moving a line down and back up restores the note") {
        let text = "a\nb\n- c\n    - d\n\n```\nx\n```\ne"
        var bad: [Int] = []
        for location in 0...(text as NSString).length {
            guard case .edited(let down, _) = LineTools.apply(.moveDown, to: text, selection: NSRange(location: location, length: 0)) else { continue }
            let moved = (text as NSString).replacingCharacters(in: down.range, with: down.replacement)
            guard case .edited(let up, _) = LineTools.apply(.moveUp, to: moved, selection: down.selection) else { bad.append(location); continue }
            if (moved as NSString).replacingCharacters(in: up.range, with: up.replacement) != text || up.selection.location != location { bad.append(location) }
        }
        equal(bad, [], "every caret position")
    }

    suite("line endings from Windows") {
        equal(after(.sortAscending, "⟦b\r\na⟧\r\nz"), "⟦a\r\nb⟧\r\nz", "sorted")
        equal(after(.removeBlankLines, "‸a\r\n\r\nb"), "‸a\r\nb", "blank lines")
        equal(after(.join, "⟦a\r\nb⟧"), "⟦a b⟧", "joined")
        equal(after(.sortAscending, "‸b\r\na"), "a\r\n‸b", "a last line without one gets one when it moves up")
        equal(after(.duplicate, "a\r\nb‸"), "a\r\nb\r\nb‸", "duplicated")
        equal(run(.sortAscending, "b\r\n\r\na"), .unchanged(message: "Already sorted"), "a blank line still divides")
        equal(run(.sortAscending, "```\r\n⟦d\r\n\r\nc⟧\r\n```"), .unchanged(message: "Already sorted"), "in code too")
        equal(after(.sortAscending, "```\n⟦d\nc\n\nb\na⟧\n```"), "```\n⟦c\nd\n\na\nb⟧\n```", "whatever the line endings")
        equal(message(.removeDuplicates, "```\n⟦a\n\nb\n\nc⟧\n```"), "No duplicate lines", "blank lines in code are not duplicates")
        equal(message(.removeDuplicates, "a\r\n\r\nb\r\n\r\nc"), "No duplicate lines", "and is not a duplicate")
        equal(after(.trimSpaces, "⟦a  \r\nb⟧"), "⟦a\r\nb⟧", "trimmed")
    }

    suite("the edit covers only the lines that change") {
        let (text, selection) = marked("one\ntwo\n⟦b\na⟧\nlast")
        guard case .edited(let edit, _) = LineTools.apply(.sortAscending, to: text, selection: selection) else { return check(false, "sorts") }
        equal(edit.range, NSRange(location: 8, length: 3), "b and a")
    }

    suite("a long note") {
        let numbered = (1...5000).map { "\($0). item \(($0 * 7919) % 5000)" }.joined(separator: "\n")
        let start = Date()
        for tool in LineTools.Tool.allCases { _ = LineTools.apply(tool, to: numbered, selection: NSRange(location: 40000, length: 0)) }
        let seconds = Date().timeIntervalSince(start)
        check(seconds < 12, "all \(LineTools.Tool.allCases.count) tools on 5,000 numbered lines took \(seconds) s")
        print("    line tools on 5,000 lines: \(String(format: "%.2f", seconds)) s for all of them")
    }
}
