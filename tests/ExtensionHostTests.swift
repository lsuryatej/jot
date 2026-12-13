import Foundation

// Tests for ExtensionHost + ExtensionPrelude. Every sample extension here is
// a few lines written for this test, in a throwaway temp directory.

private func makeExtensionsRoot() -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("jot-ext-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private func writeExtension(_ root: URL, _ folder: String, manifest: String?, script: String?) {
    let dir = root.appendingPathComponent(folder, isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    if let manifest { try? manifest.write(to: dir.appendingPathComponent("extension.json"), atomically: true, encoding: .utf8) }
    if let script { try? script.write(to: dir.appendingPathComponent("index.js"), atomically: true, encoding: .utf8) }
}

private func manifest(_ name: String, scope: String? = nil) -> String {
    let scopePart = scope.map { #", "dataScope": "\#($0)""# } ?? ""
    return #"{"name": "\#(name)", "version": "1.0.0"\#(scopePart)}"#
}

func runExtensionHostTests() {
    suite("ExtensionHost: invocation grammar") {
        func parse(_ s: String) -> [String]? {
            guard let p = ExtensionHost.parseInvocation(s) else { return nil }
            return [p.name] + p.args
        }
        equal(parse("::upper"), ["upper"], "bare name")
        equal(parse("   ::upper  "), ["upper"], "surrounding whitespace trimmed")
        equal(parse("::upper()"), ["upper"], "empty parens: no args")
        equal(parse("::add(1, 2)"), ["add", "1", "2"], "two args trimmed")
        equal(parse(#"::say("hello, world", x)"#), ["say", "hello, world", "x"], "comma inside quotes kept")
        equal(parse(#"::say("she said \"hi\"")"#), ["say", #"she said "hi""#], "escaped quotes unescaped")
        equal(parse("::f(a,,b)"), ["f", "a", "", "b"], "empty middle arg kept")
        equal(parse("::snake_Case9"), ["snake_Case9"], "underscore and digits in name")
        equal(parse("upper"), nil, "no :: prefix")
        equal(parse(":upper"), nil, "single colon")
        equal(parse("::"), nil, "empty name")
        equal(parse("::up-per"), nil, "hyphen not allowed in name")
        equal(parse("::up(1"), nil, "unclosed paren")
        equal(parse("::up(1) trailing"), nil, "text after the call")
        equal(parse("text ::up"), nil, "command not at line start")
    }

    let root = makeExtensionsRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    writeExtension(root, "case", manifest: manifest("Case", scope: "line"), script: """
        var ext = new Extension({ name: 'Case', version: '1.0.0', author: 'test', category: 'text', dataScope: 'line' });
        var up = new Command({ name: 'upper', parameters: [new Parameter({ type: 'string', name: 'text', helpText: 'what', required: true })],
                               type: 'replaceLine', helpText: 'Uppercase text', aliases: ['up', 'UP'], extension: ext });
        up.execute = function (payload) {
          var p = this.getParsedParams(payload);
          return new ReturnObject({ status: 'success', message: '', payload: p[0].toUpperCase() });
        };
        new Command({ name: 'stamp', type: 'insert', extension: ext,
                      execute: function () { return new ReturnObject({ status: 'success', payload: 'STAMP' }); } });
        new Command({ name: 'wipe', type: 'replaceAll', extension: ext,
                      execute: function () { return new ReturnObject({ status: 'success', payload: 'all gone' }); } });
        new Command({ name: 'bare', extension: ext, execute: function () { return 'bare string'; } });
        new Command({ name: 'oops', extension: ext,
                      execute: function () { return new ReturnObject({ status: 'error', message: 'nope' }); } });
        new Command({ name: 'boom', extension: ext, execute: function () { throw new Error('kaboom'); } });
        new Command({ name: 'num', extension: ext, execute: function () { return new ReturnObject({ status: 'success', payload: 42 }); } });
        new Command({ name: 'say', extension: ext, execute: function (p) { console.log('saying', p.parameters.length); return 'ok'; } });
        """)

    let scopeScript = """
        var ext = new Extension({ name: 'X', version: '1' });
        new Command({ name: '%NAME%', extension: ext, execute: function (p) {
          return JSON.stringify({ line: p.line, fullText: p.fullText, prefs: typeof p.preferences });
        } });
        """
    writeExtension(root, "scope-none", manifest: manifest("ScopeNone", scope: "none"),
                   script: scopeScript.replacingOccurrences(of: "%NAME%", with: "seeNone"))
    writeExtension(root, "scope-line", manifest: manifest("ScopeLine", scope: "line"),
                   script: scopeScript.replacingOccurrences(of: "%NAME%", with: "seeLine"))
    writeExtension(root, "scope-full", manifest: manifest("ScopeFull"),   // default scope is full
                   script: scopeScript.replacingOccurrences(of: "%NAME%", with: "seeFull"))

    writeExtension(root, "params", manifest: manifest("Params"), script: """
        var ext = new Extension({ name: 'Params' });
        new Command({ name: 'types', extension: ext, parameters: [
            new Parameter({ type: 'int', name: 'n', required: true }),
            new Parameter({ type: 'float', name: 'f', default: 1.5 }),
            new Parameter({ type: 'bool', name: 'b', default: false }),
            new Parameter({ type: 'expression', name: 'e', default: 0 }),
            new Parameter({ type: 'string', name: 's' })
          ], execute: function (payload) { return JSON.stringify(this.getParsedParams(payload)); } });
        new Command({ name: 'para', extension: ext, parameters: [
            new Parameter({ type: 'string', name: 'head', required: true }),
            new Parameter({ type: 'paragraph', name: 'body', default: '' })
          ], execute: function (payload) { return JSON.stringify(this.getParsedParams(payload)); } });
        """)

    writeExtension(root, "loop", manifest: manifest("Loop"), script: """
        new Command({ name: 'spin', execute: function () { while (true) {} } });
        """)
    writeExtension(root, "leak", manifest: manifest("Leak"), script: """
        new Command({ name: 'setGlobal', execute: function () { globalThis.jotLeak = 'leaked'; leakCounter = (typeof leakCounter === 'number' ? leakCounter : 0) + 1; return 'set'; } });
        new Command({ name: 'counter', execute: function () { return String(typeof leakCounter === 'number' ? leakCounter : 0); } });
        """)
    writeExtension(root, "peek", manifest: manifest("Peek"), script: """
        new Command({ name: 'readGlobal', execute: function () { return typeof jotLeak === 'undefined' ? 'clean' : jotLeak; } });
        new Command({ name: 'apis', execute: function () {
          return [typeof fetch, typeof XMLHttpRequest, typeof setTimeout, typeof setInterval, typeof require, typeof __jotLog].join(',');
        } });
        """)

    // Broken ones: each must be skipped and reported while the rest still load.
    writeExtension(root, "bad-json", manifest: "{ name: not json", script: "new Command({ name: 'badjson', execute: function(){ return 'x'; } });")
    writeExtension(root, "no-manifest", manifest: nil, script: "new Command({ name: 'nomanifest', execute: function(){ return 'x'; } });")
    writeExtension(root, "no-script", manifest: manifest("NoScript"), script: nil)
    writeExtension(root, "bad-scope", manifest: #"{"name": "BadScope", "version": "1", "dataScope": "everything"}"#, script: "new Command({ name: 'badscope' });")
    writeExtension(root, "throws", manifest: manifest("Throws"), script: "new Command({ name: 'neverSeen' }); throw new Error('load failure');")
    writeExtension(root, "syntax", manifest: manifest("Syntax"), script: "new Command({ name: 'syntaxy' ")
    writeExtension(root, "load-loop", manifest: manifest("LoadLoop"), script: "while (true) {}")
    writeExtension(root, "dupe", manifest: manifest("Dupe"), script: "new Command({ name: 'upper', execute: function(){ return 'dupe'; } });")

    let host = ExtensionHost(directory: root)
    var logLines: [String] = []
    host.log = { logLines.append($0) }
    let loadStart = Date()
    let problems = host.reload()
    let loadElapsed = Date().timeIntervalSince(loadStart)

    func problem(_ folder: String, _ fragment: String) -> Bool {
        problems.contains { $0.hasPrefix(folder + ":") && $0.localizedCaseInsensitiveContains(fragment) }
    }

    suite("ExtensionHost: loading and problems") {
        check(JSExecutionLimit.isAvailable, "JSContextGroupSetExecutionTimeLimit resolved")
        check(problem("bad-json", "invalid extension.json"), "malformed extension.json reported")
        check(problem("no-manifest", "missing extension.json"), "missing extension.json reported")
        check(problem("no-script", "missing index.js"), "missing index.js reported")
        check(problem("bad-scope", "invalid extension.json"), "unknown dataScope rejected as invalid manifest")
        check(problem("throws", "load failure"), "JS exception at load reported with its message")
        check(problem("syntax", "error at load"), "syntax error at load reported")
        check(problem("load-loop", "timed out"), "infinite loop at load times out and is reported")
        check(problem("dupe", "already provided"), "duplicate command name reported")
        check(loadElapsed < 4, "reload finishes promptly despite a looping extension")
        equal(problems.count, 8, "exactly the eight broken folders reported")
        check(host.commands["badjson"] == nil && host.commands["nomanifest"] == nil, "skipped extensions contribute no commands")
        check(host.commands["neverSeen"] == nil, "extension that threw at load contributes no commands")
        equal(host.commands["upper"]?.extensionName, "Case", "first extension keeps a contested name")
        equal(host.commands["upper"]?.helpText, "Uppercase text", "helpText collected without running")
        equal(host.commands["stamp"]?.type, "insert", "type collected")
        equal(host.commands["up"]?.name, "upper", "alias maps to the canonical command")
        equal(host.commands["UP"]?.name, "upper", "second alias maps too")
        check(host.commands["seeNone"] != nil && host.commands["spin"] != nil, "healthy extensions still load")
    }

    suite("ExtensionHost: running and result mapping") {
        equal(host.run(line: "plain text", fullText: "", lineRange: nil), .notACommand, "non-command line")
        equal(host.run(line: "::missing(1)", fullText: "", lineRange: nil), .unknownCommand("missing"), "unknown command")
        equal(host.run(line: "::upper(hello)", fullText: "x\n::upper(hello)", lineRange: 2..<17), .replaceLine("HELLO"), "replaceLine (default)")
        equal(host.run(line: "::up(abc)", fullText: "", lineRange: nil), .replaceLine("ABC"), "alias runs the command")
        equal(host.run(line: "::UP(q)", fullText: "", lineRange: nil), .replaceLine("Q"), "second alias runs too")
        equal(host.run(line: "::stamp", fullText: "", lineRange: nil), .insertAfterLine("STAMP"), "insert maps to insertAfterLine")
        equal(host.run(line: "::wipe", fullText: "", lineRange: nil), .replaceAll("all gone"), "replaceAll")
        equal(host.run(line: "::bare", fullText: "", lineRange: nil), .replaceLine("bare string"), "bare string return is a success payload")
        equal(host.run(line: "::num", fullText: "", lineRange: nil), .replaceLine("42"), "payload coerced to string")
        equal(host.run(line: "::oops", fullText: "", lineRange: nil), .failure("nope"), "status error maps to failure(message)")
        equal(host.run(line: "::boom", fullText: "", lineRange: nil), .failure("kaboom"), "thrown exception maps to failure")
        equal(host.run(line: "::upper", fullText: "", lineRange: nil), .failure(#"Missing required parameter "text""#), "required parameter missing")
        logLines = []
        _ = host.run(line: "::say(a, b)", fullText: "", lineRange: nil)
        equal(logLines, ["[Case] log: saying 2"], "console.log routed to the log callback")
    }

    suite("ExtensionHost: dataScope enforced host-side") {
        let note = "first line\n::seeX\nlast line"
        func seen(_ name: String) -> ExtensionRunResult {
            host.run(line: "::\(name)", fullText: note, lineRange: nil)
        }
        equal(seen("seeNone"), .replaceLine(#"{"line":"","fullText":"","prefs":"object"}"#), "none: no line, no text")
        equal(seen("seeLine"), .replaceLine(#"{"line":"::seeLine","fullText":"","prefs":"object"}"#), "line: line only")
        equal(seen("seeFull"), .replaceLine(#"{"line":"::seeFull","fullText":"first line\n::seeX\nlast line","prefs":"object"}"#), "full (default): both")
    }

    suite("ExtensionHost: getParsedParams") {
        func parsed(_ line: String) -> ExtensionRunResult { host.run(line: line, fullText: "", lineRange: nil) }
        equal(parsed("::types(7)"), .replaceLine("[7,1.5,false,0,null]"), "defaults fill omitted params; missing optional is undefined")
        equal(parsed("::types(-3, 2.25, yes, 12.5kg, hi)"), .replaceLine(#"[-3,2.25,true,12.5,"hi"]"#), "int/float/bool/expression/string")
        equal(parsed("::types(3, , OFF)"), .replaceLine("[3,1.5,false,0,null]"), "empty arg takes the default; bool is case-insensitive")
        equal(parsed("::types()"), .failure(#"Missing required parameter "n""#), "required int missing")
        equal(parsed("::types(2.5)"), .failure(#"Parameter "n" must be a whole number"#), "int rejects fractions")
        equal(parsed("::types(1, abc)"), .failure(#"Parameter "f" must be a number"#), "float rejects text")
        equal(parsed("::types(1, 2, maybe)"), .failure(#"Parameter "b" must be true or false"#), "bool rejects other words")
        equal(parsed("::para(Title, one, two, three)"), .replaceLine(#"["Title","one, two, three"]"#), "trailing paragraph absorbs extra args")
        equal(parsed("::para(Title)"), .replaceLine(#"["Title",""]"#), "paragraph default")
    }

    suite("ExtensionHost: sandbox") {
        let start = Date()
        let spun = host.run(line: "::spin", fullText: "", lineRange: nil)
        let elapsed = Date().timeIntervalSince(start)
        equal(spun, .failure("Timed out after 1 s"), "while(true){} is terminated")
        check(elapsed < 3, "timeout returns in under 3 s (took \(String(format: "%.2f", elapsed)) s)")
        equal(host.run(line: "::upper(after)", fullText: "", lineRange: nil), .replaceLine("AFTER"), "host still works after a timeout")

        equal(host.run(line: "::setGlobal", fullText: "", lineRange: nil), .replaceLine("set"), "extension sets a global")
        equal(host.run(line: "::readGlobal", fullText: "", lineRange: nil), .replaceLine("clean"), "another extension can't see it")
        _ = host.run(line: "::setGlobal", fullText: "", lineRange: nil)
        equal(host.run(line: "::counter", fullText: "", lineRange: nil), .replaceLine("0"), "same extension's next run starts fresh too")
        equal(host.run(line: "::apis", fullText: "", lineRange: nil),
              .replaceLine("undefined,undefined,undefined,undefined,undefined,undefined"),
              "no fetch, XMLHttpRequest, setTimeout, setInterval, require, or raw log bridge")
    }

    suite("ExtensionHost: empty or missing directory") {
        let missing = ExtensionHost(directory: root.appendingPathComponent("nope"))
        equal(missing.reload(), [], "missing directory is not a problem")
        check(missing.commands.isEmpty, "and has no commands")
        equal(missing.run(line: "::upper(x)", fullText: "", lineRange: nil), .unknownCommand("upper"), "command unknown there")
    }
}
