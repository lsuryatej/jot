import AppKit

/// Checklist, highlight, bold and italic commands.
extension ChecklistTextView {
    // MARK: - Toggle

    @objc func toggleChecklist(_ sender: Any?) {
        // Markers mean nothing inside a code block, so the command that writes
        // them does nothing there rather than leaving inert `- [ ]` in the code.
        guard !isSelectionInCode else { return }
        let ns = string as NSString
        let selection = selectedRange()
        let lineRange = ns.length == 0
            ? NSRange(location: 0, length: 0)
            : ns.lineRange(for: selection)

        let block = ns.substring(with: lineRange)
        let updated = Checklist.toggled(block: block, skipping: fencedLines(in: lineRange))
        guard updated != block else { return }

        let delta = (updated as NSString).length - (block as NSString).length
        let newSelection = selection.length > 0
            ? NSRange(location: lineRange.location, length: (updated as NSString).length)
            : NSRange(location: selection.location + delta, length: 0)

        replace(range: lineRange, with: updated, selecting: newSelection)
    }

    /// Wraps the selection in `==...==`, or strips an existing pair back off
    /// a selection that already carries one. Phrase-sized rather than
    /// line-sized like `toggleChecklist`, since a highlight is usually a few
    /// words, not a whole line.
    ///
    /// With nothing selected, drops an empty `====` pair and lands the caret
    /// between the two marker pairs, ready to type straight into it.
    @objc func toggleHighlight(_ sender: Any?) {
        guard !isSelectionInCode else { return }
        let selection = selectedRange()
        let ns = string as NSString

        // "Already highlighted" is decided by whether the selection sits
        // inside a real, parsed highlight — not by whether the selected
        // *text itself* looks like `==...==`. A fresh wrap below deliberately
        // leaves the selection over just the content, markers excluded, so
        // a second toggle (a real second click, using whatever selection
        // the first one left behind) would never see the markers in a plain
        // string comparison and would just wrap again, nesting deeper each
        // time — this bug, caught in real use. Matching against the whole
        // note's actual highlight spans instead handles that shape (and a
        // bare caret sitting anywhere inside one, no selection needed) the
        // same way.
        if let existing = Highlight.matches(in: parsedText).first(where: {
            selection.location >= $0.range.location && NSMaxRange(selection) <= NSMaxRange($0.range)
        }) {
            let content = ns.substring(with: existing.contentRange)
            replace(
                range: existing.range,
                with: content,
                selecting: NSRange(location: existing.range.location, length: (content as NSString).length)
            )
        } else if selection.length == 0 {
            replace(range: selection, with: "====", selecting: NSRange(location: selection.location + 2, length: 0))
        } else {
            // Not every selection can be expressed as a highlight.
            // `Highlight.matches` only accepts a span that stays on one line
            // and holds no `=` of its own, so wrapping `total = 40`, a
            // selection crossing a newline, or one covering two adjacent
            // highlights whole emits markers the parser cannot read back:
            // they stay on screen as literal `==`, the next toggle finds no
            // span to unwrap, and every further click nests another pair.
            // Rather than duplicating the parser's rules here, build the
            // replacement, parse the text it would produce, and only commit
            // when a real highlight lands over exactly the selected content.
            //
            // A refused wrap changes nothing at all — text and selection are
            // both left as they were. The alternative, quietly narrowing the
            // selection to its first line or dropping its `=` characters,
            // would highlight something other than what was selected, which
            // is a worse surprise than the button doing nothing on input the
            // syntax has no way to represent.
            let selected = ns.substring(with: selection)
            let wrapped = ns.replacingCharacters(in: selection, with: "==\(selected)==") as NSString
            let contentRange = NSRange(location: selection.location + 2, length: (selected as NSString).length)
            guard Highlight.matches(in: wrapped).contains(where: { $0.contentRange == contentRange }) else { return }

            replace(range: selection, with: "==\(selected)==", selecting: contentRange)
        }

        // `replace` inserts brand-new `==` characters into text the layout
        // manager has already generated glyphs for — unlike a fresh keystroke
        // building glyphs incrementally, this is a bulk mid-document edit.
        // `didProcessEditing` already ran by the time `replace` returns (it
        // fires synchronously off `didChangeText()`), but the fold-forcing
        // half of that — `applyLinkFolding`'s whole-document glyph
        // invalidation — is deferred there by one run-loop tick, since it
        // can't run from inside NSTextStorage's own edit bracket. Called
        // from here, outside any bracket, it can run immediately instead of
        // trusting that deferred tick, closing whatever gap was letting
        // `==markers==` show up unfolded for a moment (or longer) after a
        // toolbar/menu-triggered toggle.
        applyLinkFolding()
    }

    // MARK: - Bold / italic

    /// Cmd+B. See `Emphasis.toggle` for exactly what it does to the text.
    @objc func toggleBold(_ sender: Any?) {
        toggleEmphasis(.strong, actionName: "Bold")
    }

    /// Cmd+I. See `Emphasis.toggle` for exactly what it does to the text.
    @objc func toggleItalic(_ sender: Any?) {
        toggleEmphasis(.emphasis, actionName: "Italic")
    }

    private func toggleEmphasis(_ kind: Emphasis.Kind, actionName: String) {
        // Asterisks are literal inside a code block, same as `==`.
        guard !isCodeMode,
              let edit = Emphasis.toggle(kind, in: string as NSString, selection: selectedRange())
        else { return }
        // One `replace` is one replaceCharacters, so one undo step. Breaking
        // coalescing first keeps it from merging into the typing before it,
        // so Cmd+Z takes back the markers and nothing else.
        breakUndoCoalescing()
        replace(range: edit.range, with: edit.replacement, selecting: edit.selection)
        undoManager?.setActionName(actionName)
        // Same reason as the end of `toggleHighlight`: fold the new markers
        // now rather than one run-loop tick later. Only the edited line,
        // since that is the only place markers appeared or went.
        let edited = NSRange(location: edit.range.location, length: (edit.replacement as NSString).length)
        applyLinkFolding(in: (string as NSString).lineRange(for: edited))
    }
}
