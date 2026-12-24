import AppKit

/// Restyling after an edit: which lines, and what each one looks like.
extension ChecklistTextView: NSTextStorageDelegate {
    // MARK: - Styling

    func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        if editedMask.contains(.editedCharacters) { fenceCache = nil }
        guard !isStyling, editedMask.contains(.editedCharacters) else { return }
        let codeModeChanged = codeModeDidChange()
        applyListModeIfNeeded()
        // Which lines to restyle. A code-mode flip changes every line, so
        // that restyles everything. Otherwise: the lines the edit touched,
        // the first line when it is styled as a title, and any LATER line
        // whose math status flipped (a variable defined or removed here can
        // turn a later `2*3*4` from emphasis into math, and back). Nothing
        // looks upward, so earlier lines never need it. A fence is the same:
        // closing one turns the lines above into code, so those blocks are
        // added, and so are the lines a changed comment or string runs into.
        //
        // This used to restyle from the edit to the end of the note on every
        // keystroke. Rewriting attributes invalidates glyphs and layout, so
        // in a long note AppKit then regenerated everything below the caret:
        // most of what typing cost once the parsing itself was fast.
        let ns = textStorage.string as NSString
        mathCache = nil
        // Code notes have no math, so they don't pay for evaluating it.
        let newMath = isCodeMode ? [] : documentMath(parsedText)
        let blocks = fenceMap.blocks
        let fenceChange = Self.fenceChange(
            editedRange: editedRange, delta: delta, length: ns.length, from: lastFencedBlocks, to: blocks
        )
        lastFencedBlocks = blocks
        let target: NSRange?
        if codeModeChanged {
            target = nil
        } else {
            let lines = Self.restyleRange(
                in: ns,
                editedRange: editedRange,
                oldMathLines: lastMathLines,
                newMathLines: newMath.map { $0 != nil },
                includeFirstLine: stylesFirstLineAsTitle
            )
            target = [fenceChange.blocks, fenceChange.lines].compactMap { $0 }.reduce(lines, NSUnionRange)
        }
        lastMathLines = newMath.map { $0 != nil }
        applyChecklistStyling(in: target)
        recomputeMathResults(reusingCache: true)
        // A code-mode flip changes every line's treatment, so that rescans all.
        if codeModeChanged {
            recomputeLinkMatches()
        } else {
            // Links inside a block that opened or closed come or go with it.
            recomputeLinkMatches(
                editedRange: fenceChange.blocks.map { NSUnionRange($0, editedRange) } ?? editedRange,
                delta: delta
            )
        }
        // Deferred like `applyListModeIfNeeded`: folding forces glyph
        // generation, and the text storage is still inside its own
        // beginEditing/endEditing bracket here — AppKit raises
        // NSInternalInconsistencyException if glyph generation is forced
        // before that bracket closes. Only the restyled lines are refolded.
        DispatchQueue.main.async { [weak self] in self?.applyLinkFolding(in: target) }
        needsDisplay = true
    }

    /// The range to restyle after one edit: the lines the edit touched, plus
    /// (optionally) the first line, plus every later line whose math status
    /// differs between `oldMathLines` and `newMathLines`. Lines after the edit
    /// are compared from the end of the note, since their text is unchanged
    /// and only their position shifted. Pure, so tests can pin it down.
    static func restyleRange(
        in ns: NSString,
        editedRange: NSRange,
        oldMathLines: [Bool],
        newMathLines: [Bool],
        includeFirstLine: Bool
    ) -> NSRange {
        let length = ns.length
        let start = min(editedRange.location, length)
        let clampedEdit = NSRange(location: start, length: min(editedRange.length, length - start))
        var edited = ns.lineRange(for: clampedEdit)
        // An edit ending in a line break pushed what follows onto a line of
        // its own: Return in the middle of a heading leaves half of it below.
        let editEnd = NSMaxRange(clampedEdit)
        if clampedEdit.length > 0, editEnd < length, CodeFence.isLineBreak(ns.character(at: editEnd - 1)) {
            edited = NSUnionRange(edited, ns.lineRange(for: NSRange(location: editEnd, length: 0)))
        }
        var result = edited
        if includeFirstLine {
            result = NSUnionRange(result, ns.lineRange(for: NSRange(location: 0, length: 0)))
        }
        guard !oldMathLines.isEmpty else { return result }

        var lineRanges: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: length), options: [.byLines, .substringNotRequired]) { _, range, enclosing, _ in
            lineRanges.append(enclosing.length > 0 ? enclosing : range)
        }
        guard lineRanges.count == newMathLines.count else {
            // Line splitting disagreed with the math pass (shouldn't happen):
            // fall back to the old behaviour, edit to end.
            return NSUnionRange(result, NSRange(location: edited.location, length: length - edited.location))
        }
        let editedEnd = NSMaxRange(edited)
        var k = 1
        while k <= lineRanges.count, k <= oldMathLines.count {
            let line = lineRanges[lineRanges.count - k]
            if line.location < editedEnd { break }
            if oldMathLines[oldMathLines.count - k] != newMathLines[newMathLines.count - k] {
                result = NSUnionRange(result, line)
            }
            k += 1
        }
        return result
    }

    /// Restyles the lines touching `range`, or the whole note when nil.
    ///
    /// Attribute-only changes are safe to make from didProcessEditing, which is
    /// why this never adds or removes characters.
    func applyChecklistStyling(in range: NSRange? = nil) {
        guard let textStorage, !isStyling else { return }
        isStyling = true
        // One edit for the whole pass. Without the bracket every
        // setAttributes/addAttribute below was its own text-storage edit, and
        // each one ran AppKit's font-fixing pass (`fixFontAttributeInRange:`)
        // again; on a 3,000-line note that alone made a full restyle take
        // ~165 ms and a keystroke near the top several hundred (measured,
        // see antinote-research/jot-comparison/performance.md).
        textStorage.beginEditing()
        defer {
            textStorage.endEditing()
            isStyling = false
        }

        // Fenced code is blank in this copy, so everything below that reads
        // the text leaves it alone; `styleFences` is what paints it.
        let ns = parsedText
        let whole = NSRange(location: 0, length: ns.length)
        let target = ns.length == 0 ? whole : ns.lineRange(for: clamped(range ?? whole))
        // Font fallback (issue #19). Setting `.font` below puts every
        // character back on the note's font, including ones it has no glyph
        // for, like `⮑` in SF Mono. AppKit substitutes a font that has them
        // in its own fix-up pass, but during an edit that pass has already
        // run by the time this does (from `didProcessEditing`), so typed or
        // pasted symbols drew as empty boxes while the same note opened fine.
        // Re-run the substitution over what was just restyled, last, after
        // every font this pass sets (headings, emphasis, code).
        defer { textStorage.fixFontAttribute(in: target) }

        let isCode = isCodeMode
        var baseline: [NSAttributedString.Key: Any] = [
            .font: isCode ? codeFont : baseFont,
            .foregroundColor: ink.text,
            .paragraphStyle: paragraphStyle,
        ]
        // Kern 0 is the same as no kern, so it only goes on when asked for.
        if letterSpacing != 0 {
            baseline[.kern] = letterSpacing
        }
        textStorage.setAttributes(baseline, range: target)

        // A code block is plain monospaced text and nothing else: every parser
        // below this point stays out of it, and the marker positions glyph
        // generation folds against are emptied so no marker folds either. The
        // keyword line is painted the same pale way list mode paints its own.
        if isCode {
            if ns.length > 0 {
                let firstLine = ns.lineRange(for: NSRange(location: 0, length: 0))
                let marker = NSIntersectionRange(firstLine, target)
                if marker.length > 0 {
                    textStorage.addAttribute(.foregroundColor, value: ink.secondary, range: marker)
                }
            }
            highlightMarkers = []
            headingMarkers = []
            emphasisMarkers = []
            imageAtoms = []
            return
        }

        if Checklist.isListMode(ns as String, keyword: listKeyword), ns.length > 0 {
            let firstLine = ns.lineRange(for: NSRange(location: 0, length: 0))
            let marker = NSIntersectionRange(firstLine, target)
            if marker.length > 0 {
                textStorage.addAttribute(.foregroundColor, value: ink.secondary, range: marker)
            }
        }

        if stylesFirstLineAsTitle, ns.length > 0 {
            let firstLine = ns.lineRange(for: NSRange(location: 0, length: 0))
            let firstLineText = ns.substring(with: firstLine)
            // An explicit first-line heading beats the automatic title: it
            // sizes itself by its own level below, and piling the title
            // treatment on top would flatten the distinction the user just
            // wrote. The heading text still serves as the title everywhere
            // one is shown (see `Note.title`).
            if Heading.parse(firstLineText) == nil, !isInFence(NSRange(location: 0, length: 0)) {
                let titleRange = NSIntersectionRange(firstLine, target)
                if titleRange.length > 0 {
                    textStorage.addAttribute(
                        .font,
                        value: titleFont,
                        range: titleRange
                    )
                }
            }
        }

        styleFences(in: target, of: textStorage)

        // Over the whole note, like the heading markers below: glyph
        // generation asks about any character, not only the edited ones.
        imageAtoms = computeImageAtoms()

        ns.enumerateSubstrings(in: target, options: [.byLines]) { line, lineRange, _, _ in
            guard let line else { return }

            if let heading = Heading.parse(line) {
                let style = NSMutableParagraphStyle()
                style.lineHeightMultiple = CGFloat(self.lineHeightMultiple)
                // Room above a heading so it reads as its own section; the
                // very first line keeps its inset instead of pushing down.
                if lineRange.location > 0 {
                    // Shrinking gaps down to a floor: past level 4 the deeper
                    // levels sit close together on purpose, since a run of
                    // them is usually one dense subsection rather than four
                    // separate ones.
                    style.paragraphSpacingBefore = [CGFloat(18), 12, 8, 6, 6, 6][heading.level - 1]
                }
                let face = self.headingFont(heading)
                // Held to the height the regular face at this size gives
                // the line, for the same reason `holdLineHeight` holds a
                // bold word's line: Helvetica Neue and American Typewriter
                // draw Bold a point taller than Regular, so a `#### ` line,
                // which has no size lift, would push every line below it
                // down by that point on top of its own spacing.
                if face.font != face.regular {
                    let natural = Self.typesetLineHeight(of: face.regular, multiple: style.lineHeightMultiple)
                    let bolded = Self.typesetLineHeight(of: face.font, multiple: style.lineHeightMultiple)
                    if bolded > natural + 0.01 {
                        // TextKit adds the font's leading after clamping to
                        // the maximum, so the cap leaves room for it.
                        style.maximumLineHeight = natural - face.font.leading
                    }
                }
                var attributes: [NSAttributedString.Key: Any] = [.font: face.font, .paragraphStyle: style]
                if face.needsSyntheticStroke {
                    attributes[.strokeWidth] = NoteFont.syntheticBoldStrokeWidth
                }
                textStorage.addAttributes(attributes, range: lineRange)
                return
            }

            // Ordered-list markers are painted the way checkbox markers are —
            // visible in the file, styled on screen — but bold rather than
            // pale, since the number IS the content here and there is no
            // checked state to reserve the accent for.
            if let ordered = OrderedList.item(in: line) {
                let markerRange = NSRange(
                    location: lineRange.location + ordered.markerRange.location,
                    length: ordered.markerRange.length
                )
                // The same real Bold `**bold**` gets (see `NoteFont.bold(of:)`),
                // not the font manager's Semibold, and a stroke in Monaco.
                let bold = NoteFont.bold(of: self.baseFont)
                var attributes: [NSAttributedString.Key: Any] = [
                    .foregroundColor: self.ink.secondary,
                    .font: bold.font,
                ]
                if bold.needsSyntheticStroke {
                    attributes[.strokeWidth] = NoteFont.syntheticBoldStrokeWidth
                }
                textStorage.addAttributes(attributes, range: markerRange)
                self.styleImages(onLine: line, lineRange: lineRange, in: textStorage)
                self.holdLineHeight(of: ns.lineRange(for: lineRange), boldSpans: [markerRange], in: textStorage)
                return
            }

            self.styleImages(onLine: line, lineRange: lineRange, in: textStorage)

            guard let item = Checklist.item(in: line) else { return }

            let markerRange = NSRange(
                location: lineRange.location + item.markerRange.location,
                length: item.markerRange.length
            )
            textStorage.addAttribute(
                .foregroundColor,
                value: item.isChecked ? self.ink.accent : self.ink.secondary,
                range: markerRange
            )

            guard item.isChecked else { return }
            let bodyStart = markerRange.location + markerRange.length
            let bodyLength = lineRange.location + lineRange.length - bodyStart
            guard bodyLength > 0 else { return }

            // Struck through around any picture in the body, never across
            // it: the picture is dimmed instead (see `placedImage(for:)`),
            // and its hidden markdown keeps the clear it was painted.
            let body = NSRange(location: bodyStart, length: bodyLength)
            var pieces = [body]
            for atom in self.imageAtoms where NSIntersectionRange(atom.range, body).length > 0 {
                pieces = pieces.flatMap { piece -> [NSRange] in
                    let cut = NSIntersectionRange(piece, atom.range)
                    guard cut.length > 0 else { return [piece] }
                    return [
                        NSRange(location: piece.location, length: cut.location - piece.location),
                        NSRange(location: NSMaxRange(cut), length: NSMaxRange(piece) - NSMaxRange(cut)),
                    ].filter { $0.length > 0 }
                }
            }
            for piece in pieces {
                textStorage.addAttributes(
                    [
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        .strikethroughColor: self.ink.secondary,
                        .foregroundColor: self.ink.secondary,
                    ],
                    range: piece
                )
            }
        }

        // Highlights are found over the whole note, like headings just below,
        // but only the part of each span that falls inside `target` gets its
        // background repainted — the same "only the touched lines" discipline
        // the rest of this pass follows, since `setAttributes(baseline...)`
        // above already wiped whatever background used to be there.
        let highlights = Highlight.matches(in: ns)
        for highlight in highlights {
            let content = NSIntersectionRange(highlight.contentRange, target)
            guard content.length > 0 else { continue }
            textStorage.addAttribute(.backgroundColor, value: Highlight.backgroundColor, range: content)
        }
        highlightMarkers = highlights.flatMap { $0.markerRanges }

        // Emphasis runs after everything above it on purpose: it restyles the
        // font each run is already carrying rather than deriving one from
        // `baseFont`, so `## text with **bold**` keeps its heading size and
        // only gains the weight, and a bold word on the auto-title line stays
        // title-sized. Whatever painted that font has to have painted it first.
        let emphases = Emphasis.matches(in: ns, math: documentMath(ns))
        var boldLines: [NSRange] = []
        // Bold inside bold (`****word****`) is still just bold: a second pass
        // would step the weight up again. Spans come sorted by position, so
        // an outer one is always seen before anything nested in it. A bold
        // heading is not a span, so bold inside one still gains weight.
        var outerBold = NSRange(location: NSNotFound, length: 0)
        for emphasis in emphases {
            if emphasis.kind == .strong {
                if outerBold.location != NSNotFound,
                   NSIntersectionRange(emphasis.contentRange, outerBold) == emphasis.contentRange {
                    continue
                }
                outerBold = emphasis.contentRange
            }
            let content = NSIntersectionRange(emphasis.contentRange, target)
            guard content.length > 0 else { continue }
            if emphasis.kind == .strong {
                let line = ns.lineRange(for: content)
                if boldLines.last != line { boldLines.append(line) }
            }
            applyEmphasis(emphasis.kind, to: content, in: textStorage)
        }
        let boldSpans = emphases.filter { $0.kind == .strong }.map(\.contentRange)
        for line in boldLines {
            holdLineHeight(of: line, boldSpans: boldSpans, in: textStorage)
        }
        emphasisMarkers = emphases.flatMap { $0.markerRanges }

        // Fresh positions for the folding pass: glyph generation asks about
        // arbitrary characters and has to fold against where the markers sit
        // *now*, not where they sat before this edit.
        headingMarkers = Heading.markerRanges(in: ns)
    }

    /// Restyles one emphasis span's content in place.
    ///
    /// Enumerating the existing `.font` rather than starting from `baseFont`
    /// is what lets bold inside a heading stay heading-sized: the trait is
    /// added to whatever is already there. A run that somehow carries no font
    /// falls back to the body one rather than being skipped.
    private func applyEmphasis(_ kind: Emphasis.Kind, to range: NSRange, in textStorage: NSTextStorage) {
        let manager = NSFontManager.shared
        textStorage.enumerateAttribute(.font, in: range, options: []) { value, runRange, _ in
            let current = (value as? NSFont) ?? self.baseFont
            switch kind {
            case .strong:
                // See `NoteFont.bold(of:)` for why this is not the font
                // manager's own bold conversion.
                let bold = NoteFont.bold(of: current)
                textStorage.addAttribute(.font, value: bold.font, range: runRange)
                if bold.needsSyntheticStroke {
                    textStorage.addAttribute(.strokeWidth, value: NoteFont.syntheticBoldStrokeWidth, range: runRange)
                }
            case .emphasis:
                let italic = manager.convert(current, toHaveTrait: .italicFontMask)
                // Plenty of fixed-pitch faces have no italic cut, SF Mono among
                // them, and that is the default note font. `convert` hands back
                // the upright face unchanged in that case, which would fold the
                // asterisks away and put nothing at all in their place. Colour
                // carries the emphasis instead rather than losing it.
                if manager.traits(of: italic).contains(.italicFontMask) {
                    textStorage.addAttribute(.font, value: italic, range: runRange)
                } else {
                    textStorage.addAttribute(.foregroundColor, value: self.ink.accent, range: runRange)
                }
            case .code:
                // The same reasoning as `codeFont`: a note already set in a
                // fixed-pitch face keeps its own rather than being pushed onto
                // the system mono, and the wash carries the signal instead.
                let mono = current.isFixedPitch
                    ? current
                    : NSFont.monospacedSystemFont(ofSize: current.pointSize, weight: .regular)
                textStorage.addAttributes(
                    [.font: mono, .backgroundColor: Emphasis.codeBackgroundColor],
                    range: runRange
                )
            }
        }
    }

    /// Keeps a line holding bold text exactly as tall as it would be
    /// without it.
    ///
    /// A few families draw their Bold with taller vertical metrics than
    /// their Regular (Helvetica Neue and American Typewriter Bold are a point
    /// taller at 13pt), so a word turning bold would push every line below
    /// it down. Capping the paragraph's maximum line height at the natural
    /// height the line had before (each bold run measured as the face it was
    /// derived from) takes that jump away and leaves only the glyphs' own
    /// width change. Lines that already carry a fixed height (images) are
    /// left alone, and a line whose bold is no taller gets no cap at all.
    private static let lineHeightMeasure = NSLayoutManager()

    private func holdLineHeight(of line: NSRange, boldSpans: [NSRange], in textStorage: NSTextStorage) {
        let measure = Self.lineHeightMeasure
        var natural: CGFloat = 0
        var bolded: CGFloat = 0
        textStorage.enumerateAttribute(.font, in: line, options: []) { value, runRange, _ in
            let font = (value as? NSFont) ?? self.baseFont
            let height = measure.defaultLineHeight(for: font)
            bolded = max(bolded, height)
            let isBold = boldSpans.contains { NSIntersectionRange($0, runRange).length > 0 }
            // A bold run is measured as its family's non-bold face, standing
            // in for the font it carried before `applyEmphasis` ran.
            natural = max(natural, isBold ? measure.defaultLineHeight(for: self.unbolded(font)) : height)
        }
        guard bolded > natural + 0.01 else { return }
        let existing = (textStorage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle)
            ?? paragraphStyle
        guard existing.maximumLineHeight == 0 else { return }
        let style = (existing.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        let multiple = style.lineHeightMultiple > 0 ? style.lineHeightMultiple : 1
        style.maximumLineHeight = natural * multiple
        textStorage.addAttribute(.paragraphStyle, value: style, range: line)
    }

    /// How tall TextKit actually makes a one-line paragraph set in `font`.
    ///
    /// `defaultLineHeight(for:)` rounds its estimate differently from the
    /// typesetter: Helvetica Neue at 19pt reports 23 but lays out at 22.53,
    /// so a cap derived from it held nothing back. Measured once per face
    /// and multiple, since a styling pass can ask for every heading line.
    private static var typesetHeights: [String: CGFloat] = [:]

    static func typesetLineHeight(of font: NSFont, multiple: CGFloat) -> CGFloat {
        let key = "\(font.fontName) \(font.pointSize) \(multiple)"
        if let known = typesetHeights[key] { return known }
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = multiple
        let storage = NSTextStorage(string: "Hg", attributes: [.font: font, .paragraphStyle: style])
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 10_000, height: 10_000))
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        let height = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).height
        typesetHeights[key] = height
        return height
    }

    /// The same family and size at the weight a note's text would carry if
    /// it were not bold: regular for body text, or the heading weight.
    private func unbolded(_ font: NSFont) -> NSFont {
        NSFontManager.shared.convert(font, toNotHaveTrait: .boldFontMask)
    }

    /// A heading's face: `font` to draw it in, `regular` the same family at
    /// the same size without the weight (what its line height is held to),
    /// and whether the weight has to come from a stroke instead.
    struct HeadingFace {
        let font: NSFont
        let regular: NSFont
        let needsSyntheticStroke: Bool
    }

    /// Headings step up from the note's own font, so a typewriter note gets
    /// bold typewriter headings rather than a system-font intruder.
    ///
    /// Bold is `NoteFont.bold(of:)`, the same as `**bold**`: the font
    /// manager's bold trait lands on Semibold in SF Mono, New York and SF
    /// Rounded, and on nothing at all in Monaco.
    func headingFont(_ heading: Heading) -> HeadingFace {
        // Size carries the top of the hierarchy and weight carries the bottom.
        // Level 3 is the hinge: the last level that gets any lift, and the one
        // that trades bold away so it cannot be mistaken for a level 2. Below
        // it nothing grows, because a scratchpad cannot hold six distinct
        // sizes and a heading that renders smaller than body text looks broken.
        let lift: CGFloat = [6.0, 3.5, 1.5, 0.0, 0.0, 0.0][heading.level - 1]
        let manager = NSFontManager.shared
        let sized = manager.convert(baseFont, toSize: baseFont.pointSize + lift)
        guard heading.level != 3 else {
            return HeadingFace(font: sized, regular: sized, needsSyntheticStroke: false)
        }
        let bold = NoteFont.bold(of: sized)
        return HeadingFace(font: bold.font, regular: sized, needsSyntheticStroke: bold.needsSyntheticStroke)
    }
}
