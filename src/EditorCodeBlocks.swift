import AppKit

/// The whole-note `code` keyword, as the editor acts on it. Code between
/// fences is in EditorFences.swift.
extension ChecklistTextView {
    var isCodeMode: Bool {
        CodeBlock.isCodeMode(string, keyword: codeKeyword)
    }

    /// The face a code block is drawn in.
    ///
    /// Code mode overrides the font *name* that per-note and theme-note
    /// typography resolved to, but keeps the size those settled on. The point
    /// of the keyword is monospaced rendering, so a proportional per-note
    /// font would defeat it, while the size is a legibility choice that has
    /// nothing to do with the note being code. A base font that is already
    /// fixed-pitch is left exactly as it is, so a user who picked Menlo (or a
    /// theme note that did) keeps their own monospaced face rather than being
    /// pushed onto the system one.
    var codeFont: NSFont {
        baseFont.isFixedPitch
            ? baseFont
            : .monospacedSystemFont(ofSize: baseFont.pointSize, weight: .regular)
    }

    // MARK: - Code blocks

    /// Whether this edit flipped code mode on or off.
    func codeModeDidChange() -> Bool {
        let now = isCodeMode
        defer { wasCodeMode = now }
        return now != wasCodeMode
    }

    /// Copies the whole code block when there is nothing selected and the
    /// caret sits inside one, and reports whether it did. False means the
    /// ordinary copy should run: either this is not a code note, or there is a
    /// selection, which is an explicit request for exactly that text.
    ///
    /// Takes the pasteboard so a test can hand it a private one instead of
    /// clobbering whatever the user has on the general clipboard.
    @discardableResult
    func copyWholeCodeBlock(to pasteboard: NSPasteboard = .general) -> Bool {
        guard selectedRange().length == 0,
              let body = CodeBlock.body(of: string, keyword: codeKeyword)
        else { return false }
        pasteboard.clearContents()
        pasteboard.setString(body, forType: .string)
        Self.didWritePasteboard?(pasteboard)
        return true
    }

    /// Overridden rather than handled only in `performKeyEquivalent`, so the
    /// Edit menu's own Copy item behaves the same way the shortcut does.
    override func copy(_ sender: Any?) {
        if copyWholeCodeBlock() { return }
        super.copy(sender)
    }
}
