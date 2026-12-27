import AppKit

/// One fenced block, with what its highlighting needs to know per line.
struct FencedBlock: Equatable {
    let fence: CodeFence
    /// The lines between the markers, without their line breaks.
    let lines: [NSRange]
    /// What is still open where each of those lines starts.
    let states: [CodeHighlighter.State]
}

/// The fenced code in one version of a note's text.
struct FenceMap {
    let blocks: [FencedBlock]
    /// The note with that code blanked out, at the same length.
    let parsed: NSString
}

/// Code between fences: which lines it is, and how it is painted.
extension ChecklistTextView {
    /// Worked out once per edit. Without this view as the storage's delegate
    /// (a bare view in a test) nothing says when the text changed, so it is
    /// worked out every time.
    var fenceMap: FenceMap {
        if let fenceCache, textStorage?.delegate === self, fenceCache.parsed.length == textStorage?.length {
            return fenceCache
        }
        let ns = (textStorage?.string ?? "") as NSString
        // The whole-note keyword already makes everything code.
        let fences = isCodeMode ? [] : CodeFence.fences(in: ns)
        let map = FenceMap(
            blocks: fences.map { Self.fencedBlock($0, in: ns) },
            parsed: CodeFence.masked(ns, fences: fences)
        )
        fenceCache = map
        return map
    }

    /// The note as every other parser should read it: fenced code is spaces,
    /// and every range is still right in the real text.
    var parsedText: NSString { fenceMap.parsed }

    /// Whether all of `range` is in one fenced block, its marker lines
    /// included.
    func isInFence(_ range: NSRange) -> Bool {
        fenceMap.blocks.contains { $0.fence.touches(range.location) && $0.fence.touches(NSMaxRange(range)) }
    }

    /// Whether the commands that write markers have nothing to do here.
    var isSelectionInCode: Bool { isCodeMode || isInFence(selectedRange()) }

    /// Which lines of `lineRange` (whole lines) are fenced, counted from its
    /// first.
    func fencedLines(in lineRange: NSRange) -> Set<Int> {
        let fences = fenceMap.blocks.map(\.fence).filter { NSIntersectionRange($0.range, lineRange).length > 0 }
        guard !fences.isEmpty else { return [] }
        var result = Set<Int>()
        var start = lineRange.location
        for (index, line) in (string as NSString).substring(with: lineRange).components(separatedBy: "\n").enumerated() {
            if fences.contains(where: { $0.touches(start) }) { result.insert(index) }
            start += line.utf16.count + 1
        }
        return result
    }

    private static func fencedBlock(_ fence: CodeFence, in ns: NSString) -> FencedBlock {
        let language = CodeHighlighter.language(named: fence.language)
        var lines: [NSRange] = []
        var states: [CodeHighlighter.State] = []
        var state = CodeHighlighter.State.code
        withCharacters(of: ns, in: fence.contentRange) { units in
            var start = 0
            while start < units.count {
                var end = start
                while end < units.count, !CodeFence.isLineBreak(units[end]) { end += 1 }
                lines.append(NSRange(location: fence.contentRange.location + start, length: end - start))
                states.append(state)
                if let language {
                    state = CodeHighlighter.scan(units, from: start, to: end, language: language, state: state)
                }
                start = end + 1
            }
        }
        return FencedBlock(fence: fence, lines: lines, states: states)
    }

    private static func withCharacters(of ns: NSString, in range: NSRange, _ body: (UnsafeBufferPointer<unichar>) -> Void) {
        var units = [unichar](repeating: 0, count: range.length)
        ns.getCharacters(&units, range: range)
        units.withUnsafeBufferPointer(body)
    }

    // MARK: - What an edit changed

    /// What to repaint besides the edited lines, in the new text.
    struct FenceChange: Equatable {
        /// Blocks that appeared, went, or changed language. Everything in them
        /// is read differently now, links included.
        var blocks: NSRange?
        /// Lines below the edit, in a block that is otherwise the same, that
        /// now start inside a comment or string and did not, or the reverse.
        var lines: NSRange?
    }

    /// Compares the blocks before and after one edit. `editedRange` and
    /// `length` are the new text's, `delta` the change in length. Pure, so
    /// tests can pin down how little is repainted.
    static func fenceChange(
        editedRange: NSRange, delta: Int, length: Int, from old: [FencedBlock], to new: [FencedBlock]
    ) -> FenceChange {
        guard !old.isEmpty || !new.isEmpty else { return FenceChange() }
        let editEnd = NSMaxRange(editedRange)
        let oldEditEnd = editEnd - delta
        /// Where the old text's `range` is now. An end inside the replaced
        /// text goes to that side of what replaced it.
        func moved(_ range: NSRange) -> NSRange {
            let start = range.location, end = NSMaxRange(range)
            let newStart = start <= editedRange.location ? start : start >= oldEditEnd ? start + delta : editedRange.location
            let newEnd = end >= oldEditEnd ? end + delta : end <= editedRange.location ? end : editEnd
            let low = min(max(0, newStart), length)
            return NSRange(location: low, length: min(max(low, newEnd), length) - low)
        }
        struct Key: Hashable { let range: NSRange; let language: String }

        var change = FenceChange()
        func add(_ range: NSRange) { change.blocks = change.blocks.map { NSUnionRange($0, range) } ?? range }

        var before: [Key: FencedBlock] = [:]
        for block in old { before[Key(range: moved(block.fence.range), language: block.fence.language)] = block }
        for block in new {
            guard let was = before.removeValue(forKey: Key(range: block.fence.range, language: block.fence.language)) else {
                add(block.fence.range)
                continue
            }
            // The same block. Lines past the edit kept their text, so they are
            // matched up from the bottom.
            var fromEnd = 1
            while fromEnd <= min(block.lines.count, was.lines.count) {
                let line = block.lines[block.lines.count - fromEnd]
                guard line.location > editEnd else { break }
                if block.states[block.lines.count - fromEnd] != was.states[was.lines.count - fromEnd] {
                    change.lines = change.lines.map { NSUnionRange($0, line) } ?? line
                }
                fromEnd += 1
            }
        }
        for key in before.keys { add(key.range) }
        return change
    }

    // MARK: - Painting

    /// Paints the fenced code touching `target`, over the plain text the
    /// styling pass has just laid down.
    func styleFences(in target: NSRange, of textStorage: NSTextStorage) {
        for block in fenceMap.blocks {
            let fence = block.fence
            let touched = NSIntersectionRange(fence.range, target)
            guard touched.length > 0 else { continue }
            textStorage.addAttribute(.font, value: codeFont, range: touched)

            // The marker lines stay, pale, like the `code` keyword's line.
            let contentEnd = NSMaxRange(fence.contentRange)
            for marker in [
                NSRange(location: fence.range.location, length: fence.contentRange.location - fence.range.location),
                NSRange(location: contentEnd, length: NSMaxRange(fence.range) - contentEnd),
            ] {
                let marker = NSIntersectionRange(marker, target)
                guard marker.length > 0 else { continue }
                textStorage.addAttribute(.foregroundColor, value: ink.secondary, range: marker)
            }

            guard let language = CodeHighlighter.language(named: fence.language) else { continue }
            let code = NSIntersectionRange(fence.contentRange, target)
            guard code.length > 0 else { continue }
            Self.withCharacters(of: textStorage.string as NSString, in: code) { units in
                for (line, state) in zip(block.lines, block.states) where NSIntersectionRange(line, code).length > 0 {
                    let start = line.location - code.location
                    _ = CodeHighlighter.scan(units, from: start, to: start + line.length, language: language, state: state) { kind, range in
                        guard let color = self.codeColors[kind] else { return }
                        textStorage.addAttribute(
                            .foregroundColor, value: color,
                            range: NSRange(location: code.location + range.location, length: range.length)
                        )
                    }
                }
            }
        }
    }
}

/// The colours of highlighted code, readable on whatever paper it is on.
///
/// The editor knows its inks, not its paper, but that is enough. The secondary
/// ink clears 4.5:1 on every surface text lands on (7:1 or so under Increase
/// Contrast), and contrast depends on lightness alone. So each colour keeps
/// its hue and moves until it stands out at least as much as that ink does,
/// the way `AccentInk` moves the system accent.
enum CodeInk {
    /// Hue and saturation. Far apart in hue, so they differ from each other
    /// and from the blue of a link; comments use the secondary ink itself.
    private static let tones: [(CodeHighlighter.Kind, hue: CGFloat, saturation: CGFloat)] = [
        (.keyword, 0.89, 0.62),
        (.string, 0.06, 0.72),
        (.number, 0.50, 0.70),
    ]

    static func colors(for ink: InkTheme) -> [CodeHighlighter.Kind: NSColor] {
        var colors: [CodeHighlighter.Kind: NSColor] = [.comment: ink.secondary]
        for (kind, hue, saturation) in tones {
            // The system ink is see-through, so how light it looks depends on
            // what is behind it. Those surfaces are known; measure on them.
            if ink.secondary === AdaptiveInk.systemSecondary.color {
                colors[kind] = AccentInk.custom(AccentInk.color(h: hue, s: saturation, l: 0.5), for: .frosted)
                continue
            }
            colors[kind] = NSColor(name: nil) { appearance in
                tone(
                    hue: hue, saturation: saturation,
                    matching: Contrast.resolved(ink.secondary, in: appearance),
                    isLight: Contrast.relativeLuminance(Contrast.resolved(ink.text, in: appearance)) > 0.18
                )
            }
        }
        return colors
    }

    private struct Key: Hashable { let hue: CGFloat, luminance: CGFloat, isLight: Bool }
    nonisolated(unsafe) private static var known: [Key: NSColor] = [:]
    private static let lock = NSLock()

    /// The most vivid colour of this hue at least as far from the paper as
    /// `reference`: no lighter on light paper, no darker on dark.
    private static func tone(hue: CGFloat, saturation: CGFloat, matching reference: NSColor, isLight: Bool) -> NSColor {
        let limit = Contrast.relativeLuminance(reference)
        let key = Key(hue: hue, luminance: limit, isLight: isLight)
        lock.lock()
        defer { lock.unlock() }
        if let hit = known[key] { return hit }
        var lightness: CGFloat = isLight ? 0.6 : 0.45
        var color = AccentInk.color(h: hue, s: saturation, l: lightness)
        while lightness > 0, lightness < 1 {
            let luminance = Contrast.relativeLuminance(color)
            if isLight ? luminance >= limit : luminance <= limit { break }
            lightness += isLight ? 0.005 : -0.005
            color = AccentInk.color(h: hue, s: saturation, l: lightness)
        }
        known[key] = color
        return color
    }
}
