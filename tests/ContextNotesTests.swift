import Foundation

/// Stands in for every other app. No test here may reach the real thing:
/// that could put a permission prompt on the screen of whoever runs them.
private final class FakeScripting: ContextScripting {
    private let lock = NSLock()
    private var log: [String] = []
    var permission: AutomationPermission = .granted
    /// What the user answers when asked.
    var onPrompt: AutomationPermission = .granted
    var answers: [ContextQuestion: ScriptAnswer] = [:]
    /// How long each question, and the prompt, takes.
    var delay: TimeInterval = 0
    var promptDelay: TimeInterval = 0

    var calls: [String] { lock.withLock { log } }
    var prompts: Int { calls.filter { $0 == "prompt" }.count }

    func permission(for app: FrontApp, askingUser: Bool) -> AutomationPermission {
        if Thread.isMainThread { lock.withLock { log.append("on main thread") } }
        if askingUser, permission == .notAskedYet {
            lock.withLock { log.append("prompt") }
            Thread.sleep(forTimeInterval: promptDelay)
            permission = onPrompt
        } else {
            lock.withLock { log.append("permission") }
        }
        return permission
    }

    func ask(_ question: ContextQuestion, of app: FrontApp, timeout: TimeInterval) -> ScriptAnswer {
        lock.withLock { log.append("\(question)") }
        Thread.sleep(forTimeInterval: delay)
        return answers[question] ?? .nothing
    }
}

private let safari = FrontApp(bundleID: "com.apple.Safari", name: "Safari", pid: 101)
private let chrome = FrontApp(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 102)
private let finder = FrontApp(bundleID: "com.apple.finder", name: "Finder", pid: 103)
private let firefox = FrontApp(bundleID: "org.mozilla.firefox", name: "Firefox", pid: 104)
private let xcode = FrontApp(bundleID: "com.apple.dt.Xcode", name: "Xcode", pid: 105)

private func site(_ host: String) -> NoteContext { NoteContext(kind: .website, value: host, label: host) }
private func folder(_ path: String) -> NoteContext { NoteContext(kind: .folder, value: path, label: path) }
private func app(_ app: FrontApp) -> NoteContext { NoteContext(kind: .app, value: app.bundleID, label: app.name) }
private func note(_ text: String, _ context: NoteContext? = nil) -> Note {
    var note = Note(text: text)
    note.context = context
    return note
}

/// Runs the main run loop until `done` or two seconds have gone by.
private func wait(until done: () -> Bool) {
    let end = Date().addingTimeInterval(2)
    while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }
}

private func pause(_ seconds: TimeInterval) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
}

private final class World {
    let scripting = FakeScripting()
    var front: FrontApp?
    var notes: [Note]
    var applied: [[ContextChange]] = []
    var tied: TiedNotes!

    init(_ front: FrontApp?, _ notes: [Note], limit: TimeInterval = TiedNotes.limit) {
        self.front = front
        self.notes = notes
        tied = TiedNotes(
            scripting: scripting,
            front: { [unowned self] in self.front },
            notes: { [unowned self] in self.notes },
            apply: { [unowned self] changes in
                self.applied.append(changes)
                for change in changes {
                    guard let index = self.notes.firstIndex(where: { $0.id == change.noteID }) else { continue }
                    self.notes[index].context = change.context
                }
            },
            limit: limit
        )
    }

    /// The hotkey's answer, and whether it came before the call returned.
    func hotKey() -> (id: UUID?, atOnce: Bool, answered: Bool) {
        var answers: [UUID?] = []
        tied.noteForHotKey { answers.append($0) }
        let atOnce = !answers.isEmpty
        wait { !answers.isEmpty }
        return (answers.first ?? nil, atOnce, answers.count == 1)
    }

    func tie(_ offer: TieOffer, to id: UUID) -> TieOutcome? {
        var outcome: TieOutcome?
        tied.tie(offer, to: id) { outcome = $0 }
        wait { outcome != nil }
        return outcome
    }
}

func runContextNotesTests() {
    suite("Tied notes: websites") {
        func host(_ address: String) -> String? { ContextWebsite.context(forAddress: address)?.value }
        equal(host("https://github.com/lsuryatej/jot?tab=1#readme"), "github.com", "only the host is kept")
        equal(host("https://www.GitHub.com"), "github.com", "www. and case don't matter")
        equal(host("http://example.com:8443/x"), "example.com", "nor does the port")
        equal(host("https://user:secret@example.com/"), "example.com", "a name and password are dropped")
        equal(host("https://example.com./"), "example.com", "nor a trailing dot")
        equal(host("https://www.com/"), "www.com", "www.com keeps its www")
        equal(host("https://gist.github.com"), "gist.github.com", "other subdomains are kept")
        equal(host("https://example.com?q=a b|c%zz"), "example.com", "an odd query doesn't hide the host")
        equal(host("https://xn--mnchen-3ya.de/"), "xn--mnchen-3ya.de", "an international name as browsers report it")
        equal(host("https://MÜNCHEN.de/"), "xn--mnchen-3ya.de", "and as people write it, are one host")
        equal(ContextWebsite.context(forAddress: "https://www.xn--mnchen-3ya.de/")?.label, "münchen.de", "the label is readable")
        equal(host("http://192.168.1.1/admin"), "192.168.1.1", "a router's page is a website")
        equal(host("http://[2001:db8::1]:80/"), "[2001:db8::1]", "an IPv6 address too")
        for none in ["", "missing value", "file:///Users/x/a.html", "about:blank", "chrome://settings/", "edge://newtab",
                     "favorites://", "chrome-extension://abc/x.html", "view-source:https://github.com", "data:text/html,x",
                     "javascript:void(0)", "https://", "https:///x", "github.com", "http://localhost:3000/",
                     "http://app.localhost/", "http://127.0.0.1:8080", "http://[::1]:5173/", "http://0.0.0.0:8000"] {
            equal(host(none), nil, "\(none.isEmpty ? "an empty address" : none) is no website")
        }
        equal(host("http://127.example.com"), "127.example.com", "a name that starts with 127. is still a website")
        equal(ContextWebsite.normalise("www.GitHub.com:443/x"), "github.com", "a bare host is read the same way")
    }

    suite("Tied notes: folders") {
        equal(ContextFolder.normalise("/Users/x/Work/"), "/Users/x/Work", "trailing slash")
        equal(ContextFolder.normalise("/a//b/./c/../d"), "/a/b/d", "doubled slashes and dots")
        equal(ContextFolder.normalise("~/Work"), NSHomeDirectory() + "/Work", "~ is the home folder")
        equal(ContextFolder.normalise("/"), "/", "the top of the disk")
        equal(ContextFolder.normalise("Work"), nil, "a relative path is no folder")
        equal(ContextFolder.normalise(""), nil, "nor is an empty one")
        equal(ContextFolder.context(forPath: "/nowhere/Invoices/")?.label, "Invoices", "labelled by its name")

        let base = FileManager.default.temporaryDirectory.appendingPathComponent("jot-context-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let real = base.appendingPathComponent("Real"), link = base.appendingPathComponent("Link")
        try! FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try! FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        equal(ContextFolder.resolve(link.path + "/"), ContextFolder.resolve(real.path), "a symlink is the folder it leads to")

        equal(ContextFolder.depth(of: "/a/b", containing: "/a/b"), 2, "a folder contains itself")
        equal(ContextFolder.depth(of: "/a/b", containing: "/a/b/c/d"), 2, "and anything inside")
        equal(ContextFolder.depth(of: "/a/Work", containing: "/a/Workshop"), nil, "but not one with a longer name")
        equal(ContextFolder.depth(of: "/a/b", containing: "/a"), nil, "nor the folder it is in")
    }

    suite("Tied notes: choosing") {
        let plain = note("plain"), forChrome = note("chrome", app(chrome)), forGitHub = note("gh", site("github.com"))
        let work = note("work", folder("/u/Work")), client = note("client", folder("/u/Work/ClientA/"))
        let all = [plain, forChrome, forGitHub, work, client]
        func pick(_ id: String?, _ host: String? = nil, _ folder: String? = nil) -> UUID? {
            ContextRules.note(for: ContextSituation(appID: id, host: host, folder: folder), in: all)
        }
        equal(pick("com.google.chrome", "github.com"), forGitHub.id, "a website beats its browser")
        equal(pick("com.google.Chrome", "gist.github.com"), forChrome.id, "a subdomain is another website")
        equal(pick("com.apple.finder", nil, "/u/Work/ClientB"), work.id, "a folder claims what is inside it")
        equal(pick("com.apple.finder", nil, "/u/Work/ClientA/2026"), client.id, "the deepest tied folder wins")
        equal(pick("com.google.Chrome", "github.com", "/u/Work"), forGitHub.id, "a website beats a folder")
        equal(pick("com.apple.finder", nil, "/u/Workshop"), nil, "no match")
        equal(pick(nil), nil, "nothing known, nothing chosen")
        let root = note("root", folder("/"))
        equal(ContextRules.note(for: ContextSituation(folder: "/x"), in: [root]), root.id, "the whole disk can be tied")
        let twin = note("twin", site("WWW.github.com"))
        equal(ContextRules.note(for: ContextSituation(host: "github.com"), in: [twin, forGitHub]), twin.id,
              "of two claims the first in the list wins, however it is spelled")
    }

    suite("Tied notes: moving a tie") {
        let a = note("a", site("www.github.com")), b = note("b", app(chrome)), c = note("c", folder("/u/Work"))
        equal(ContextRules.changes(tying: site("github.com"), to: b.id, in: [a, b, c]),
              [ContextChange(noteID: a.id, context: nil), ContextChange(noteID: b.id, context: site("github.com"))],
              "the old note loses it, the new one swaps what it had")
        equal(ContextRules.changes(tying: folder("/u/Work/ClientA"), to: a.id, in: [a, b, c]).count, 1,
              "a folder inside a tied one is its own tie")
        equal(ContextRules.changes(tying: site("github.com"), to: a.id, in: [a, b, c]).count, 1, "tying again moves nothing")
        equal(ContextRules.changes(tying: site("github.com"), to: UUID(), in: [a, b, c]), [], "no such note, no change")
        check(!ContextRules.isSame(app(chrome), site("com.google.Chrome")), "an app and a website are never the same tie")
    }

    suite("Tied notes: which app counts as in front") {
        func counts(_ id: String?, _ pid: pid_t = 5) -> Bool {
            FrontAppTracker.counts(bundleID: id, pid: pid, ownBundleID: "com.suryatejlalam.Jot", ownPID: 1)
        }
        check(counts("com.apple.Safari"), "Safari")
        check(!counts("com.suryatejlalam.Jot"), "never Jot")
        check(!counts(nil, 1), "nor Jot run without a bundle")
        check(!counts("com.apple.loginwindow"), "nor the login window")
        check(!counts("com.apple.UserNotificationCenter"), "nor a permission prompt")
    }

    suite("Tied notes: the hotkey asks nobody unless it has to") {
        let forChrome = note("chrome", app(chrome)), forSite = note("gh", site("github.com")), work = note("w", folder("/u"))
        for (front, notes, expected, why) in [
            (chrome, [forChrome, work], forChrome.id as UUID?, "a browser, but no website tied"),
            (finder, [forChrome, forSite], nil, "Finder, but no folder tied"),
            (xcode, [forChrome, forSite, work], nil, "neither browser nor Finder"),
            (firefox, [forSite, note("ff", app(firefox))], nil, "Firefox can't be asked"),
        ] {
            let world = World(front, notes)
            let result = world.hotKey()
            check(result.atOnce, "answers at once: \(why)")
            equal(world.scripting.calls, [], "asks nothing: \(why)")
            if front != firefox { equal(result.id, expected, "app match: \(why)") }
            else { equal(result.id, notes[1].id, "Firefox falls back to its app") }
        }
        let nowhere = World(nil, [forSite])
        check(nowhere.hotKey().atOnce && nowhere.hotKey().id == nil, "no front app: stay on the open note")
    }

    suite("Tied notes: the hotkey finds the website or folder") {
        let forChrome = note("chrome", app(chrome)), forSite = note("gh", site("github.com")), work = note("w", folder("/u/Work"))
        let world = World(chrome, [forChrome, forSite, work])
        world.scripting.answers = [.windowMode: .text("normal"), .pageAddress: .text("https://github.com/private/repo")]
        equal(world.hotKey().id, forSite.id, "the website's note")
        equal(world.scripting.calls, ["permission", "windowMode", "pageAddress"], "permission, then private or not, then the address")
        world.scripting.answers[.pageAddress] = .text("https://example.com")
        equal(world.hotKey().id, forChrome.id, "another website: the browser's note")

        world.front = finder
        world.scripting.answers[.frontFolder] = .text("file:///u/Work/Client%20A/")
        equal(world.hotKey().id, work.id, "a folder inside a tied one")
        world.scripting.answers[.frontFolder] = .nothing
        equal(world.hotKey().id, nil, "a Finder view that is no folder")
    }

    suite("Tied notes: the hotkey never prompts") {
        let forChrome = note("chrome", app(chrome)), forSite = note("gh", site("github.com"))
        for state in [AutomationPermission.notAskedYet, .denied, .notRunning] {
            let world = World(chrome, [forChrome, forSite])
            world.scripting.permission = state
            equal(world.hotKey().id, forChrome.id, "\(state): the app's note")
            equal(world.scripting.calls, ["permission"], "\(state): no prompt, no question")
            equal(world.tied.blockedApp, state == .notRunning ? nil : chrome, "\(state): a menu can say why")
        }
    }

    suite("Tied notes: private windows") {
        let forSite = note("gh", site("github.com"))
        for mode in ["incognito", "inprivate", "msng", ""] {
            let world = World(chrome, [forSite])
            world.scripting.answers = [.windowMode: .text(mode), .pageAddress: .text("https://github.com")]
            equal(world.hotKey().id, nil, "window mode '\(mode)' matches nothing")
            check(!world.scripting.calls.contains("pageAddress"), "and its address is never asked for")
            equal(world.tie(world.tied.offers(for: forSite.id)[0], to: forSite.id),
                  .failed(.privateWindow(app: "Google Chrome")), "nor can it be tied")
        }
        check(!ContextBrowser.safari.tellsPrivateWindows, "Safari can't say")
        check(ContextBrowser.arc.isOrdinaryWindow("false") && !ContextBrowser.arc.isOrdinaryWindow("true"), "Arc answers yes or no")
        check(!ContextBrowser.arc.isOrdinaryWindow(nil), "no answer is not an ordinary window")
    }

    suite("Tied notes: a browser that hangs") {
        let forChrome = note("chrome", app(chrome)), forSite = note("gh", site("github.com"))
        let world = World(chrome, [forChrome, forSite])
        world.scripting.answers = [.windowMode: .text("normal"), .pageAddress: .text("https://github.com")]
        world.scripting.delay = 0.4
        var answers: [UUID?] = []
        let start = ProcessInfo.processInfo.systemUptime
        world.tied.noteForHotKey { answers.append($0) }
        check(ProcessInfo.processInfo.systemUptime - start < 0.05, "the call itself returns at once")
        wait { !answers.isEmpty }
        let took = ProcessInfo.processInfo.systemUptime - start
        check(took >= 0.14 && took < 0.35, "gives up at 150 ms (took \(Int(took * 1000)))")
        equal(answers, [forChrome.id], "with the app's note")

        let again = world.hotKey()
        check(again.atOnce && again.id == forChrome.id, "pressed again meanwhile: the app's note, at once")
        equal(world.scripting.calls.filter { $0 == "permission" }.count, 1, "and no second question is queued")

        pause(0.5)
        equal(answers.count, 1, "the late answer is dropped")
        check(!world.scripting.calls.contains("pageAddress"), "and the next question is not even put")
        world.scripting.delay = 0
        equal(world.hotKey().id, forSite.id, "once it recovers it is asked again")
    }

    suite("Tied notes: a busy main thread and a cancelled lookup") {
        let forSite = note("gh", site("github.com"))
        let world = World(safari, [forSite])
        world.scripting.answers = [.pageAddress: .text("https://github.com")]
        var answers: [UUID?] = []
        world.tied.noteForHotKey { answers.append($0) }
        Thread.sleep(forTimeInterval: 0.25)
        wait { !answers.isEmpty }
        equal(answers, [forSite.id], "an answer that was ready in time counts, however long the window took to draw")

        world.tied.noteForHotKey { answers.append($0) }
        world.tied.cancelLookup()
        pause(0.25)
        equal(answers.count, 1, "cancelled because the user typed: no answer at all")

        world.scripting.delay = 0.03
        world.tied.noteForHotKey { answers.append($0) }
        world.notes = []
        wait { answers.count == 2 }
        equal(answers.last ?? forSite.id, nil, "a note deleted meanwhile is not opened")
    }

    suite("Tied notes: offers") {
        let open = note("open"), forSite = note("gh", site("github.com"))
        let world = World(chrome, [open, forSite])
        equal(world.tied.offers(for: open.id).map(\.title), ["Tie Note to This Website", "Tie Note to Google Chrome"], "before asking")
        equal(world.scripting.calls, [], "offering asks nobody")
        world.scripting.answers = [.windowMode: .text("normal"), .pageAddress: .text("https://www.github.com/x")]
        var named: [TieOffer]?
        func name(_ id: UUID) { named = nil; world.tied.nameOffers(for: id) { named = $0 }; wait { named != nil } }
        name(forSite.id)
        equal(named?.map(\.title), ["Tie Note to github.com", "Tie Note to Google Chrome"], "by name")
        equal(named?.map(\.isTied), [true, false], "and marked when already tied")
        world.scripting.answers[.pageAddress] = .text("chrome://newtab/")
        name(open.id)
        equal(named?.map(\.title), ["Tie Note to Google Chrome"], "a new tab is no website")

        named = nil
        world.scripting.permission = .notAskedYet
        world.tied.nameOffers(for: open.id) { named = $0 }
        pause(0.1)
        equal(named, nil, "without permission the general titles stand")
        equal(world.scripting.prompts, 0, "and opening a menu never prompts")

        world.front = finder
        equal(world.tied.offers(for: open.id).map(\.title), ["Tie Note to This Folder", "Tie Note to Finder"], "Finder")
        world.scripting.permission = .granted
        world.scripting.answers[.frontFolder] = .text("file:///u/Invoices/")
        name(open.id)
        equal(named?.first?.title, "Tie Note to Folder “Invoices”", "a folder by name")
        world.front = firefox
        equal(world.tied.offers(for: open.id).map(\.title), ["Tie Note to Firefox"], "Firefox offers only itself")
        world.front = nil
        equal(world.tied.offers(for: open.id), [], "no app, no offers")
    }

    suite("Tied notes: tying") {
        let open = note("open"), old = note("old", site("github.com"))
        let world = World(chrome, [open, old])
        world.scripting.permission = .notAskedYet
        world.scripting.answers = [.windowMode: .text("normal"), .pageAddress: .text("https://github.com/secret/path?token=1")]
        equal(world.tie(world.tied.offers(for: open.id)[0], to: open.id),
              .tied(site("github.com"), movedFrom: old.id), "tied, and moved from the old note")
        equal(world.scripting.prompts, 1, "macOS asked once")
        equal(world.notes.map(\.context), [site("github.com"), nil], "only the host is stored")
        equal(world.hotKey().id, open.id, "and the hotkey finds it")

        equal(world.tied.untieTitle(for: open.id), "Untie Note from github.com", "untie title")
        world.tied.untie(open.id)
        equal(world.notes[0].context, nil, "untied")
        equal(world.tied.untieTitle(for: open.id), nil, "nothing left to untie")
        let count = world.applied.count
        world.tied.untie(open.id)
        equal(world.applied.count, count, "untying twice changes nothing")

        let calls = world.scripting.calls.count
        equal(world.tie(world.tied.offers(for: open.id)[1], to: open.id), .tied(app(chrome), movedFrom: nil), "to an app")
        equal(world.scripting.calls.count, calls, "which asks nobody")
    }

    suite("Tied notes: tying that fails") {
        let open = note("open")
        let world = World(chrome, [open])
        let offer = world.tied.offers(for: open.id)[0]
        world.scripting.answers = [.windowMode: .text("normal"), .pageAddress: .text("about:blank")]
        equal(world.tie(offer, to: open.id), .failed(.noWebsite(app: "Google Chrome")), "no website open")
        world.scripting.answers[.pageAddress] = .noAnswer
        equal(world.tie(offer, to: open.id), .failed(.noAnswer(app: "Google Chrome")), "no answer")
        world.scripting.permission = .notRunning
        equal(world.tie(offer, to: open.id), .failed(.appQuit(app: "Google Chrome")), "quit")
        world.scripting.permission = .notAskedYet
        world.scripting.onPrompt = .denied
        let denied = world.tie(offer, to: open.id)
        equal(denied, .failed(.denied(app: "Google Chrome", kind: .website)), "refused")
        if case .failed(let problem)? = denied {
            check(problem.message.contains("Privacy & Security › Automation"), "says where to change it")
        }
        equal(world.applied, [], "nothing was changed by any of them")
    }

    suite("Tied notes: while the prompt is up") {
        let open = note("open"), forChrome = note("chrome", app(chrome)), forSite = note("x", site("example.com"))
        let world = World(chrome, [open, forChrome, forSite])
        world.scripting.permission = .notAskedYet
        world.scripting.promptDelay = 0.3
        world.scripting.answers = [.windowMode: .text("normal"), .pageAddress: .text("https://github.com")]
        let offer = world.tied.offers(for: open.id)[0]
        var outcome: TieOutcome?
        world.tied.tie(offer, to: open.id) { outcome = $0 }
        wait { world.scripting.prompts == 1 }
        equal(world.hotKey().id, forChrome.id, "the hotkey still works")
        equal(world.tie(offer, to: open.id), .failed(.stillAsking), "a second try doesn't stack a prompt")
        world.notes.removeFirst()
        wait { outcome != nil }
        equal(outcome, .failed(.noteGone), "the note was deleted before the user answered")
        equal(world.scripting.prompts, 1, "one prompt in all")
    }

    suite("Tied notes: Apple events are well formed (built, never sent)") {
        func codes(_ question: ContextQuestion, _ app: FrontApp) -> [String] {
            guard let event = SystemContextScripting.event(asking: question, of: app) else { return [] }
            var out: [String] = [], object = event.paramDescriptor(forKeyword: SystemContextScripting.fourCC("----"))
            while let current = object, current.descriptorType == SystemContextScripting.fourCC("obj "),
                  let record = current.coerce(toDescriptorType: SystemContextScripting.fourCC("reco")) {
                let want = record.forKeyword(SystemContextScripting.fourCC("want"))?.typeCodeValue
                let key = record.forKeyword(SystemContextScripting.fourCC("seld"))
                if want == SystemContextScripting.fourCC("prop") {
                    let code = key?.typeCodeValue ?? 0
                    out.append(String(bytes: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }, encoding: .ascii)!)
                } else {
                    let code = want ?? 0
                    out.append(String(bytes: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }, encoding: .ascii)! + " \(key?.int32Value ?? 0)")
                }
                object = record.forKeyword(SystemContextScripting.fourCC("from"))
            }
            return out
        }
        equal(codes(.pageAddress, safari), ["pURL", "cTab", "cwin 1"], "URL of current tab of window 1")
        equal(codes(.pageAddress, chrome), ["URL ", "acTa", "cwin 1"], "URL of active tab of window 1")
        equal(codes(.windowMode, chrome), ["mode", "cwin 1"], "mode of window 1")
        equal(codes(.frontFolder, finder), ["pURL", "fvtg", "brow 1"], "URL of target of Finder window 1")
        equal(codes(.windowMode, safari), [], "Safari is not asked what it can't answer")
        equal(codes(.pageAddress, firefox), [], "Firefox is not asked at all")
        equal(NSAppleEventDescriptor(boolean: false).stringValue, "false", "a yes or no reads as text")
        let xml = "<property name=\"name\" code=\"pnam\"/>\n<property type=\"boolean\" code=\"Inco\" name=\"incognito\"/>"
        equal(SystemContextScripting.propertyCode(named: "incognito", inDictionary: xml), "Inco", "a code from an app's dictionary")
        equal(SystemContextScripting.propertyCode(named: "mode", inDictionary: xml), nil, "or none")
    }
}
