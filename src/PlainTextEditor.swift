import SwiftUI
import AppKit

/// Plain-text editor backed by `NSTextView`.
///
/// SwiftUI's `TextEditor` exposes neither the caret position nor scroll events,
/// which made per-line checklist toggling and swipe navigation impossible.
struct PlainTextEditor: NSViewRepresentable {
    var lineHeightMultiple: Double = 1.0
    var baseFont: NSFont = .monospacedSystemFont(ofSize: 13, weight: .regular)
    var letterSpacing: Double = 0
    var ink: InkTheme = .system
    var guide: PaperGuide = .none
    var highlightsCurrentLine: Bool = false
    var listKeyword: String = "list"
    var codeKeyword: String = CodeBlock.defaultKeyword
    /// Extra room at the top when the header bar is hidden, so the first line
    /// clears the traffic lights instead of tucking under them.
    var topInset: CGFloat = 12
    @Binding var text: String
    @Binding var selectedRange: NSRange
    /// Set by global search to jump to a specific match. Consumed and reset
    /// to nil in `updateNSView` once applied, so it fires exactly once per
    /// selection rather than re-scrolling on every unrelated update.
    @Binding var scrollTarget: NSRange?
    /// The note being edited, so a switch is told apart from the same
    /// note's text changing.
    var noteID: UUID? = nil
    /// Where each note's caret and scroll were left this session.
    var viewStates: NoteViewStateStore? = nil
    var onSwipe: (SwipeDirection) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> SwipeScrollView {
        let scrollView = SwipeScrollView()
        scrollView.onSwipe = onSwipe
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.autohidesScrollers = true
        // With the header hidden, this scroll view's top edge sits flush with
        // the window's own top edge, under the transparent titlebar — exactly
        // the case AppKit's automatic content-inset exists for, so it adds its
        // own top inset to clear the traffic lights on top of the `topInset`
        // already passed in for that same purpose. Doubled, not missing: the
        // gap this produces is nearly 3x the intended one. `topInset` already
        // covers it by hand (12pt with the header showing, 38pt without), so
        // AppKit's own pass needs to stay out of it.
        scrollView.automaticallyAdjustsContentInsets = false

        let textView = ChecklistTextView()
        textView.installBackgroundLayoutManager()
        textView.delegate = context.coordinator

        // Plain text, and nothing that rewrites what you typed.
        textView.isRichText = false
        // `isRichText = false` doesn't remove the standard "Font ▸ Show
        // Fonts…" contextual-menu item on its own — that one's gated by
        // `usesFontPanel`, which defaults to true independent of rich-text
        // status. Left alone, it opens the system Font Panel and lets you
        // pick any per-selection font, which then vanishes on the very next
        // keystroke: every note-type feature here (headings, checklists,
        // highlights) repaints font/color attributes across the whole note
        // on every edit, so a manual pick was never going to survive one.
        // Rather than build real per-run rich text to make that panel
        // actually work — which would break the plain-text-is-the-file
        // model everywhere else — the honest fix is to stop offering
        // something that only pretends to work.
        textView.usesFontPanel = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false

        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 20, height: topInset)

        // Native in-note search. The Find menu items drive this through the
        // responder chain, giving real match highlighting and next/previous
        // rather than a hand-rolled search bar.
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true

        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true

        textView.lineHeightMultiple = lineHeightMultiple
        textView.baseFont = baseFont
        textView.letterSpacing = letterSpacing
        textView.listKeyword = listKeyword
        textView.codeKeyword = codeKeyword
        // The ink assignment repaints text and caret itself; the labelColor
        // above only covers the moment before it.
        textView.ink = ink
        textView.guide = guide
        textView.highlightsCurrentLine = highlightsCurrentLine
        textView.textStorage?.delegate = textView
        textView.enableImageDrops()
        textView.enableHeaderToggleButtons()
        textView.string = text
        textView.applyChecklistStyling()
        textView.recomputeMathResults()
        textView.recomputeLinkMatches()
        textView.applyLinkFolding()

        scrollView.documentView = textView

        // A rebuilt editor (display-mode change) reopens where the note was
        // left, or at its end the first time. The scroll waits a tick: the
        // scroll view has no size until SwiftUI lays it out.
        context.coordinator.noteID = noteID
        let state = noteID.flatMap { viewStates?[$0] }
        let length = (text as NSString).length
        let selection = state?.selection ?? NSRange(location: length, length: 0)
        textView.setSelectedRange(NSRange(
            location: min(selection.location, length),
            length: min(selection.length, length - min(selection.location, length))
        ))
        if noteID != nil, viewStates != nil {
            DispatchQueue.main.async { [weak textView] in
                textView?.restoreScroll(state?.scrollOrigin)
            }
        }
        return scrollView
    }

    /// The editor going away (display-mode change) is a switch away too.
    static func dismantleNSView(_ scrollView: SwipeScrollView, coordinator: Coordinator) {
        guard let id = coordinator.noteID, let states = coordinator.parent.viewStates,
              let textView = scrollView.documentView as? ChecklistTextView
        else { return }
        states[id] = textView.viewState
    }

    func updateNSView(_ scrollView: SwipeScrollView, context: Context) {
        context.coordinator.parent = self
        scrollView.onSwipe = onSwipe

        guard let textView = scrollView.documentView as? ChecklistTextView else { return }

        if textView.textContainerInset.height != topInset {
            textView.textContainerInset = NSSize(width: 20, height: topInset)
        }

        if textView.listKeyword != listKeyword {
            textView.listKeyword = listKeyword
        }
        if textView.codeKeyword != codeKeyword {
            textView.codeKeyword = codeKeyword
        }

        if textView.lineHeightMultiple != lineHeightMultiple {
            textView.lineHeightMultiple = lineHeightMultiple
            textView.applyChecklistStyling()
        }

        // Both fire their own restyle in didSet, so only touch them on a
        // real change.
        if textView.baseFont != baseFont {
            textView.baseFont = baseFont
        }
        if textView.letterSpacing != letterSpacing {
            textView.letterSpacing = letterSpacing
        }
        if textView.ink != ink {
            textView.ink = ink
        }
        if textView.guide != guide {
            textView.guide = guide
        }
        if textView.highlightsCurrentLine != highlightsCurrentLine {
            textView.highlightsCurrentLine = highlightsCurrentLine
        }

        Self.showNote(noteID, text: text, leaving: context.coordinator.noteID, in: textView, states: viewStates)
        context.coordinator.noteID = noteID

        // Runs after the note switch above, so a jump into a different note
        // lands against that note's already-current string rather than the
        // one it's replacing, and wins over the spot that note remembered.
        if let target = scrollTarget {
            Self.applyScrollTarget(target, in: textView)
            DispatchQueue.main.async { self.scrollTarget = nil }
        }
    }

    /// Selects a global-search match and brings it into view.
    static func applyScrollTarget(_ target: NSRange, in textView: ChecklistTextView) {
        let length = (textView.string as NSString).length
        guard target.location != NSNotFound, target.location <= length else { return }
        let safeRange = NSRange(
            location: target.location,
            length: min(target.length, length - target.location)
        )
        textView.scrollRangeToVisible(safeRange)
        textView.setSelectedRange(safeRange)
        textView.showFindIndicator(for: safeRange)
    }

    /// Puts note `id` in the text view. A switch from `previous` records
    /// where that note was left and restores where `id` was; the same note
    /// with new text only swaps the text. Without a store (or a note id),
    /// it is the plain text swap this always was.
    static func showNote(
        _ id: UUID?,
        text: String,
        leaving previous: UUID?,
        in textView: ChecklistTextView,
        states: NoteViewStateStore?
    ) {
        guard let id, let states else {
            if textView.string != text { textView.loadNoteText(text) }
            return
        }
        guard id != previous else {
            // Only touch the text view when the model genuinely diverged.
            // Assigning unconditionally would fight the user's typing and
            // reset undo on every keystroke.
            if textView.string != text { textView.loadNoteText(text) }
            return
        }
        if let previous {
            states[previous] = textView.viewState
        }
        textView.openNote(text, restoring: states[id])
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PlainTextEditor
        /// The note the text view is showing.
        var noteID: UUID?

        init(_ parent: PlainTextEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            parent.selectedRange = textView.selectedRange()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.selectedRange = textView.selectedRange()
        }
    }
}

extension NSEvent.ModifierFlags {
    /// Just the chord keys, for comparing an event against a shortcut.
    ///
    /// `.deviceIndependentFlagsMask` is not enough: it keeps `.capsLock`, so
    /// every exact-match shortcut failed with Caps Lock on, and it keeps
    /// `.numericPad` and `.function`, which AppKit sets on every arrow key,
    /// so an arrow chord could never match a real event (design review M5).
    var shortcutModifiers: NSEvent.ModifierFlags {
        intersection([.command, .option, .control, .shift])
    }
}
