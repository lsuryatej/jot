import Foundation

/// The "What's new in Jot" window's rules: what it says, and whether this
/// launch should show it. Kept free of AppKit so the rules run under the
/// headless test harness; `WhatsNewWindow.swift` only draws it.
///
/// It shows once per feature release (1.7, 1.8, ...), never for a patch
/// (1.7.1), and never on a fresh install: someone who just installed Jot has
/// nothing to compare against, and every feature is new to them anyway.
enum WhatsNew {
    struct Item: Equatable {
        /// SF Symbol name.
        let symbol: String
        let title: String
        let detail: String
    }

    struct Release: Equatable {
        /// "2.1"
        let version: String
        let items: [Item]
    }

    /// The defaults key holding the last feature version the window was
    /// decided for, shown or not.
    static let lastSeenKey = "whatsNewLastSeenVersion"

    /// Set by `main.swift` before anything touches disk: whether a notes file
    /// was already there, which is how a first launch after an update tells
    /// itself apart from a first launch after an install. Versions before 1.7
    /// never wrote `lastSeenKey`, so the key alone can't tell.
    nonisolated(unsafe) static var notesExistedAtLaunch = false

    /// Release notes by feature version. A feature release with no entry here
    /// shows nothing.
    static let releases: [String: [Item]] = [
        "2.1": [
            Item(symbol: "text.badge.checkmark",
                 title: "Clean up pasted text",
                 detail: "Sort lines, remove duplicates or blank lines, trim spaces, join lines and change case, all from \u{2318}K."),
            Item(symbol: "plus.square.on.square",
                 title: "Duplicate a line  \u{2318}D",
                 detail: "Copies the current line, or every selected line, just below."),
            Item(symbol: "arrow.up.arrow.down",
                 title: "Move any line  \u{2303}\u{2318}\u{2191}  \u{2303}\u{2318}\u{2193}",
                 detail: "These keys used to move list items only."),
            Item(symbol: "timer",
                 title: "Steadier timers and reminders",
                 detail: "Moving lines around no longer starts a timer, and changing the case of a reminder keeps its time."),
        ],
        "2.0": [
            Item(symbol: "command",
                 title: "Command palette  \u{2318}K",
                 detail: "Find any note or command by typing a few letters of its name."),
            Item(symbol: "folder",
                 title: "Your notes are Markdown files",
                 detail: "One file per note, in a folder you can move in Settings, Privacy & Sync. Edit them anywhere and Jot keeps up."),
            Item(symbol: "link.badge.plus",
                 title: "Notes tied to what you are doing",
                 detail: "Tie a note to an app, website or folder from the right-click menu, and the shortcut opens it when you are there."),
            Item(symbol: "pin",
                 title: "Pinned notes and today's note",
                 detail: "Pin up to nine notes to \u{2318}1 to \u{2318}9. Today's Note starts one headed with the date."),
            Item(symbol: "function",
                 title: "More math",
                 detail: "Durations, dates, time zones, prev, and totals by tag such as total #food. Click a result to copy it."),
            Item(symbol: "chevron.left.forwardslash.chevron.right",
                 title: "Code blocks",
                 detail: "Put code between lines of three backticks. Name the language to colour it."),
            Item(symbol: "terminal",
                 title: "The jot command",
                 detail: "Add to, list and search notes from a terminal. Turn it on in Settings, General."),
            Item(symbol: "list.number",
                 title: "Lists are numbers only",
                 detail: "Lines starting a. or iv. are ordinary text now. What you already wrote is unchanged."),
        ],
        "1.7": [
            Item(symbol: "trash",
                 title: "Recently Deleted",
                 detail: "Deleted notes are kept for 30 days. Bring one back from Recently Deleted in the menu bar icon's right-click menu."),
            Item(symbol: "doc.on.clipboard",
                 title: "Collect Clipboard  \u{21E7}\u{2318}K",
                 detail: "Everything you copy in other apps lands in the current note, one per line. Copies made in password managers are skipped. Esc stops."),
            Item(symbol: "sum",
                 title: "Totals and functions",
                 detail: "Write total, avg or count under a column of numbers. sqrt, round, min, max and log work too."),
            Item(symbol: "square.and.arrow.up",
                 title: "Export as Markdown",
                 detail: "One note or all of them, with their images, as a folder Obsidian opens as a vault."),
            Item(symbol: "clock.arrow.circlepath",
                 title: "Restore from Backup",
                 detail: "Go back to an earlier copy of all your notes. Jot saves the current ones first, so a restore can be undone."),
            Item(symbol: "link",
                 title: "jot:// links",
                 detail: "Raycast, Alfred and Shortcuts can create notes, append to them and search them."),
            Item(symbol: "curlybraces",
                 title: "Command extensions",
                 detail: "Write your own ::commands in JavaScript. Off until you turn it on in Settings, Privacy & Sync."),
            Item(symbol: "bolt",
                 title: "Faster long notes",
                 detail: "Typing in a note thousands of lines long costs about a third of what it did."),
        ],
    ]

    /// "1.7.0" -> "1.7". Nil for anything that isn't at least major.minor.
    static func featureVersion(of version: String) -> String? {
        let parts = version.split(separator: ".").map(String.init)
        guard parts.count >= 2, parts.prefix(2).allSatisfy({ Int($0) != nil }) else { return nil }
        return parts.prefix(2).joined(separator: ".")
    }

    /// Numeric, component by component: "1.10" is after "1.9".
    static func isNewer(_ version: String, than other: String) -> Bool {
        let a = version.split(separator: ".").map { Int($0) ?? 0 }
        let b = other.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// What to show on this launch, newest first, or nil. Someone who skipped
    /// a release sees that one too: going from 1.7 to 2.1 is how most people
    /// learn that their notes became files in 2.0.
    static func toShow(appVersion: String, lastSeen: String?, notesExistedAtLaunch: Bool) -> [Release]? {
        guard let current = featureVersion(of: appVersion), releases[current]?.isEmpty == false else { return nil }
        if let lastSeen {
            guard isNewer(current, than: lastSeen) else { return nil }
        } else if !notesExistedAtLaunch {
            return nil
        }
        return releases
            .filter { version, items in
                !items.isEmpty && !isNewer(version, than: current) && lastSeen.map { isNewer(version, than: $0) } != false
            }
            .map { Release(version: $0.key, items: $0.value) }
            .sorted { isNewer($0.version, than: $1.version) }
    }

    /// Decides for this launch and records the decision, so the window
    /// appears at most once per feature version whatever happens next.
    static func consume(defaults: UserDefaults, appVersion: String) -> [Release]? {
        let missed = toShow(
            appVersion: appVersion,
            lastSeen: defaults.string(forKey: lastSeenKey),
            notesExistedAtLaunch: notesExistedAtLaunch
        )
        if let current = featureVersion(of: appVersion) {
            let lastSeen = defaults.string(forKey: lastSeenKey)
            if lastSeen == nil || isNewer(current, than: lastSeen!) {
                defaults.set(current, forKey: lastSeenKey)
            }
        }
        return missed
    }
}
