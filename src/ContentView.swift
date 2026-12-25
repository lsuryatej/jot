import SwiftUI
import AppKit
import Combine

struct ContentView: View {
    @ObservedObject var notesManager: NotesManager
    @ObservedObject var settings: SettingsManager

    @State private var selectedRange = NSRange(location: 0, length: 0)
    @State private var timeRemaining: String = ""
    /// Set when a global search result lands in the single-note editor; reset
    /// to nil by PlainTextEditor once it's scrolled/selected the match.
    @State private var scrollTarget: NSRange?
    /// Set when a result lands while docked to an edge, where every note is
    /// already visible and there's a card to scroll to instead of a range.
    @State private var edgeScrollIndex: Int?
    @State private var showingGlobalSearch = false
    /// Built fresh for each opening; nil while the palette is closed.
    @State private var palette: CommandPaletteModel?
    @State private var globalSearchSeed = ""
    /// Footer counts, refreshed a moment after typing pauses rather than on
    /// every render: counting a long note's words on each keystroke was most
    /// of the time typing took once parsing was out of the way (profiled on a
    /// 3,000-line note).
    @State private var footerStats: TextStatistics = .empty
    @State private var footerStatsUpdate: DispatchWorkItem?
    /// What a swipe landed on, shown briefly when the header bar is hidden
    /// and nothing else on screen says which note you are now reading.
    @State private var swipeFeedback: String?
    /// The room the header's controls have, for choosing words or icons.
    @State private var headerWidth: CGFloat = .infinity
    @State private var swipeFeedbackDismiss: DispatchWorkItem?
    @State private var reminderToastDismiss: DispatchWorkItem?

    /// System Settings › Accessibility › Display › Reduce motion, kept live
    /// by SwiftUI. The toast chips fade in place instead of dropping in.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    /// Chrome text follows the paper's ink, not SwiftUI's semantic colors:
    /// `.secondary` tracks the system's mode, so a light-mode user on True
    /// Dark would read dark header text on a near-black strip — the same
    /// trap the body ink already solves.
    private var ink: InkTheme {
        settings.effectiveInk
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if settings.displayMode.isEdgeDocked {
                // Docked to an edge there is room for every note at once, so
                // the stack replaces swipe navigation entirely.
                EdgeStackView(notesManager: notesManager, settings: settings, scrollToIndex: $edgeScrollIndex)
            } else {
                VStack(spacing: 0) {
                    if settings.showsHeader {
                        headerView
                    }
                    editor
                    if settings.showsFooter {
                        footerView
                    }
                }
            }

            if notesManager.activeTimerEnd != nil {
                timerOverlay
            }

            swipeFeedbackOverlay
            reminderToastOverlay

            if showingGlobalSearch {
                GlobalSearchView(notesManager: notesManager, isPresented: $showingGlobalSearch, onSelect: { result in
                    jumpTo(result)
                }, initialQuery: globalSearchSeed)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if let palette {
                CommandPaletteView(model: palette, settings: settings) { self.palette = nil }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // Over the note, not beside it in the stack: wrapping text there is
        // measured at its narrowest too, and the window grew to fit that.
        .overlay(alignment: .bottom) { storageBanner }
        .background(backdrop)
        .overlay(litEdge)
        .onReceive(NotificationCenter.default.publisher(for: .jotRequestGlobalSearch)) { note in
            palette = nil
            // A query (from `jot://search`) always opens the overlay with it;
            // the bare shortcut keeps toggling, as it always has.
            if let query = note.object as? String, !query.isEmpty {
                globalSearchSeed = query
                showingGlobalSearch = true
            } else {
                globalSearchSeed = ""
                showingGlobalSearch.toggle()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .jotPresentCommandPalette)) { note in
            showingGlobalSearch = false
            palette = palette == nil ? note.object as? CommandPaletteModel : nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .jotRequestScrollToNote)) { note in
            guard let id = note.object as? UUID else { return }
            edgeScrollIndex = notesManager.notes.firstIndex { $0.id == id }
        }
        .onReceive(NotificationCenter.default.publisher(for: .jotRequestShareText)) { note in
            if let text = note.object as? String { share(text) }
        }
        .onAppear { refreshFooterStats(after: 0) }
        // Switching notes shows the new note's counts at once; typing waits
        // for a pause. Neither compares the text itself, which on a long note
        // would cost as much as counting it.
        .onChange(of: notesManager.currentIndex) { _, _ in refreshFooterStats(after: 0) }
        .onReceive(notesManager.$notes) { _ in refreshFooterStats(after: 0.25) }
        .onReceive(NotificationCenter.default.publisher(for: .jotRequestToggleChrome)) { _ in
            toggleChrome()
        }
        .onChange(of: notesManager.reminderConfirmation) { _, newValue in
            guard newValue != nil else { return }
            showReminderToast()
        }
        .onReceive(NotificationCenter.default.publisher(for: .jotReminderNotAuthorized)) { _ in
            // Reuses the same confirmation toast/timer: this is exactly the
            // same "say what just happened with the reminder you typed"
            // moment, just the failure case of it rather than the success
            // one — the two should never both be trying to say something at
            // the same time.
            notesManager.reminderConfirmation = "Notifications are off — enable in System Settings"
            showReminderToast()
        }
    }

    // MARK: - Chrome

    /// One shortcut, one on/off state: header and footer flip together
    /// rather than needing two keystrokes to reach a clean, focus-mode
    /// screen. If they were showing different things (mixed state, reachable
    /// only via Settings), showing both first reads as "turn the chrome on"
    /// before the next press turns it fully off, rather than a surprise jump.
    private func toggleChrome() {
        let showing = settings.showsHeader || settings.showsFooter
        settings.showsHeader = !showing
        settings.showsFooter = !showing
    }

    // MARK: - Global search

    private func jumpTo(_ result: GlobalSearchResult) {
        if settings.displayMode.isEdgeDocked {
            edgeScrollIndex = result.noteIndex
            return
        }
        if notesManager.currentIndex != result.noteIndex {
            notesManager.currentIndex = result.noteIndex
        }
        scrollTarget = result.matchRange
    }

    // MARK: - Surface

    private var backdrop: some View {
        Group {
            if let paper = settings.effectivePaperColor {
                // An opaque paper replaces the blur entirely.
                Rectangle().fill(Color(nsColor: paper))
            } else {
                VisualEffectView(
                    material: NSVisualEffectView.Material(rawValue: settings.effectiveMaterialRawValue) ?? .popover
                )
                    // A tint is a wash over the material, not a replacement
                    // for it — the desktop still comes through underneath.
                    .overlay(tintWash.ignoresSafeArea())
            }
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private var tintWash: some View {
        if let tint = settings.effectiveTint.overlayColor {
            Rectangle()
                .fill(Color(nsColor: tint))
                .opacity(settings.effectiveTint.overlayOpacity)
        }
    }

    /// A hairline of light along the inside of the window edge.
    ///
    /// Real glass catches light where it turns; without this the panel reads as
    /// a flat translucent rectangle rather than a pane sitting above the
    /// desktop. Drawn inside the window's own corner radius so it tracks the
    /// system shape rather than fighting it.
    @ViewBuilder
    private var litEdge: some View {
        if settings.effectiveWantsLitEdge {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.45), .white.opacity(0.10)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }

    // MARK: - Editor

    private var editor: some View {
        PlainTextEditor(
            lineHeightMultiple: settings.effectiveLineSpacing,
            baseFont: settings.resolvedEditorFont(
                perNoteName: notesManager.currentFontName,
                perNoteSize: notesManager.currentFontSize
            ),
            letterSpacing: settings.effectiveLetterSpacing,
            ink: settings.effectiveInk,
            guide: settings.effectiveGuide,
            highlightsCurrentLine: settings.highlightsCurrentLine,
            listKeyword: settings.effectiveListKeyword,
            codeKeyword: settings.effectiveCodeKeyword,
            topInset: settings.showsHeader ? 12 : 38,
            text: Binding(
                get: { notesManager.currentText },
                set: { notesManager.currentText = $0 }
            ),
            selectedRange: $selectedRange,
            scrollTarget: $scrollTarget,
            noteID: notesManager.currentNoteID,
            viewStates: notesManager.viewStates,
            onSwipe: { direction in
                navigate(direction)
            }
        )
    }

    // MARK: - Header

    /// One line at any width. What gives way first is what an icon can say
    /// just as well: the two words, then the font's name. Left to wrap, the
    /// words broke one letter to a line and the header grew over the note.
    ///
    /// Chosen from the width rather than with `ViewThatFits`. That measures
    /// every candidate, and the font menu and stepper are AppKit controls that
    /// ask for a new layout when measured, so it laid the window out again on
    /// every frame, forever.
    ///
    /// Its least width is the narrowest version's: the panel cannot be
    /// narrower than its header, and has to be able to shrink past the others.
    private var headerView: some View {
        func width(of fit: HeaderFit) -> CGFloat {
            fit.width(
                noteCount: notesManager.notes.count,
                fontName: settings.resolvedFontName(perNote: notesManager.currentFontName)
            )
        }
        let fit = HeaderFit.allCases.first { width(of: $0) <= headerWidth } ?? .icons
        return headerRow(fit)
            .frame(minWidth: width(of: .icons), maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { headerWidth = $0 }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(nsColor: settings.effectiveChromeColor).opacity(0.8))
    }

    func headerRow(_ fit: HeaderFit) -> some View {
        HStack(spacing: 10) {
            noteNavigator

            Button {
                // Posted directly to the text view rather than routed through
                // NSApp.sendAction's responder-chain walk — that indirection
                // was the actual cause of a real, reported bug where a rapid
                // second click on Highlight corrupted text instead of
                // unwrapping it. See the notification's own doc comment in
                // PreferencesView.swift.
                NotificationCenter.default.post(name: .jotRequestToggleChecklistFromHeader, object: nil)
            } label: {
                headerLabel("Checklist", symbol: "checklist", asIcon: fit != .words)
            }
            .buttonStyle(.plain)
            .help("Toggle the checkbox on the current line or selection (⌘L)")
            .accessibilityLabel("Checklist")

            Button {
                NotificationCenter.default.post(name: .jotRequestToggleHighlightFromHeader, object: nil)
            } label: {
                headerLabel("Highlight", symbol: "highlighter", asIcon: fit != .words)
            }
            .buttonStyle(.plain)
            .help("Highlight the selection, or start a highlight at the caret (⇧⌘H)")
            .accessibilityLabel("Highlight")

            Spacer(minLength: 0)

            fontControls(nameAsIcon: fit == .icons)

            Button { share(notesManager.currentText) } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .buttonStyle(.plain)
            .help("Share this note")
            .accessibilityLabel("Share note")
        }
    }

    @ViewBuilder
    private func headerLabel(_ title: String, symbol: String, asIcon: Bool) -> some View {
        if asIcon {
            Image(systemName: symbol)
                .font(.caption)
                .frame(width: 16, height: 18)
                .contentShape(Rectangle())
        } else {
            Text(title)
                .font(.caption)
                .lineLimit(1)
        }
    }

    // MARK: - Note navigation (issue #12, design review H1)

    /// "‹ N of M ⌄ ›": the mouse's way between notes, which until now needed
    /// a swipe or a shortcut. The chevrons step by one exactly as a swipe
    /// does, and the label opens a pull-down of every note.
    ///
    /// "Note" is dropped from the visible label, not from what VoiceOver
    /// reads. With it, the chevrons and the indicator, the header asked for
    /// 406pt in a 400pt panel: Highlight hyphenated onto a second line, and
    /// pinning it to one line instead made the panel refuse to be narrower.
    ///
    /// One rule at the ends, shared with swipes, Cmd-Option-arrows, the side
    /// buttons and View › Next Note: Back stops at the first note; Next past
    /// the last note starts a new one, and is disabled only when that last
    /// note is still blank. See `NotesManager.canGoToNextNote`.
    ///
    /// Drawn in the header's own caption type and secondary ink, as the plain
    /// text it replaces was. Nothing here is an AppKit control, so the paper's
    /// ink and appearance apply as they did, and the width is reserved for the
    /// widest "Note N" at this count so the buttons beside it stay put as you
    /// move between notes.
    private var noteNavigator: some View {
        HStack(spacing: 0) {
            Button { navigate(.right) } label: {
                navigationChevron("chevron.left")
            }
            .disabled(!notesManager.canGoToPreviousNote)
            .help("Previous Note (⌥⌘←)")
            .accessibilityLabel("Previous Note")

            noteMenu

            Button { navigate(.left) } label: {
                navigationChevron("chevron.right")
            }
            .disabled(!notesManager.canGoToNextNote)
            .help("Next Note (⌥⌘→)")
            .accessibilityLabel("Next Note")
        }
        .buttonStyle(.plain)
        .font(.caption)
        .foregroundStyle(Color(nsColor: ink.secondary))
    }

    /// 14 by 18pt: a target worth aiming a pointer at, still inside the
    /// height the font stepper already gives the header, and narrow enough
    /// that the header's other buttons keep their room.
    private func navigationChevron(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.caption.weight(.semibold))
            .frame(width: 14, height: 18)
            .contentShape(Rectangle())
    }

    private var noteMenu: some View {
        let position = notesManager.currentIndex + 1
        let count = notesManager.notes.count
        return Menu {
            ForEach(Array(notesManager.notes.enumerated()), id: \.element.id) { index, note in
                Toggle(note.menuTitle, isOn: Binding(
                    get: { index == notesManager.currentIndex },
                    set: { chosen in if chosen { notesManager.goToNote(id: note.id) } }
                ))
            }
        } label: {
            HStack(spacing: 2) {
                ZStack(alignment: .leading) {
                    // The widest this label gets at this count, never shown.
                    Text("\(String(repeating: "8", count: String(count).count)) of \(count)")
                        .hidden()
                    Text("\(position) of \(count)")
                }
                .monospacedDigit()
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .bold))
            }
            .frame(height: 18)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Go to another note")
        .accessibilityLabel("Note \(position) of \(count)")
        .accessibilityHint("Choose a note to switch to")
    }

    /// Font and size for the open note specifically — the header is already
    /// optional (Cmd+/ hides it along with the footer), so putting this here
    /// rather than only in Settings costs nothing when you don't want it, and
    /// saves a trip to Settings for something you reach for per note. Kept
    /// to a bare name menu and a stepper, no labels, so it sits quietly next
    /// to the Checklist/Highlight buttons rather than crowding them.
    private func fontControls(nameAsIcon: Bool) -> some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(NoteFont.all, id: \.self) { name in
                    Button(name) { notesManager.currentFontName = name }
                }
                if notesManager.currentFontName != nil {
                    Divider()
                    Button("Use default") { notesManager.currentFontName = nil }
                }
            } label: {
                if nameAsIcon {
                    Image(systemName: "textformat")
                } else {
                    Text(settings.resolvedFontName(perNote: notesManager.currentFontName))
                        .font(.caption)
                        .lineLimit(1)
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Font: \(settings.resolvedFontName(perNote: notesManager.currentFontName))")
            .help("This note's font — Settings has a separate default for new notes")

            Stepper(
                value: Binding(
                    get: { notesManager.currentFontSize ?? settings.noteFontSize },
                    set: { notesManager.currentFontSize = SettingsManager.clampedFontSize($0) }
                ),
                in: SettingsManager.fontSizeRange,
                step: 1
            ) {
                Text("\(Int(settings.resolvedFontSize(perNote: notesManager.currentFontSize)))pt")
                    .font(.caption)
            }
            .fixedSize()
            .help("This note's size")
        }
    }

    // MARK: - Footer

    /// Live counts, and sum/average whenever the selection holds numbers.
    private var footerView: some View {
        HStack(spacing: 8) {
            Text(footerStats.summary)
                .font(.caption2)
                .foregroundStyle(Color(nsColor: ink.secondary))

            if let collected = notesManager.clipboardCollectionCount {
                Text("Collecting clipboard · \(collected)")
                    .font(.caption2)
                    .foregroundStyle(Color(nsColor: ink.accent))
                    .help("Everything you copy is added to this note. Esc or ⇧⌘K stops.")
            }

            Spacer()

            if let math = selectionMath {
                Text(math.summary)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(Color(nsColor: ink.text))
                    .help("\(math.count) numbers in the selection")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color(nsColor: settings.effectiveChromeColor).opacity(0.6))
    }

    private func refreshFooterStats(after delay: TimeInterval) {
        footerStatsUpdate?.cancel()
        let work = DispatchWorkItem { footerStats = TextStatistics.of(notesManager.currentText) }
        footerStatsUpdate = work
        if delay == 0 { work.perform() } else { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work) }
    }

    private var selectionMath: SelectionMath? {
        guard selectedRange.length > 0 else { return nil }
        let ns = notesManager.currentText as NSString
        guard selectedRange.location >= 0,
              selectedRange.location + selectedRange.length <= ns.length
        else { return nil }
        return SelectionMath.of(ns.substring(with: selectedRange))
    }

    // MARK: - Timer

    /// A plain timer is unlabeled red, matching its look before Pomodoro
    /// existed. A Pomodoro phase adds its name and swaps to green for the
    /// break half, the closest thing this chip has to a status color, so a
    /// glance says whether you're meant to be working or not without reading
    /// the clock.
    /// The owning note's title, shown only when it differs from the note on
    /// screen. On the note that actually owns the countdown, "Work"/the
    /// clock alone is enough — the same look this chip had before it could
    /// outlive navigating away. Anywhere else, without this, the chip says
    /// a timer is running but gives no hint which note to go find it on.
    private var timerOwnerLabel: String? {
        guard let ownerID = notesManager.activeTimerOwnerID,
              notesManager.notes.indices.contains(notesManager.currentIndex),
              notesManager.notes[notesManager.currentIndex].id != ownerID,
              let owner = notesManager.notes.first(where: { $0.id == ownerID })
        else { return nil }
        return owner.title
    }

    private var timerOverlay: some View {
        HStack(spacing: 6) {
            if let owner = timerOwnerLabel {
                Text(owner)
                    .font(.system(.caption2, design: .monospaced))
                    .lineLimit(1)
                    .frame(maxWidth: 90, alignment: .leading)
            }
            if let phase = notesManager.activePomodoroPhase {
                Text(phase == .work ? "Work" : "Break")
                    .font(.system(.caption, design: .monospaced).weight(.semibold))
            }
            Text(timeRemaining.isEmpty ? "--:--" : timeRemaining)
                .font(.system(.headline, design: .monospaced))
        }
        .padding(8)
        .background(Color(nsColor: TimerChipPalette.background(
            for: notesManager.activePomodoroPhase == .rest ? .rest : .work
        )))
        .foregroundStyle(Color(nsColor: TimerChipPalette.text))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        // One element that reads as a sentence, not three fragments.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(timerAccessibilityLabel)
        .padding(.top, 50)
        .padding(.trailing, 20)
        .onAppear { updateTimer() }
        .onReceive(tick) { _ in updateTimer() }
    }

    private var timerAccessibilityLabel: String {
        var parts: [String] = []
        if let phase = notesManager.activePomodoroPhase {
            parts.append(phase == .work ? "Pomodoro work" : "Pomodoro break")
        } else {
            parts.append("Timer")
        }
        if let owner = timerOwnerLabel { parts.append("for \(owner)") }
        parts.append(timeRemaining.isEmpty ? "starting" : "\(timeRemaining) remaining")
        return parts.joined(separator: ", ")
    }

    private func updateTimer() {
        guard let endDate = notesManager.activeTimerEnd else { return }
        let remaining = endDate.timeIntervalSince(Date())

        guard remaining > 0 else {
            timeRemaining = "00:00"
            // The timer's whole payoff: a sound and, if the user wants it,
            // a burst of confetti over everything else on screen.
            CelebrationWindowController.fire(
                style: settings.celebrationStyle,
                sound: settings.timerSound
            )
            notesManager.timerDidFire()
            return
        }

        let total = Int(remaining.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        timeRemaining = hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%02d:%02d", minutes, seconds)
    }

    // MARK: - Swipe feedback

    /// Swiping moves between notes; with the header hidden there is no
    /// "Note N of M" anywhere to say where you landed, so a chip says it
    /// briefly instead. Shown only when it is saying something the screen
    /// does not already show.
    @ViewBuilder
    private var swipeFeedbackOverlay: some View {
        if let swipeFeedback {
            Text(swipeFeedback)
                .font(.system(.caption, design: .monospaced))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color(nsColor: settings.effectiveHairlineColor).opacity(settings.hairlineOpacity(settings.effectiveWantsLitEdge ? 0.18 : 0.10)), lineWidth: 1))
                .frame(maxWidth: .infinity)
                .padding(.top, 44)
                .allowsHitTesting(false)
                .transition(.jotToast(reduceMotion: reduceMotion))
        }
    }

    private func navigate(_ direction: SwipeDirection) {
        switch direction {
        case .right: notesManager.previousNote()
        case .left:  notesManager.nextNote()
        }
        showSwipeFeedback()
    }

    private func showSwipeFeedback() {
        guard !settings.showsHeader,
              notesManager.notes.indices.contains(notesManager.currentIndex)
        else { return }

        let note = notesManager.notes[notesManager.currentIndex]
        withAnimation(.easeOut(duration: 0.15)) {
            swipeFeedback = "\(note.title) · \(notesManager.currentIndex + 1)/\(notesManager.notes.count)"
        }

        // A quick run of swipes restarts the clock rather than stacking
        // dismissals that fight each other.
        swipeFeedbackDismiss?.cancel()
        let dismiss = DispatchWorkItem {
            withAnimation(.easeIn(duration: 0.3)) { swipeFeedback = nil }
        }
        swipeFeedbackDismiss = dismiss
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: dismiss)
    }

    // MARK: - Storage problems

    /// Stays until it is closed or no longer true: unlike a toast, this is
    /// about whether what is being typed is safe.
    @ViewBuilder
    private var storageBanner: some View {
        if let problem = notesManager.storageProblem {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(problem.message)
                        .fixedSize(horizontal: false, vertical: true)
                    if problem.isAboutFolder {
                        Button("Choose Folder…") { NotesFolderPanel.locate(notesManager) }
                            .buttonStyle(.link)
                    }
                }
                Spacer(minLength: 0)
                Button { notesManager.storageProblem = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .help("Dismiss")
                    .accessibilityLabel("Dismiss")
            }
            .font(.caption)
            .padding(10)
            // Not the paper: this has to be read on any of them.
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
            .padding(10)
            .transition(.opacity)
        }
    }

    // MARK: - Reminder feedback

    /// A brief "Reminder set for …" confirmation the moment a `remind`
    /// directive is typed, so a wrong time or date is obvious immediately —
    /// answers the same question the swipe chip does ("did what I just do
    /// actually take?"), just for a different action. Shown regardless of
    /// display mode: reminders can be set from a windowed note or an edge
    /// card alike, unlike the swipe chip, which only ever matters with the
    /// header hidden.
    @ViewBuilder
    private var reminderToastOverlay: some View {
        if let message = notesManager.reminderConfirmation {
            Text(message)
                .font(.system(.caption, design: .monospaced))
                .lineLimit(4)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                // 13 is half a single line's height: a capsule until it wraps.
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color(nsColor: settings.effectiveHairlineColor).opacity(settings.hairlineOpacity(settings.effectiveWantsLitEdge ? 0.18 : 0.10)), lineWidth: 1))
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .padding(.top, settings.showsHeader ? 44 : 10)
                .allowsHitTesting(false)
                .transition(.jotToast(reduceMotion: reduceMotion))
        }
    }

    /// Longer on screen than the swipe chip (2.5s vs 1.4s): this is telling
    /// you something you need to actually read and check, not just
    /// confirming where you already know you landed.
    private func showReminderToast() {
        reminderToastDismiss?.cancel()
        let dismiss = DispatchWorkItem {
            withAnimation(.easeIn(duration: 0.3)) { notesManager.reminderConfirmation = nil }
        }
        reminderToastDismiss = dismiss
        // A sentence about why a note isn't syncing takes longer to read than
        // "Note copied".
        let length = Double(notesManager.reminderConfirmation?.count ?? 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + max(2.5, min(8, length / 15)), execute: dismiss)
    }

    // MARK: - Share

    private func share(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        // The panel is often not the key window, so anchoring to
        // NSApp.keyWindow made this button silently do nothing.
        guard let anchor = NSApp.windows.first(where: { $0 is FloatingPanel })?.contentView
                ?? NSApp.keyWindow?.contentView
        else { return }

        let picker = NSSharingServicePicker(items: [text])
        let rect = NSRect(x: anchor.bounds.maxX - 40, y: anchor.bounds.maxY - 40, width: 1, height: 1)
        picker.show(relativeTo: rect, of: anchor, preferredEdge: .minY)
    }
}

struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.state = .active
        view.blendingMode = .behindWindow
        view.material = material
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
    }
}

/// How much of the header is spelled out, roomiest first.
enum HeaderFit: CaseIterable {
    case words, iconsForWords, icons

    /// The room this version needs. A little generous, and checked against the
    /// real controls in `tests/ui/HeaderDispatchTests.swift`.
    func width(noteCount: Int, fontName: String) -> CGFloat {
        let caption = NSFont.preferredFont(forTextStyle: .caption1)
        func text(_ string: String) -> CGFloat { (string as NSString).size(withAttributes: [.font: caption]).width }
        let digits = String(repeating: "8", count: String(noteCount).count)
        let navigator = text("\(digits) of \(digits)") + 40
        let words = self == .words ? text("Checklist") + text("Highlight") : 32
        let font = self == .icons ? 16 : text(fontName)
        return (navigator + words + font + text("88pt") + Self.controls).rounded(.up)
    }

    /// The gaps, the font menu's arrow, the stepper and the share button.
    private static let controls: CGFloat = 114
}
