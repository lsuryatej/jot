import AppKit

// Coverage for fenced code: finding fences and blanking them out
// (CodeFence.swift), the highlighter (CodeHighlighter.swift), and what the
// editor does with both (EditorFences.swift).

private func contents(_ text: String) -> [String] {
    CodeFence.fences(in: text as NSString).map { (text as NSString).substring(with: $0.contentRange) }
}

private func languages(_ text: String) -> [String] {
    CodeFence.fences(in: text as NSString).map(\.language)
}

func runCodeFenceTests() {

    suite("a closed fence is found, with its language and content") {
        let text = "before\n```swift\nlet x = 1\n```\nafter"
        let fences = CodeFence.fences(in: text as NSString)
        equal(fences.count, 1, "one fence")
        equal(fences.first?.language, "swift", "language")
        equal(contents(text), ["let x = 1\n"], "content is the lines between the markers")
        equal(fences.first.map { (text as NSString).substring(with: $0.range) }, "```swift\nlet x = 1\n```", "range leaves out the closing line break")
        equal(contents("~~~\na\n~~~"), ["a\n"], "tildes")
        equal(contents("```\n```"), [""], "empty")
        equal(contents("```\n\n```"), ["\n"], "one blank line")
        equal(contents("  ```\n  a\n  ```"), ["  a\n"], "indented")
        equal(contents("```\r\na\r\n```\r\nb"), ["a\r\n"], "Windows line breaks")
        equal(contents("```\na\n```\n```\nb\n```"), ["a\n", "b\n"], "two in a row")
    }

    suite("an unclosed fence is ordinary text") {
        equal(contents("```\na\nb"), [], "never closed")
        equal(contents("```swift\na\n```swift"), [], "a line with a language does not close")
        equal(contents("```\na\n~~~"), [], "tildes do not close backticks")
        equal(contents("````\na\n```"), [], "a shorter marker does not close")
        equal(contents("```\na\n````"), ["a\n"], "a longer one does")
        equal(contents("``\na\n``"), [], "two are not enough")
        equal(contents("```a```\nb\n```"), [], "inline code on one line opens nothing")
        equal(contents("text ```\na\n```"), [], "the marker comes first on its line")
        equal(contents("```\n```swift\na\n```"), ["a\n"], "backticks typed above a block leave the block alone")
        equal(contents("````\n```swift\na\n```\n````"), ["```swift\na\n```\n"], "a longer fence holds a shorter one")
        equal(contents(""), [], "empty note")
    }

    suite("the language is the first word, lowercased") {
        equal(languages("```Swift title=\"x\"\n```"), ["swift"], "words after it are ignored")
        equal(languages("``` python\n```"), ["python"], "space before")
        equal(languages("```{.ruby}\n```"), ["ruby"], "Pandoc braces")
        equal(languages("```c++\n```"), ["c++"], "punctuation stays")
        equal(languages("```\n```"), [""], "none given")
    }

    suite("masking keeps length and line breaks, and blanks only the code") {
        let text = "timer 5m\n```sh\ntimer 9m\n\techo 👋\n```\ntotal"
        let masked = CodeFence.masked(text)
        equal(masked, "timer 5m\n     \n        \n        \n   \ntotal", "spaces, line for line")
        equal(CodeFence.masked("no code"), "no code", "a note without fences is unchanged")
        equal(CodeFence.masked("```\nopen"), "```\nopen", "so is one with an open fence")

        let breaks = ["\n", "\r\n", "\r", "\u{2028}", "\u{2029}", "\u{85}"]
        let pieces = ["```", "```swift", "~~~", "a = 1", "", "é👩‍👩‍👧", "  ```", "\t- [ ] x", "````"]
        var wrong = 0
        for _ in 0..<2000 {
            let text = (0..<Int.random(in: 0...12)).map { _ in pieces.randomElement()! + breaks.randomElement()! }.joined()
            let ns = text as NSString, masked = CodeFence.masked(text) as NSString
            guard ns.length == masked.length else { wrong += 1; continue }
            var position = 0
            while position < ns.length {
                let line = ns.lineRange(for: NSRange(location: position, length: 0))
                if line != masked.lineRange(for: NSRange(location: position, length: 0)) { wrong += 1 }
                position = NSMaxRange(line)
            }
            let outside = NSMutableString(string: ns)
            for fence in CodeFence.fences(in: ns).reversed() {
                outside.replaceCharacters(in: fence.range, with: masked.substring(with: fence.range))
                if !masked.substring(with: fence.range).allSatisfy(\.isWhitespace) { wrong += 1 }
            }
            if outside as String != masked as String { wrong += 1 }
        }
        equal(wrong, 0, "2,000 random notes: same length, same lines, nothing outside changed")
    }

    suite("fenced lines and the open-fence check") {
        equal(CodeFence.fencedLines(in: "a\n```\nb\n```\nc"), [1, 2, 3], "markers included")
        let open = "a\n```js\nb\nc" as NSString
        check(CodeFence.isBelowOpenFence(open.length - 1, in: open), "below an opening line nothing closed")
        check(!CodeFence.isBelowOpenFence(0, in: open), "not above it")
        let closed = "```\nb\n```\nc" as NSString
        check(!CodeFence.isBelowOpenFence(closed.length - 1, in: closed), "not below a closed one")
        check(!CodeFence.isDelimiter("a ```"), "a marker mid-line is not a delimiter")
    }

    suite("list commands leave fenced code alone") {
        equal(Checklist.convertedToList("list\nmilk\n```\nx\n```\neggs", keyword: "list"),
              "list\n- [ ] milk\n```\nx\n```\n- [ ] eggs", "list mode")
        equal(Checklist.itemized(line: "```swift"), "```swift", "an opening line on its own")
        let list = "- a\n  ```\n  - x\n\n  y\n  ```\n- b"
        if case .moved(let edit) = ListMove.move(.down, in: list, selection: NSRange(location: 0, length: 0)) {
            equal((list as NSString).replacingCharacters(in: edit.range, with: edit.replacement),
                  "- b\n- a\n  ```\n  - x\n\n  y\n  ```", "an item takes the block under it along")
        } else {
            check(false, "an item with a block under it moves")
        }
        equal(Emphasis.toggle(.strong, in: "```\nword\n```", selection: NSRange(location: 5, length: 0)) == nil, true, "bold does nothing in code")
    }
}

private func kinds(_ code: String, _ language: String) -> [String] {
    CodeHighlighter.tokens(in: code, language: language).map {
        "\($0.kind) " + (code as NSString).substring(with: $0.range)
    }
}

func runCodeHighlighterTests() {
    suite("highlighter: each language's comments, strings, numbers and keywords") {
        equal(kinds("let x = \"a\\\"b\" // hi", "swift"), ["keyword let", "string \"a\\\"b\"", "comment // hi"], "Swift")
        equal(kinds("/* a /* b */ c */ 0x1F", "swift"), ["comment /* a /* b */ c */", "number 0x1F"], "Swift comments nest")
        equal(kinds("const a = `x\ny` + 1.5e-3", "ts"), ["keyword const", "string `x", "string y`", "number 1.5e-3"], "TypeScript template over two lines")
        equal(kinds("def f(): # no\n  return 'x'", "py"), ["keyword def", "comment # no", "keyword return", "string 'x'"], "Python")
        equal(kinds("{\"a\": \"b\", \"c\": null, \"d\": -2}", "json"),
              ["keyword \"a\"", "string \"b\"", "keyword \"c\"", "keyword null", "keyword \"d\"", "number 2"], "JSON names differ from values")
        equal(kinds("<a href=\"x\">it's</a><!-- c -->", "html"),
              ["keyword <a", "string \"x\"", "keyword >", "keyword </a", "keyword >", "comment <!-- c -->"], "HTML text has no strings")
        equal(kinds("a:hover { color: red; } /* c */", "css"), ["keyword color", "comment /* c */"], "CSS selector is not a property")
        equal(kinds("if [ $# -gt 1 ]; then echo 'a\\' # c", "bash"),
              ["keyword if", "number 1", "keyword then", "string 'a\\'", "comment # c"], "shell")
        equal(kinds("SELECT 'it''s' from t -- c", "sql"), ["keyword SELECT", "string 'it'", "string 's'", "keyword from", "comment -- c"], "SQL ignores case")
        equal(kinds("func a() { return `x` }", "go"), ["keyword func", "keyword return", "string `x`"], "Go")
        equal(kinds("fn f<'a>(c: char) { 'x' }", "rust"), ["keyword fn", "keyword char", "string 'x'"], "a Rust lifetime is not a string")
        equal(kinds("#include <a>\nint x = 1u;", "c++"), ["keyword #include", "keyword int", "number 1u"], "C++")
        equal(kinds("@Test val x = 'c'", "kotlin"), ["keyword @Test", "keyword val", "string 'c'"], "Kotlin")
        equal(kinds("puts \"#{a}\" # c", "ruby"), ["string \"#{a}\"", "comment # c"], "Ruby")
        equal(kinds("url: http://x.y # c\nnote: don't", "yaml"), ["keyword url", "comment # c", "keyword note"], "YAML")
    }

    suite("highlighter: unknown languages and broken code") {
        equal(kinds("let x = 1", ""), [], "no language, no colours")
        equal(kinds("let x = 1", "brainfuck"), [], "unknown language, no colours")
        equal(kinds("\"open\nlet", "swift"), ["string \"open", "keyword let"], "an unclosed string ends with its line")
        equal(kinds("\"a\\", "swift"), ["string \"a\\"], "a backslash at the very end stays in bounds")
        let bits = ["\"", "'", "`", "/*", "*/", "\\", "\n", "#", "<", ">", "<!--", "1e", ".", "a", "é", "\"\"\"", " ", ":", "@", "👋", "=begin"]
        var wrong = 0
        for name in ["swift", "js", "python", "json", "html", "css", "sh", "sql", "go", "rust", "c", "java", "ruby", "yaml"] {
            for _ in 0..<300 {
                let code = (0..<20).map { _ in bits.randomElement()! }.joined()
                var end = 0
                for token in CodeHighlighter.tokens(in: code, language: name) {
                    if token.range.location < end || token.range.length == 0 { wrong += 1 }
                    end = NSMaxRange(token.range)
                }
                if end > code.utf16.count { wrong += 1 }
            }
        }
        equal(wrong, 0, "4,200 random snippets: tokens in order, never overlapping, never out of bounds")
    }

    suite("code colours read on every paper") {
        let kinds: [CodeHighlighter.Kind] = [.keyword, .string, .number, .comment]
        for paper in Appearance.allCases {
            let modes: [NSAppearance.Name] = SettingsManager.windowAppearanceName(for: paper, theme: nil).map { [$0] } ?? [.aqua, .darkAqua]
            for mode in modes {
                let colors = CodeInk.colors(for: paper.ink)
                for kind in kinds {
                    let color = Contrast.resolved(colors[kind]!, in: NSAppearance(named: mode)!)
                    let worst = AccentInk.surfaces(for: paper, dark: mode == .darkAqua)
                        .map { Contrast.ratio(Contrast.composite(color, over: $0), $0) }.min()!
                    check(worst >= 4.5, "\(paper.rawValue)/\(mode.rawValue) \(kind): \(String(format: "%.2f", worst)):1")
                }
            }
        }
        for hex in ["#223038", "#1b2330", "#f3ead8", "#fdf6e3", "#002b36", "#2e3440", "#e8f0e8", "#ffe4e1", "#3b2f2f", "#9aa5b1"] {
            let paper = ThemeNote.color(fromHex: hex)!
            let colors = CodeInk.colors(for: ThemeNote.derivedInk(for: paper))
            for kind in kinds {
                let color = Contrast.resolved(colors[kind]!, in: NSAppearance(named: .aqua)!)
                let worst = [paper, ThemeNote.derivedChromeColor(for: paper), ThemeNote.derivedCardColor(for: paper)]
                    .map { Contrast.ratio(color, $0) }.min()!
                check(worst >= 4.5, "theme \(hex) \(kind): \(String(format: "%.2f", worst)):1")
            }
        }
    }

    suite("code colours reach 7:1 where Increase Contrast inks do") {
        for (name, ink, paper) in AdaptiveInk.catalogue where paper.paperColor != nil {
            let strong = InkTheme(text: paper.ink.text, secondary: ink.lightHighContrast, accent: paper.ink.accent, link: paper.ink.link, guide: paper.ink.guide)
            for (kind, color) in CodeInk.colors(for: strong) {
                let resolved = Contrast.resolved(color, in: NSAppearance(named: .aqua)!)
                let worst = AccentInk.surfaces(for: paper, dark: false).map { Contrast.ratio(resolved, $0) }.min()!
                check(worst >= 7, "\(name) \(kind): \(String(format: "%.2f", worst)):1")
            }
        }
    }
}

private func attributes(_ view: ChecklistTextView) -> [String] {
    var result: [String] = []
    guard let storage = view.textStorage else { return [] }
    storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attributes, range, _ in
        let font = (attributes[.font] as? NSFont).map { "\($0.fontName) \($0.pointSize)" } ?? "-"
        let color = (attributes[.foregroundColor] as? NSColor).map { "\($0)" } ?? "-"
        let mark = attributes[.backgroundColor] == nil ? "" : " marked"
        let strike = (attributes[.strikethroughStyle] as? Int ?? 0) == 0 ? "" : " struck"
        // Per character, so how the runs were cut up does not matter.
        for _ in 0..<range.length { result.append(font + color + mark + strike) }
    }
    return result
}

private func isMonospaced(_ view: ChecklistTextView, at location: Int) -> Bool {
    (view.textStorage?.attribute(.font, at: location, effectiveRange: nil) as? NSFont)?.isFixedPitch ?? false
}

private func proseView(_ text: String) -> ChecklistTextView {
    let view = makeTextView(text)
    view.baseFont = .systemFont(ofSize: 13)
    view.applyChecklistStyling()
    view.recomputeMathResults()
    view.recomputeLinkMatches()
    return view
}

func runFenceEditorTests() {

    suite("nothing between fences is styled or parsed") {
        let inside = "# head\n- [x] done\n**b** ==h== https://example.com/a/b/c/d\n2+2"
        let view = proseView("```\n\(inside)\n```\n3+3")
        let length = ("```\n\(inside)\n```" as NSString).length
        check((0..<length).allSatisfy { isMonospaced(view, at: $0) }, "monospaced throughout, markers included")
        check(!isMonospaced(view, at: length + 2), "and not after")
        equal(view.mathResultTextsForTesting, ["6"], "only the sum outside has a result")
        equal(view.linkMatches.count, 0, "no links")
        check(view.headingMarkers.isEmpty && view.highlightMarkers.isEmpty && view.emphasisMarkers.isEmpty, "no folded markers")
        let struck = (0..<length).contains { (view.textStorage?.attribute(.strikethroughStyle, at: $0, effectiveRange: nil) as? Int ?? 0) != 0 }
        check(!struck, "a ticked item in code is not struck through")
    }

    suite("keys inside a fence are plain") {
        let text = "```\n- [ ] a\n1. b\n```"
        let view = proseView(text)
        view.setSelectedRange(NSRange(location: 11, length: 0))
        view.insertNewline(nil)
        equal(view.string, "```\n- [ ] a\n\n1. b\n```", "Return adds a line and no checkbox")
        view.insertTab(nil)
        equal(view.string, "```\n- [ ] a\n\t\n1. b\n```", "Tab is a tab")
        view.toggleChecklist(nil)
        view.toggleBold(nil)
        view.toggleHighlight(nil)
        equal(view.string, "```\n- [ ] a\n\t\n1. b\n```", "the marker commands do nothing")
        view.setSelectedRange(NSRange(location: 0, length: 0))
        let outside = proseView("- [ ] a\n```\nx\n```")
        outside.setSelectedRange(NSRange(location: 7, length: 0))
        outside.insertNewline(nil)
        equal(outside.string, "- [ ] a\n- [ ] \n```\nx\n```", "lists above a fence still continue")
    }

    suite("a list note can hold a code block typed line by line") {
        let view = proseView("list\n- [ ] a\n")
        for line in ["```", "x", "```"] {
            view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
            view.insertText(line, replacementRange: view.selectedRange())
            view.insertNewline(nil)
        }
        equal(view.string, "list\n- [ ] a\n```\nx\n```\n", "no line of it became an item")
    }

    suite("the whole-note keyword still wins") {
        let view = proseView("code\n```\n# x\n```")
        check(view.isCodeMode, "code mode")
        check(view.fenceMap.blocks.isEmpty, "fences mean nothing in it")
    }

    suite("opening, closing and editing a fence repaints exactly what changed") {
        let view = proseView("one\n```swift\nlet a = 1\n``\n**two**")
        check(!isMonospaced(view, at: 14), "open: ordinary text")
        view.setSelectedRange(NSRange(location: 25, length: 0))
        view.insertText("`", replacementRange: view.selectedRange())
        check(isMonospaced(view, at: 14), "closed: code")
        equal(attributes(view), attributes(proseView(view.string)), "same as styling from scratch")
        view.insertText("", replacementRange: NSRange(location: 4, length: 1))
        check(!isMonospaced(view, at: 14), "a marker broken: ordinary again")
        equal(attributes(view), attributes(proseView(view.string)), "same as styling from scratch")

        // A comment opened inside a block runs to the end of it, and no further.
        let code = "```c\nint a;\nint b;\n```\nint c;"
        let blocks = proseView(code).fenceMap.blocks
        let edited = "```c\nint a;/*\nint b;\n```\nint c;"
        let change = ChecklistTextView.fenceChange(
            editedRange: NSRange(location: 11, length: 2), delta: 2, length: (edited as NSString).length,
            from: blocks, to: proseView(edited).fenceMap.blocks
        )
        equal(change, .init(blocks: nil, lines: NSRange(location: 14, length: 6)), "only the line below")
        let typed = "```c\nint ab;\nint b;\n```\nint c;"
        let none = ChecklistTextView.fenceChange(
            editedRange: NSRange(location: 10, length: 1), delta: 1, length: (typed as NSString).length,
            from: blocks, to: proseView(typed).fenceMap.blocks
        )
        equal(none, .init(), "ordinary typing in code repaints nothing else")
    }

    suite("random edits around fences always end as if styled from scratch") {
        var wrong = 0
        let pieces = ["```", "```swift", "~~~", "/*", "*/", "\"\"\"", "let a = 1", "**b**", "- [x] c", "# d", "2+2", "\n", "\n", "\n", "`", "x", ""]
        for _ in 0..<60 {
            let view = proseView((0..<14).map { _ in pieces.randomElement()! }.joined(separator: "\n"))
            for _ in 0..<12 {
                let length = (view.string as NSString).length
                let location = Int.random(in: 0...length)
                let removed = Int.random(in: 0...min(4, length - location))
                view.insertText(pieces.randomElement()!, replacementRange: NSRange(location: location, length: removed))
            }
            if attributes(view) != attributes(proseView(view.string)) { wrong += 1 }
        }
        equal(wrong, 0, "60 notes, 12 edits each")
    }
}
