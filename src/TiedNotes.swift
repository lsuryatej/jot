import Foundation

/// Something the open note could be tied to, for a menu or the palette.
struct TieOffer: Equatable {
    var kind: NoteContext.Kind
    /// The app it was offered for. Kept, because by the time the user picks
    /// it Jot is in front.
    var app: FrontApp
    /// Nil while Jot doesn't know which website or folder it is. Picking it
    /// then finds out, which is when macOS may ask for permission.
    var context: NoteContext?
    /// The note is tied to exactly this already.
    var isTied: Bool

    var title: String {
        switch (kind, context) {
        case (.folder, let context?): return "Tie Note to Folder “\(context.label)”"
        case (_, let context?): return "Tie Note to \(context.label)"
        case (.website, nil): return "Tie Note to This Website"
        case (.folder, nil): return "Tie Note to This Folder"
        case (.app, nil): return "Tie Note to \(app.name)"
        }
    }
}

enum TieProblem: Equatable {
    case denied(app: String, kind: NoteContext.Kind)
    case privateWindow(app: String)
    case noWebsite(app: String)
    case noFolder
    case noAnswer(app: String)
    case appQuit(app: String)
    /// A macOS prompt from an earlier try is still on screen.
    case stillAsking
    case noteGone

    /// Where a denied permission is changed.
    static let automationSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!

    var message: String {
        switch self {
        case .denied(let app, let kind):
            let what = kind == .folder ? "which folder is open" : "which website is open"
            return "Jot isn’t allowed to ask \(app) \(what). To change that, turn on \(app) under Jot in System Settings › Privacy & Security › Automation."
        case .privateWindow(let app): return "That \(app) window is private, so Jot didn’t look at it."
        case .noWebsite(let app): return "\(app) doesn’t have a website open."
        case .noFolder: return "The front Finder window isn’t showing a folder."
        case .noAnswer(let app): return "\(app) didn’t answer. Try again in a moment."
        case .appQuit(let app): return "\(app) is no longer open."
        case .stillAsking: return "macOS is still waiting for your answer about the last one."
        case .noteGone: return "That note no longer exists."
        }
    }
}

enum TieOutcome: Equatable {
    /// `movedFrom` is the note that had this tie until now, if one did.
    case tied(NoteContext, movedFrom: UUID?)
    case failed(TieProblem)
}

/// Ties notes to apps, websites and folders, and finds the one that fits.
/// Everything here is called, and answers, on the main thread; the asking
/// happens elsewhere.
final class TiedNotes {
    /// How long the hotkey waits for a browser or Finder.
    static let limit: TimeInterval = 0.15
    /// For a tie the user is watching for, where patience beats an error.
    private static let patientLimit: TimeInterval = 5

    /// The app whose website or folder couldn't be looked up for want of
    /// permission, though some note is tied to one. Jot must not prompt for
    /// it, so this lets a menu say why nothing happened.
    private(set) var blockedApp: FrontApp?

    private let reader: ContextReader
    private let front: () -> FrontApp?
    private let notes: () -> [Note]
    private let apply: ([ContextChange]) -> Void
    private let limit: TimeInterval

    private let queue = DispatchQueue(label: "Jot.TiedNotes", qos: .userInteractive)
    /// True until the last question has really finished, not merely been
    /// given up on, so a hung browser is only ever asked once at a time.
    private var isReading = false
    private var isTying = false
    private var pending: (token: Int, answer: (ContextReading?) -> Void)?
    private var lastToken = 0
    private var timer: DispatchSourceTimer?

    init(
        scripting: ContextScripting = SystemContextScripting(),
        front: @escaping () -> FrontApp?,
        notes: @escaping () -> [Note],
        apply: @escaping ([ContextChange]) -> Void,
        limit: TimeInterval = TiedNotes.limit
    ) {
        self.reader = ContextReader(scripting: scripting)
        self.front = front
        self.notes = notes
        self.apply = apply
        self.limit = limit
    }

    // MARK: - Opening

    /// Which note the hotkey should show; nil means stay on the open one.
    ///
    /// Answers before returning when the app alone settles it, which is every
    /// time unless a website or folder is tied and a browser or Finder is in
    /// front. Otherwise within 0.15 s, falling back to the app's note. Call it
    /// before showing the window, and don't wait for it. Never prompts.
    func noteForHotKey(_ completion: @escaping (UUID?) -> Void) {
        cancelLookup()
        guard let app = front() else { return completion(nil) }
        let all = notes()
        let byApp = ContextRules.note(for: ContextSituation(appID: app.bundleID), in: all)
        guard let detail = app.detail, all.contains(where: { $0.context?.kind == detail }), !isReading else {
            return completion(byApp)
        }
        read(app) { [weak self] reading in
            guard let self else { return }
            switch reading {
            case .denied, .notAskedYet: self.blockedApp = app
            case .none, .noAnswer, .notRunning: break
            default: self.blockedApp = nil
            }
            guard case .found(let context)? = reading else { return completion(byApp) }
            var situation = ContextSituation(appID: app.bundleID)
            if context.kind == .website { situation.host = context.value } else { situation.folder = context.value }
            completion(ContextRules.note(for: situation, in: self.notes()))
        }
    }

    /// Drops the answer still on its way, if any: the user has typed, picked
    /// another note or hidden Jot.
    func cancelLookup() {
        pending = nil
        timer?.cancel()
        timer = nil
    }

    /// Asks off the main thread and answers exactly once, with nil when time
    /// runs out, unless cancelled.
    private func read(_ app: FrontApp, _ answer: @escaping (ContextReading?) -> Void) {
        lastToken += 1
        let token = lastToken
        pending = (token, answer)
        isReading = true

        let deadline = ProcessInfo.processInfo.systemUptime + limit
        // Strict: macOS may otherwise put off a background app's timers.
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(deadline: .now() + limit, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.settle(token, nil) }
        timer.resume()
        self.timer = timer

        queue.async { [weak self, reader, limit] in
            let reading = reader.read(app, askingUser: false, within: limit)
            // Judged here, not on arrival: drawing the window can keep the
            // main thread busy, which doesn't make the answer late.
            let inTime = ProcessInfo.processInfo.systemUptime <= deadline
            DispatchQueue.main.async {
                self?.isReading = false
                self?.settle(token, inTime ? reading : nil)
            }
        }
    }

    private func settle(_ token: Int, _ reading: ContextReading?) {
        guard let pending, pending.token == token else { return }
        cancelLookup()
        pending.answer(reading)
    }

    // MARK: - Tying

    /// What the note could be tied to right now, most specific first. Asks no
    /// other app anything, so a website or folder has a general title; see
    /// `nameOffers`.
    func offers(for noteID: UUID) -> [TieOffer] {
        guard let app = front() else { return [] }
        let current = notes().first { $0.id == noteID }?.context
        let appContext = NoteContext(kind: .app, value: app.bundleID, label: app.name)
        let appOffer = TieOffer(
            kind: .app, app: app, context: appContext,
            isTied: current.map { ContextRules.isSame($0, appContext) } ?? false
        )
        guard let detail = app.detail else { return [appOffer] }
        return [TieOffer(kind: detail, app: app, context: nil, isTied: false), appOffer]
    }

    /// The same offers with the website or folder by name, if Jot already has
    /// permission to ask; `completion` is not called when there is nothing
    /// better to say. A private window or a page that is no website takes the
    /// offer away. Never prompts.
    func nameOffers(for noteID: UUID, _ completion: @escaping ([TieOffer]) -> Void) {
        var offers = offers(for: noteID)
        // The hotkey's own question comes first if it is still out.
        guard let first = offers.first, first.context == nil, !isReading else { return }
        read(first.app) { [weak self] reading in
            guard let self else { return }
            switch reading {
            case .found(let context):
                let current = self.notes().first { $0.id == noteID }?.context
                offers[0].context = context
                offers[0].isTied = current.map { ContextRules.isSame($0, context) } ?? false
            case .nothing, .privateWindow: offers.removeFirst()
            default: return
            }
            completion(offers)
        }
    }

    /// Ties the note, taking the tie off any note that had it. This, for an
    /// offer that has no name yet, is the only thing in Jot that can bring up
    /// macOS's prompt about a browser or Finder.
    func tie(_ offer: TieOffer, to noteID: UUID, _ completion: @escaping (TieOutcome) -> Void) {
        if let context = offer.context { return completion(finish(context, noteID)) }
        guard !isTying else { return completion(.failed(.stillAsking)) }
        isTying = true
        // Not on `queue`: a prompt can stay up for minutes, and the hotkey
        // must go on working behind it.
        DispatchQueue.global(qos: .userInitiated).async { [weak self, reader] in
            let reading = reader.read(offer.app, askingUser: true, within: Self.patientLimit)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isTying = false
                let name = offer.app.name
                switch reading {
                case .found(let context):
                    self.blockedApp = nil
                    completion(self.finish(context, noteID))
                case .nothing: completion(.failed(offer.kind == .folder ? .noFolder : .noWebsite(app: name)))
                case .privateWindow: completion(.failed(.privateWindow(app: name)))
                case .denied, .notAskedYet: completion(.failed(.denied(app: name, kind: offer.kind)))
                case .notRunning: completion(.failed(.appQuit(app: name)))
                case .noAnswer: completion(.failed(.noAnswer(app: name)))
                }
            }
        }
    }

    private func finish(_ context: NoteContext, _ noteID: UUID) -> TieOutcome {
        let changes = ContextRules.changes(tying: context, to: noteID, in: notes())
        guard !changes.isEmpty else { return .failed(.noteGone) }
        apply(changes)
        return .tied(context, movedFrom: changes.first { $0.context == nil }?.noteID)
    }

    /// "Untie Note from github.com", or nil when the note isn't tied.
    func untieTitle(for noteID: UUID) -> String? {
        notes().first { $0.id == noteID }?.context.map { "Untie Note from \($0.label)" }
    }

    func untie(_ noteID: UUID) {
        guard notes().contains(where: { $0.id == noteID && $0.context != nil }) else { return }
        apply([ContextChange(noteID: noteID, context: nil)])
    }
}
