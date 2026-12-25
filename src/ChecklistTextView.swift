import AppKit

/// Text view with checklist behaviour.
///
/// The text stays plain markdown on disk. Everything here is presentation and
/// interaction: the file never holds anything you could not read in `cat`.
///
/// This file holds what has to live in the class itself: stored state, and
/// loading a note. Everything it does is in the `Editor*.swift` extensions.
final class ChecklistTextView: NSTextView {
    /// Asked first when Escape reaches the text view. Returning true means it
    /// was used (Collect Clipboard stopping), so the panel stays open instead
    /// of Escape's usual job of dismissing it. Set by AppDelegate.
    static var escapeInterceptor: (() -> Bool)?

    /// Told about every pasteboard write the editor makes (copy, cut, drag,
    /// the whole-code-block copy), so Collect Clipboard can tell Jot's own
    /// copies from ones made elsewhere by changeCount, exactly, rather than
    /// by guessing from which app is frontmost. Set by AppDelegate.
    static var didWritePasteboard: ((NSPasteboard) -> Void)?

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let wrote = super.writeSelection(to: pboard, types: types)
        if wrote { Self.didWritePasteboard?(pboard) }
        return wrote
    }

    override func cancelOperation(_ sender: Any?) {
        if Self.escapeInterceptor?() == true { return }
        // Not `super`: NSTextView doesn't implement `cancelOperation:`, it
        // only gets here because NSResponder declares it, so calling up
        // throws "unrecognized selector" (caught by ./test-ui.sh). Handing it
        // to the next responder is what AppKit would have done had this
        // override not existed, so the panel still closes on Escape.
        _ = nextResponder?.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: sender)
    }

    /// Guards the styling pass against re-entering itself through the text
    /// storage delegate.
    var isStyling = false

    /// The note a Screen Edge card shows, so commands from this editor (Delete
    /// Note, the context menu) act on that card rather than on whichever note
    /// happens to be current. Nil in the single-note editor, which always
    /// shows the current note.
    var noteID: UUID?

    var lineHeightMultiple: Double = 1.0 {
        didSet { defaultParagraphStyle = paragraphStyle }
    }

    /// Extra tracking between characters, in points. Applied by the styling
    /// pass like every other visual property, so the file never holds it.
    var letterSpacing: Double = 0 {
        didSet {
            guard letterSpacing != oldValue else { return }
            applyChecklistStyling()
        }
    }

    /// A bare keyword on the first line puts the note in checklist mode.
    var listKeyword: String = "list"

    /// A bare keyword on the first line turns the note into a code block.
    var codeKeyword: String = CodeBlock.defaultKeyword {
        didSet {
            guard codeKeyword != oldValue else { return }
            fenceCache = nil
            applyChecklistStyling()
        }
    }

    /// The palette text is painted with, derived from the chosen surface.
    var ink: InkTheme = .system {
        didSet {
            guard ink != oldValue else { return }
            codeColors = CodeInk.colors(for: ink)
            textColor = ink.text
            insertionPointColor = ink.text
            applyChecklistStyling()
        }
    }

    /// Writing guides drawn under the glyphs.
    var guide: PaperGuide = .none {
        didSet {
            guard guide != oldValue else { return }
            needsDisplay = true
        }
    }

    /// A faint band behind the line the caret is on (Settings, "Highlight
    /// current line"). See the "Current line highlight" extension.
    var highlightsCurrentLine = false {
        didSet {
            guard highlightsCurrentLine != oldValue else { return }
            refreshCurrentLineHighlight()
        }
    }

    /// The band as last drawn and invalidated, in view coordinates; nil when
    /// none is showing.
    var displayedCurrentLineRect: NSRect?

    /// What the last refresh invalidated, so a test can see a caret move
    /// repaint exactly the two bands and nothing else.
    var lastCurrentLineInvalidation: [NSRect] = []

    /// Stands in for "is first responder" in the headless tests, which have
    /// no window. Always nil in the app.
    var currentLineFocusOverride: Bool?

    /// Whether the note was in list mode at the last edit, so the switch can be
    /// noticed and the existing body converted once.
    var wasListMode = false

    /// Whether the note was a code block at the last edit. Mirrors
    /// `wasListMode`, and exists for the same reason: typing or deleting the
    /// keyword changes how every *other* line is drawn, which a restyle
    /// limited to the edited line would not pick up.
    var wasCodeMode = false

    /// The fenced code blocks in the current text; nil after an edit until
    /// something asks. See `fenceMap`.
    var fenceCache: FenceMap?

    /// The fenced blocks as of the last edit, so the next one can tell which
    /// of them it opened, closed or changed the colours of.
    var lastFencedBlocks: [FencedBlock] = []

    /// What code between fences is coloured with on the current paper.
    lazy var codeColors: [CodeHighlighter.Kind: NSColor] = CodeInk.colors(for: ink)

    /// Renders the first line larger and bolder, so a note reads as a titled
    /// card without the title being a separate field. The text stays plain.
    var stylesFirstLineAsTitle = false

    /// The authoritative body font.
    ///
    /// Never read this back from `NSTextView.font`: that property reports the
    /// font of the *first character*, which the title styling has already made
    /// bold and a point larger. Deriving the base font from it fed the styling
    /// pass its own output, so every restyle promoted the whole note another
    /// point — the text grew a little each time an item was toggled.
    var baseFont: NSFont = .monospacedSystemFont(ofSize: 13, weight: .regular) {
        didSet {
            font = baseFont
            applyChecklistStyling()
        }
    }

    /// A point larger than the body and a real bold of the note's own font,
    /// resolved the way headings resolve theirs (`NoteFont.bold(of:)`), so an
    /// SF Pro or New York note gets an SF Pro or New York title rather than
    /// a monospaced one. A family with no heavier cut (Monaco) keeps its
    /// regular face here, a point larger.
    var titleFont: NSFont {
        let sized = NSFontManager.shared.convert(baseFont, toSize: baseFont.pointSize + 1)
        return NoteFont.bold(of: sized).font
    }

    /// Reports the height the content needs, for cards that size to their note.
    var onHeightChange: ((CGFloat) -> Void)?

    /// Without an enclosing scroll view the text container never learns how
    /// wide it is, so lines run past the card and get clipped instead of
    /// wrapping — and the measured height comes back short to match.
    override func layout() {
        super.layout()
        guard onHeightChange != nil, let textContainer else { return }
        let width = bounds.width - textContainerInset.width * 2
        if abs(textContainer.size.width - width) > 0.5 {
            textContainer.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        }
        reportHeight()
    }

    /// Measured through TextKit 1. Touching `layoutManager` opts this view out
    /// of TextKit 2, which is a fair trade for a reliable content height —
    /// nothing here depends on TextKit 2 behaviour.
    func reportHeight() {
        guard let onHeightChange, let layoutManager, let textContainer else { return }
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer).height
        let height = max(18, used + textContainerInset.height * 2)
        if abs(height - lastReportedHeight) > 0.5 {
            lastReportedHeight = height
            DispatchQueue.main.async { onHeightChange(height) }
        }
    }

    private var lastReportedHeight: CGFloat = -1

    var paragraphStyle: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = CGFloat(lineHeightMultiple)
        return style
    }

    // MARK: - Editing helpers

    /// Routes every mutation through the undo-aware path, so Cmd+Z still walks
    /// back through checklist edits.
    func replace(range: NSRange, with replacement: String, selecting selection: NSRange?) {
        guard shouldChangeText(in: range, replacementString: replacement) else { return }
        textStorage?.replaceCharacters(in: range, with: replacement)
        didChangeText()
        if let selection {
            setSelectedRange(clamped(selection))
        }
    }

    func clamped(_ range: NSRange) -> NSRange {
        let length = (string as NSString).length
        let location = min(max(0, range.location), length)
        return NSRange(location: location, length: min(range.length, length - location))
    }

    /// The line under `location`, without its trailing newline.
    func contentRange(forLineAt location: Int) -> NSRange {
        let ns = string as NSString
        guard ns.length > 0 else { return NSRange(location: 0, length: 0) }
        let full = ns.lineRange(for: NSRange(location: min(location, ns.length - 1), length: 0))
        let hasNewline = full.length > 0 && ns.substring(with: full).hasSuffix("\n")
        return NSRange(location: full.location, length: full.length - (hasNewline ? 1 : 0))
    }

    /// Whether this view is already observing the header buttons' toggle
    /// notifications, so `enableHeaderToggleButtons()` can be called
    /// idempotently from every construction site — matching the same
    /// lazy-and-idempotent shape `recomputeLinkMatches()` already uses for
    /// `layoutManager.delegate`.
    private var isObservingHeaderToggleButtons = false

    /// Lets the header's Checklist/Highlight buttons act on this view
    /// directly via notification instead of `NSApp.sendAction(_:to: nil,
    /// from: nil)`. Called only from the single-note editor
    /// (`PlainTextEditor.makeNSView`) — Screen Edge mode's cards have no
    /// such buttons, so there's nothing for them to observe.
    func enableHeaderToggleButtons() {
        guard !isObservingHeaderToggleButtons else { return }
        isObservingHeaderToggleButtons = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(toggleChecklist(_:)),
            name: .jotRequestToggleChecklistFromHeader, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(toggleHighlight(_:)),
            name: .jotRequestToggleHighlightFromHeader, object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// Called where a list move is refused. A seam so tests can count beeps.
    var beep: () -> Void = { NSSound.beep() }

    var showsMarkerCursor = false

    /// Where the insertion line is drawn while an item is dragged.
    var listDropIndicator: NSRect? {
        didSet {
            guard listDropIndicator != oldValue else { return }
            if let oldValue { setNeedsDisplay(oldValue.insetBy(dx: -2, dy: -2)) }
            if let listDropIndicator { setNeedsDisplay(listDropIndicator.insetBy(dx: -2, dy: -2)) }
        }
    }

    /// Width being previewed during a resize drag, so the text is rewritten
    /// once on mouse-up rather than on every frame of the drag.
    var resizingRange: NSRange?
    var previewWidth: CGFloat?

    var tintedImageRects: [NSRect] = []
    /// The band colour set aside while an image-only selection hides it.
    var hiddenSelectionBackground: NSColor?

    /// Pictures already read from disk, by absolute path. Attachments are
    /// written once under a fresh UUID and never rewritten, so a hit never
    /// goes stale; a miss (a broken path) is not cached, so a file that turns
    /// up later is picked up. Every styling pass and every selection change
    /// asks for the note's images, and reading them each time was a disk
    /// read per image per keystroke.
    var imageCache: [String: NSImage] = [:]

    /// Set while `mouseDown` is tracking a click, so a caret landing inside a
    /// reference is placed by where the pointer is, not by which way it came.
    var isTrackingClick = false

    /// Set while one of the delete commands below runs. A change it proposes
    /// that cuts into a loaded image is refused and widened into this, then
    /// made once the command returns, so it is still one edit and one undo.
    var isInterceptingDeletion = false
    var widenedDeletion: NSRange?

    /// The image the last Backspace selected from the line below it, while
    /// it is still the selection. A second Backspace then deletes the
    /// image's whole line.
    var imageSelectedByBackspace: NSRange?

    var showsResizeCursor = false

    /// One result per line that evaluated, recomputed whenever the text
    /// changes. Evaluated top to bottom in one pass so later lines see
    /// earlier variables — the whole reason this recomputes on every
    /// keystroke rather than tracking a dependency graph.
    /// `isHint` marks a line that produced no number but has a reason worth
    /// saying, currently only a mixed-currency sum with no usable rate. It is
    /// drawn muted rather than in the accent colour, and it is clickable.
    var mathResults: [(lineRange: NSRange, text: String, isHint: Bool)] = []

    /// Start of the line whose result was just copied, while "Copied" shows
    /// in its place, and what ends that. See `copyMathResult`.
    var copiedMathLine: Int?
    var copiedMathReset: DispatchWorkItem?

    /// Speaks the caret line's result to VoiceOver when it changes, since the
    /// results are only ever drawn. See EditorAccessibility.swift.
    let mathSpeech = MathResultSpeech()

    /// The note's math, evaluated once per text. Styling (for emphasis) and
    /// the margin both need it on every keystroke; they used to compute it
    /// separately. Keyed by the text alone, so when the answers also depend
    /// on the time `mathClock` is what drops it.
    var mathCache: (text: String, results: [MathExpression.LineResult?])?
    var mathClock = MathClock()

    /// Recomputed alongside math, on every keystroke — the note's text is
    /// small enough that scanning it fresh each time is simpler than tracking
    /// which lines changed, matching `recomputeMathResults`.
    var linkMatches: [LinkMatch] = []

    /// Set by a plain click on a collapsed link: while it is set, whichever
    /// shrunk link the selection touches is drawn in full so it can be
    /// edited. Cleared the moment the selection leaves every link, which
    /// folds it back. Tied to the selection rather than to the URL's text
    /// (the old Cmd+click model keyed a set by the URL string), because
    /// editing the URL changes that string, and a link that folded itself
    /// away on the first keystroke inside it could not be edited at all.
    /// Session-only presentation state, never written to disk.
    var revealsLinkAtSelection = false

    /// Where Cmd+click sends a link. NSWorkspace in the app; a spy in tests,
    /// so a test run never launches a browser.
    var linkOpener: (URL) -> Void = { NSWorkspace.shared.open($0) }

    var showsLinkCursor = false
    var linkCursorTrackingArea: NSTrackingArea?

    /// Which lines were math after the last edit, so the next edit can tell
    /// which later lines changed status. Empty until the first edit, which
    /// then compares against nothing and restyles only what it touched;
    /// every other entry point (`setText`, a note switch) restyles in full.
    var lastMathLines: [Bool] = []

    /// Where the current note's heading markers are, in string coordinates.
    /// Recomputed by every styling pass; read by glyph generation.
    var headingMarkers: [NSRange] = []

    /// Where the current note's `==...==` highlight markers are, in string
    /// coordinates. Recomputed by every styling pass; read by glyph
    /// generation, same as `headingMarkers`.
    var highlightMarkers: [NSRange] = []

    /// Where the current note's `**`, `*` and `` ` `` markers are, in string
    /// coordinates. Recomputed by every styling pass; read by glyph
    /// generation, same as `headingMarkers`.
    var emphasisMarkers: [NSRange] = []

    var imageAtoms: [ImageAtom] = []

    override func setSelectedRanges(
        _ ranges: [NSValue],
        affinity: NSSelectionAffinity,
        stillSelecting: Bool
    ) {
        if let pending = imageSelectedByBackspace, ranges.first?.rangeValue != pending {
            imageSelectedByBackspace = nil
        }
        let before = expandedLinkRanges
        // Snapped before AppKit sees them, so a caret inside a hidden image
        // reference is never drawn, not even for one frame.
        let previous = selectedRange()
        let ranges = ranges.map { value -> NSValue in
            let proposed = value.rangeValue
            let snapped = atomicSelection(proposed, previous: previous, fromClick: isTrackingClick)
            return snapped == proposed ? value : NSValue(range: snapped)
        }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        refreshCurrentLineHighlight()
        if !imageAtoms.isEmpty || !tintedImageRects.isEmpty || hiddenSelectionBackground != nil {
            refreshImageSelection()
        }
        guard revealsLinkAtSelection else { return }
        if !linkMatches.contains(where: { selectionTouches($0.range) }) {
            revealsLinkAtSelection = false
        }
        let after = expandedLinkRanges
        guard after != before else { return }
        // Only the links that opened or folded are re-laid out, and at once:
        // no animation, nothing else in the note moves.
        let changed = (before + after).reduce(nil as NSRange?) { union, range in
            union.map { NSUnionRange($0, range) } ?? range
        }
        // Refolding forces glyph generation, which AppKit refuses while the
        // text storage is mid-edit (a selection change can arrive from inside
        // one); defer in that case only, same as `didProcessEditing` does.
        if textStorage?.editedMask.isEmpty ?? true {
            applyLinkFolding(in: changed)
        } else {
            DispatchQueue.main.async { [weak self] in self?.applyLinkFolding(in: changed) }
        }
    }

    /// Swaps the document for a different note's text and restyles it.
    ///
    /// This is the body of the note-switch branch in
    /// `PlainTextEditor.updateNSView`, kept on the view so the sequence has one
    /// home and can be driven directly by a test. Callers are responsible for
    /// only reaching it on a genuine divergence between the model and the view.
    /// The same note's text changed underneath the view: the caret keeps
    /// its offset, clamped. A switch to another note goes through
    /// `openNote(_:restoring:)` instead.
    func loadNoteText(_ text: String) {
        let caret = selectedRange().location
        replaceDocument(with: text)
        let length = (text as NSString).length
        setSelectedRange(NSRange(location: min(caret, length), length: 0))
        restyleDocument()
    }

    /// Where this note was left: its selection and how far it was scrolled.
    var viewState: NoteViewState {
        NoteViewState(
            selection: selectedRange(),
            scrollOrigin: enclosingScrollView?.contentView.bounds.origin ?? .zero
        )
    }

    /// Shows another note, with the selection and scroll it was left with
    /// this session, or, opened for the first time, the caret at its end and
    /// scrolled into view (design review H7). Laid out and scrolled here,
    /// synchronously, so the first display already shows the right place:
    /// no frame at the old offset, no visible jump.
    func openNote(_ text: String, restoring state: NoteViewState?) {
        replaceDocument(with: text)
        let length = (text as NSString).length
        let selection = state.map { clamped($0.selection) } ?? NSRange(location: length, length: 0)
        setSelectedRange(selection)
        restyleDocument()
        restoreScroll(state?.scrollOrigin)
    }

    /// Scrolls to `origin`, clamped to the document, or with none, to the
    /// top and then just far enough to show the selection.
    func restoreScroll(_ origin: CGPoint?) {
        guard let scrollView = enclosingScrollView else { return }
        if let layoutManager, let textContainer {
            layoutManager.ensureLayout(for: textContainer)
        }
        sizeToFit()
        // Everything below measures from the text view starting at 0. Attached
        // to a scroll view that has no size yet, it can be pushed up by about
        // its first note's height, and every note then opens that far past
        // its own start (#12).
        if frame.minY != 0 { setFrameOrigin(NSPoint(x: frame.minX, y: 0)) }
        let clip = scrollView.contentView
        let top = -clip.contentInsets.top
        let bottom = max(top, frame.height - clip.bounds.height + clip.contentInsets.bottom)
        let y = min(max(origin?.y ?? top, top), bottom)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(clip)
        if origin == nil {
            scrollRangeToVisible(selectedRange())
        }
    }

    private func restyleDocument() {
        applyChecklistStyling()
        recomputeLinkMatches()
        applyLinkFolding()
    }

    private func replaceDocument(with text: String) {
        // Another note's results are a starting point, not a change to speak.
        mathSpeech.rebase()
        string = text
        // The stack that was just built up belongs to the note being left. Its
        // actions are recorded against that note's ranges, and the text view
        // has no idea the document underneath it changed, so the next Cmd+Z
        // would replay the previous note's edit into this one: characters
        // vanish from a note nobody touched, or the recorded offset lands past
        // the end of a shorter note and the text storage raises
        // NSRangeException. Either way `scheduleSave` writes the damage to
        // notes.json 0.6s later. Undo history belongs to a note, and this is
        // where a note ends, so the stack goes with it.
        undoManager?.removeAllActions()
    }

    /// Swaps in the layout manager that draws backgrounds at text height.
    ///
    /// Call this on a freshly constructed view and nowhere else. Replacing a
    /// layout manager that has already laid text out leaves the new one's idea
    /// of the string stale, and the typesetter walks off the end of it the next
    /// time anything asks for a glyph. An empty view has nothing to go stale.
    ///
    /// It is a separate call rather than initializer work because overriding a
    /// designated initializer would take the plain `ChecklistTextView()` every
    /// other call site relies on down with it, the same trap documented on
    /// `recomputeLinkMatches`.
    func installBackgroundLayoutManager() {
        guard let textContainer, textStorage?.length ?? 0 == 0 else { return }
        let manager = TextHeightBackgroundLayoutManager()
        // Lay out only what's needed, as TextEdit does for large documents.
        // With contiguous layout every keystroke invalidated, and AppKit then
        // re-laid out, everything from the edit to the end of the note; in a
        // 3,000-line note that background layout was most of the CPU spent
        // typing near the top.
        manager.allowsNonContiguousLayout = true
        textContainer.replaceLayoutManager(manager)
    }
}
