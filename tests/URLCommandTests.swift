import Foundation

// URLCommand is a pure parser, so these tests feed it literal URL strings and
// compare the resulting value. Nothing here touches the app or opens a URL.

/// Parses a literal string. A malformed string yields nil, same as a rejected
/// command, which is fine: every test below states which one it expects.
private func parsed(_ string: String) -> ParsedURLCommand? {
    guard let url = URL(string: string) else { return nil }
    return URLCommand.parse(url)
}

private func command(_ string: String) -> URLCommand? {
    parsed(string)?.command
}

func runURLCommandTests() {
    suite("URLCommand: actions") {
        equal(command("jot://new?text=hello"), .new(text: "hello"), "new with text")
        equal(command("jot://new"), .new(text: nil), "new without text is a blank note")
        equal(command("jot://new?text="), .new(text: nil), "new with empty text is a blank note")
        equal(command("jot://append?text=more"), .append(text: "more"), "append with text")
        equal(command("jot://show"), .show, "show")
        equal(command("jot://toggle"), .toggle, "toggle")
        equal(command("jot://today"), .today(text: nil), "today's note")
        equal(command("jot://today?text=call%20Mira"), .today(text: "call Mira"), "with something to add")
        equal(command("jot://today?text=%20%0A"), .today(text: nil), "blank text adds nothing")
        equal(command("jot://search?q=groceries"), .search(query: "groceries"), "search with q")
        equal(command("jot://search?query=groceries"), .search(query: "groceries"), "search with query alias")
        equal(command("jot://open?index=1"), .open(index: 1), "open index 1 stays 1-based")
        equal(command("jot://open?index=12"), .open(index: 12), "open index 12")
        equal(command("jot://show?extra=ignored"), .show, "unknown params are ignored")
    }

    suite("URLCommand: decoding") {
        equal(command("jot://new?text=hello%20world"), .new(text: "hello world"), "%20 decodes to space")
        equal(command("jot://append?text=line1%0Aline2"), .append(text: "line1\nline2"), "%0A decodes to newline")
        equal(command("jot://new?text=caf%C3%A9%20%E6%97%A5%E6%9C%AC"), .new(text: "café 日本"), "UTF-8 percent escapes decode")
        equal(command("jot://new?text=2+2"), .new(text: "2+2"), "plus stays a literal plus")
        equal(command("jot://new?text=a%2Bb%26c%3Dd"), .new(text: "a+b&c=d"), "encoded reserved characters decode")
        equal(command("jot://search?q=a&q=b"), .search(query: "a"), "first repeated param wins")
    }

    suite("URLCommand: case and form") {
        equal(command("JOT://new?text=x"), .new(text: "x"), "scheme is case-insensitive")
        equal(command("jot://NEW?text=x"), .new(text: "x"), "host is case-insensitive")
        equal(command("Jot://Toggle"), .toggle, "mixed case scheme and host")
        equal(command("jot:///new?text=x"), .new(text: "x"), "path form jot:///new")
        equal(command("jot:///toggle"), .toggle, "path form jot:///toggle")
        equal(command("jot:///SHOW"), .show, "path form is case-insensitive")
    }

    suite("URLCommand: rejections") {
        check(parsed("jot://delete") == nil, "unknown action is nil")
        check(parsed("jot://overwrite?text=x") == nil, "no destructive overwrite action")
        check(parsed("jot://") == nil, "no action is nil")
        check(parsed("https://new?text=x") == nil, "wrong scheme is nil")
        check(parsed("jotx://new") == nil, "lookalike scheme is nil")
        check(parsed("jot://append") == nil, "append without text is nil")
        check(parsed("jot://append?text=") == nil, "append with empty text is nil")
        check(parsed("jot://append?text=%20%0A%09") == nil, "append with whitespace-only text is nil")
        check(parsed("jot://search") == nil, "search without q is nil")
        check(parsed("jot://search?q=") == nil, "search with empty q is nil")
        check(parsed("jot://open") == nil, "open without index is nil")
        check(parsed("jot://open?index=0") == nil, "open index 0 is nil")
        check(parsed("jot://open?index=-3") == nil, "open negative index is nil")
        check(parsed("jot://open?index=two") == nil, "open non-numeric index is nil")
        check(parsed("jot://open?index=1.5") == nil, "open fractional index is nil")
    }

    suite("URLCommand: size cap") {
        let atCap = String(repeating: "a", count: URLCommand.maxTextLength)
        let overCap = atCap + "a"
        equal(URLCommand.maxTextLength, 100_000, "cap is 100 000 characters")
        equal(command("jot://new?text=\(atCap)"), .new(text: atCap), "text at the cap is accepted")
        check(parsed("jot://new?text=\(overCap)") == nil, "new over the cap is nil")
        check(parsed("jot://append?text=\(overCap)") == nil, "append over the cap is nil")
        check(parsed("jot://search?q=\(overCap)") == nil, "search over the cap is nil")
    }

    suite("URLCommand: x-success") {
        let https = parsed("jot://new?text=x&x-success=https%3A%2F%2Fexample.com%2Fdone%3Fok%3D1")
        equal(https?.command, .new(text: "x"), "command survives alongside a callback")
        equal(https?.successCallback, URL(string: "https://example.com/done?ok=1"), "https callback accepted and decoded")
        equal(parsed("jot://toggle?x-success=raycast%3A%2F%2Fconfetti")?.successCallback,
              URL(string: "raycast://confetti"), "custom app scheme accepted")
        equal(parsed("jot://show?x-success=shortcuts://")?.successCallback,
              URL(string: "shortcuts://"), "unencoded custom scheme accepted")

        let file = parsed("jot://new?text=x&x-success=file%3A%2F%2F%2Fetc%2Fpasswd")
        equal(file?.command, .new(text: "x"), "file callback does not fail the command")
        check(file != nil && file?.successCallback == nil, "file callback dropped")
        let js = parsed("jot://show?x-success=javascript%3Aalert(1)")
        check(js != nil && js?.successCallback == nil, "javascript callback dropped")
        let data = parsed("jot://show?x-success=data%3Atext%2Fhtml%2Chi")
        check(data != nil && data?.successCallback == nil, "data callback dropped")
        let loop = parsed("jot://show?x-success=jot%3A%2F%2Ftoggle")
        check(loop != nil && loop?.successCallback == nil, "jot callback dropped to avoid loops")
        let upper = parsed("jot://show?x-success=FILE%3A%2F%2F%2Ftmp")
        check(upper != nil && upper?.successCallback == nil, "blocked scheme check is case-insensitive")
        let relative = parsed("jot://show?x-success=just-a-path")
        check(relative != nil && relative?.successCallback == nil, "schemeless callback dropped")
        check(parsed("jot://show")?.successCallback == nil, "no callback means nil")
    }
}
