import AppKit

/// An app the user was working in.
struct FrontApp: Equatable {
    var bundleID: String
    var name: String
    var pid: pid_t

    /// What could be asked of this app beyond its name, if anything.
    var detail: NoteContext.Kind? {
        if bundleID.lowercased() == "com.apple.finder" { return .folder }
        return ContextBrowser(bundleID: bundleID) == nil ? nil : .website
    }
}

// MARK: - Which app is in front

/// Remembers the last app in front that wasn't Jot.
///
/// Most ways of tying a note happen inside Jot, when Jot itself is the front
/// app, so asking "what is in front?" at that moment is already too late.
final class FrontAppTracker {
    private var last: NSRunningApplication?
    /// The last one with a Dock icon. A launcher that opened Jot is `last`,
    /// but has no window left to go back to.
    private var lastRegular: NSRunningApplication?
    private var observer: NSObjectProtocol?

    init() {
        remember(NSWorkspace.shared.frontmostApplication)
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            self?.remember(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        }
    }

    deinit {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    /// The front app, or the one before it when that is Jot. Nil once that
    /// app has quit.
    var current: FrontApp? {
        remember(NSWorkspace.shared.frontmostApplication)
        guard let last, !last.isTerminated, let id = last.bundleIdentifier else { return nil }
        return FrontApp(bundleID: id, name: last.localizedName ?? id, pid: last.processIdentifier)
    }

    private func remember(_ app: NSRunningApplication?) {
        guard let app, Self.counts(
            bundleID: app.bundleIdentifier, pid: app.processIdentifier,
            ownBundleID: Bundle.main.bundleIdentifier, ownPID: getpid()
        ) else { return }
        last = app
        if app.activationPolicy == .regular { lastRegular = app }
    }

    /// The app to give the keyboard back to when Jot goes away.
    var toReturnTo: NSRunningApplication? {
        if let last, !last.isTerminated, last.activationPolicy == .regular || Self.hasWindow(last) { return last }
        return lastRegular.flatMap { $0.isTerminated ? nil : $0 }
    }

    private static func hasWindow(_ app: NSRunningApplication) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return windows.contains {
            $0[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier
                // Below the menu bar's icons, which are windows too.
                && ($0[kCGWindowLayer as String] as? Int ?? .max) < Int(CGWindowLevelForKey(.mainMenuWindow))
        }
    }

    /// The login window and macOS's own permission dialogs come to the front
    /// without the user having gone anywhere.
    private static let passing: Set<String> = [
        "com.apple.loginwindow", "com.apple.securityagent", "com.apple.usernotificationcenter",
    ]

    static func counts(bundleID: String?, pid: pid_t, ownBundleID: String?, ownPID: pid_t) -> Bool {
        guard pid != ownPID else { return false }
        guard let bundleID else { return true }
        return bundleID != ownBundleID && !passing.contains(bundleID.lowercased())
    }
}

// MARK: - Browsers

/// Browsers whose front page can be asked for. Firefox has no way to ask.
enum ContextBrowser: Equatable {
    case safari, chromium, arc

    init?(bundleID: String) {
        switch bundleID.lowercased() {
        case "com.apple.safari": self = .safari
        case "com.google.chrome", "com.microsoft.edgemac", "com.brave.browser", "com.vivaldi.vivaldi":
            self = .chromium
        case "company.thebrowser.browser": self = .arc
        default: return nil
        }
    }

    /// Safari's scripting has nothing that says a window is private.
    var tellsPrivateWindows: Bool { self != .safari }

    /// Only the one answer that means an ordinary window will do. Edge may
    /// call its private mode something else, and a browser that gives no
    /// answer must not have its address read on a guess.
    func isOrdinaryWindow(_ answer: String?) -> Bool {
        switch self {
        case .safari: return true
        case .chromium: return answer == "normal"
        case .arc: return answer == "false"
        }
    }
}

// MARK: - Asking

enum AutomationPermission: Equatable {
    case granted, denied, notAskedYet, notRunning
}

enum ContextQuestion: Equatable {
    case windowMode, pageAddress, frontFolder
}

enum ScriptAnswer: Equatable {
    case text(String)
    /// It answered, but there was no window or no page.
    case nothing
    /// It did not answer in time, or the question could not be put.
    case noAnswer
}

/// The only way tied notes talk to other apps, so tests can stand in for
/// them. Called off the main thread.
protocol ContextScripting {
    /// `askingUser` true may put up macOS's permission prompt, and then waits
    /// for as long as the user takes. False never prompts.
    func permission(for app: FrontApp, askingUser: Bool) -> AutomationPermission
    func ask(_ question: ContextQuestion, of app: FrontApp, timeout: TimeInterval) -> ScriptAnswer
}

enum ContextReading: Equatable {
    case found(NoteContext)
    /// No window, a new tab, a page that is no website, a Finder view such
    /// as Recents that is not a folder.
    case nothing
    case privateWindow
    case denied, notAskedYet, notRunning, noAnswer
}

struct ContextReader {
    let scripting: ContextScripting

    /// What the app has open. The address is cut down to its host here, and
    /// nothing longer leaves this function.
    ///
    /// `seconds` covers the questions, not the time a user spends on the
    /// permission prompt.
    func read(_ app: FrontApp, askingUser: Bool, within seconds: TimeInterval) -> ContextReading {
        guard let detail = app.detail else { return .nothing }
        var deadline = ProcessInfo.processInfo.systemUptime + seconds
        switch scripting.permission(for: app, askingUser: askingUser) {
        case .granted: break
        case .denied: return .denied
        case .notAskedYet: return .notAskedYet
        case .notRunning: return .notRunning
        }
        if askingUser { deadline = ProcessInfo.processInfo.systemUptime + seconds }

        func ask(_ question: ContextQuestion) -> ScriptAnswer {
            let left = deadline - ProcessInfo.processInfo.systemUptime
            return left > 0 ? scripting.ask(question, of: app, timeout: left) : .noAnswer
        }

        guard detail == .website, let browser = ContextBrowser(bundleID: app.bundleID) else {
            switch ask(.frontFolder) {
            case .text(let address):
                guard let url = URL(string: address), url.isFileURL,
                      let context = ContextFolder.context(forPath: url.path) else { return .nothing }
                return .found(context)
            case .nothing: return .nothing
            case .noAnswer: return .noAnswer
            }
        }

        // Before the address, so a private window's is never read at all.
        if browser.tellsPrivateWindows {
            switch ask(.windowMode) {
            case .text(let mode): guard browser.isOrdinaryWindow(mode) else { return .privateWindow }
            case .nothing: return .nothing
            case .noAnswer: return .noAnswer
            }
        }
        switch ask(.pageAddress) {
        case .text(let address): return ContextWebsite.context(forAddress: address).map(ContextReading.found) ?? .nothing
        case .nothing: return .nothing
        case .noAnswer: return .noAnswer
        }
    }
}

// MARK: - The real thing

/// Sends Apple events directly instead of running AppleScript: no osascript
/// to start each time, a timeout macOS enforces, and an event addressed to a
/// process can't launch an app that has quit, as `tell application` does.
struct SystemContextScripting: ContextScripting {
    func permission(for app: FrontApp, askingUser: Bool) -> AutomationPermission {
        let target = NSAppleEventDescriptor(processIdentifier: app.pid)
        let status = AEDeterminePermissionToAutomateTarget(
            target.aeDesc, typeWildCard, typeWildCard, askingUser
        )
        switch Int(status) {
        case Int(noErr): return .granted
        case Int(errAEEventNotPermitted): return .denied
        case Int(errAEEventWouldRequireUserConsent): return .notAskedYet
        default: return .notRunning
        }
    }

    func ask(_ question: ContextQuestion, of app: FrontApp, timeout: TimeInterval) -> ScriptAnswer {
        // Apple events count time in sixtieths of a second, and zero of them
        // means wait for ever.
        guard timeout >= 2.0 / 60, let event = Self.event(asking: question, of: app) else { return .noAnswer }
        // Permission has been checked by now; the last flag makes sure that
        // even one withdrawn a moment ago can't turn this into a prompt.
        let options: NSAppleEventDescriptor.SendOptions = [
            .waitForReply, .neverInteract,
            .init(rawValue: UInt(kAEDoNotPromptForUserConsent)),
        ]
        do {
            let reply = try event.sendEvent(options: options, timeout: timeout)
            if let error = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber)), error.int32Value != 0 {
                return .nothing
            }
            guard let answer = reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else { return .nothing }
            if let text = answer.stringValue { return .text(text) }
            return .nothing
        } catch let error as NSError {
            // These mean the event got no reply. Any other error is the app's
            // own reply: no such window, or a Finder view that is no folder.
            let unanswered = [
                Int(errAETimeout), Int(procNotFound), Int(connectionInvalid),
                Int(errAEEventNotPermitted), Int(errAEEventWouldRequireUserConsent),
            ]
            return unanswered.contains(error.code) ? .noAnswer : .nothing
        }
    }

    // MARK: Building the questions

    /// `get URL of active tab of window 1`, spelled as Apple event codes.
    /// They come from each app's own dictionary file (its .sdef).
    static func event(asking question: ContextQuestion, of app: FrontApp) -> NSAppleEventDescriptor? {
        let path: [String]
        var windowClass = "cwin"
        switch (question, ContextBrowser(bundleID: app.bundleID)) {
        case (.frontFolder, nil):
            windowClass = "brow"
            path = ["fvtg", "pURL"]
        case (.windowMode, .chromium): path = ["mode"]
        case (.windowMode, .arc):
            guard let code = arcPrivateCode(pid: app.pid) else { return nil }
            path = [code]
        case (.pageAddress, .safari): path = ["cTab", "pURL"]
        case (.pageAddress, .chromium), (.pageAddress, .arc): path = ["acTa", "URL "]
        default: return nil
        }

        var object = specifier(
            want: windowClass, form: "indx", key: NSAppleEventDescriptor(int32: 1), of: .null()
        )
        for property in path {
            object = object.flatMap {
                specifier(want: "prop", form: "prop",
                          key: NSAppleEventDescriptor(typeCode: fourCC(property)), of: $0)
            }
        }
        guard let object else { return nil }
        let event = NSAppleEventDescriptor(
            eventClass: fourCC("core"), eventID: fourCC("getd"),
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: app.pid),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(object, forKeyword: AEKeyword(keyDirectObject))
        return event
    }

    private static func specifier(
        want: String, form: String, key: NSAppleEventDescriptor, of container: NSAppleEventDescriptor
    ) -> NSAppleEventDescriptor? {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: fourCC(want)), forKeyword: AEKeyword(keyAEDesiredClass))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: fourCC(form)), forKeyword: AEKeyword(keyAEKeyForm))
        record.setDescriptor(key, forKeyword: AEKeyword(keyAEKeyData))
        record.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
        return record.coerce(toDescriptorType: DescType(typeObjectSpecifier))
    }

    static func fourCC(_ code: String) -> FourCharCode {
        code.utf8.reduce(0) { $0 << 8 | FourCharCode($1) }
    }

    /// Arc calls it `incognito` where Chrome has `mode`. Its code isn't
    /// published, so it is looked up in the dictionary Arc ships; without it
    /// Arc's pages are left alone.
    private static func arcPrivateCode(pid: pid_t) -> String? {
        guard let bundle = NSRunningApplication(processIdentifier: pid)?.bundleURL.flatMap(Bundle.init(url:)),
              let name = bundle.object(forInfoDictionaryKey: "OSAScriptingDefinition") as? String,
              let file = bundle.resourceURL?.appendingPathComponent(name),
              let dictionary = try? String(contentsOf: file, encoding: .utf8)
        else { return nil }
        return propertyCode(named: "incognito", inDictionary: dictionary)
    }

    static func propertyCode(named name: String, inDictionary xml: String) -> String? {
        for piece in xml.components(separatedBy: "<property ").dropFirst() {
            let tag = piece.prefix { $0 != ">" }
            guard tag.contains("name=\"\(name)\""), let start = tag.range(of: "code=\"") else { continue }
            let code = String(tag[start.upperBound...].prefix { $0 != "\"" })
            return code.utf8.count == 4 ? code : nil
        }
        return nil
    }
}
