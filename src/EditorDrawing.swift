import AppKit

/// What the editor draws itself: the caret, the writing guides, and the order things paint in.
extension ChecklistTextView {
    /// The vertical distance between guide dots or grid lines: the font's own
    /// line box scaled by the spacing setting, with a floor so a tiny font
    /// never packs the pattern into noise.
    /// The first guide line at or after the view's edge that is still in
    /// phase with the text: `textOrigin` stepped back by whole pitches.
    static func guideStart(textOrigin: CGFloat, pitch: CGFloat) -> CGFloat {
        guard pitch > 0 else { return textOrigin }
        return textOrigin - (textOrigin / pitch).rounded(.down) * pitch
    }

    static func guideVerticalPitch(lineHeight: CGFloat, spacingMultiple: Double) -> CGFloat {
        max(18, lineHeight * CGFloat(spacingMultiple))
    }

    // MARK: - Caret

    /// Draws the caret on the text's own baseline, at the text's height.
    ///
    /// The line box is as tall as the line-spacing setting makes it, and on an
    /// image line as tall as the image. Centring the caret in that box was not
    /// enough: extra leading is not distributed evenly, so the caret floated
    /// above the glyphs like a superscript. Anchoring to the real baseline from
    /// the layout manager puts it where the text actually sits.
    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        super.drawInsertionPoint(in: caretRect(from: rect), color: color, turnedOn: flag)
    }

    func caretRect(from rect: NSRect) -> NSRect {
        let ascender = ceil(baseFont.ascender)
        let textHeight = ceil(baseFont.ascender - baseFont.descender)
        guard rect.height > textHeight + 0.5 else { return rect }

        var caret = rect
        caret.size.height = textHeight
        // The foot of the box: where the glyphs of an empty line sit, since a
        // line-height multiple adds its extra room above them. Covers an
        // empty note and the empty last line, which have no glyph to ask.
        caret.origin.y = rect.maxY - textHeight

        // The line is the one `rect` is on, never the one the selection is
        // on. AppKit erases a caret by redrawing the rect it passed here, and
        // by then the selection has usually moved: a caret placed from the
        // selection was drawn on another line and never erased, leaving a
        // stale copy behind (beside an image, whose tall line made the gap
        // obvious). The empty line under an image fell into the same hole,
        // since the selection there clamped to the image line's newline.
        if let layoutManager, let textContainer, let textStorage, textStorage.length > 0 {
            let point = NSPoint(x: rect.midX - textContainerInset.width, y: rect.midY - textContainerInset.height)
            let extra = layoutManager.extraLineFragmentRect
            let onExtraLine = !extra.isEmpty && point.y >= extra.minY && point.y <= extra.maxY
            if !onExtraLine {
                let glyph = layoutManager.glyphIndex(for: point, in: textContainer)
                if glyph < layoutManager.numberOfGlyphs {
                    let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                    if point.y >= fragment.minY - 0.5, point.y <= fragment.maxY + 0.5 {
                        let baseline = fragment.minY
                            + layoutManager.location(forGlyphAt: glyph).y
                            + textContainerInset.height
                        caret.origin.y = baseline - ascender
                    }
                }
            }
        }

        // Inside the box whatever happens, so erasing the box erases it.
        caret.origin.y = min(max(caret.origin.y, rect.minY), rect.maxY - textHeight)
        return caret
    }

    // MARK: - Writing guides

    /// Dots and grid lines drawn behind the glyphs.
    ///
    /// The vertical pitch follows the real line height, so the pattern
    /// breathes with the font size and line-spacing settings instead of
    /// fighting them. Both axes are phase-locked to the text container's
    /// inset so the pattern starts where the text does rather than drifting
    /// with window size. Lines span the full bounds rather than just the
    /// dirty rect, so partial redraws can't leave seams at their edges.
    private func drawGuide(in dirtyRect: NSRect) {
        guard guide != .none else { return }
        let color = ink.guide.withAlphaComponent(0.16)
        // The standard line box: ascent, descent, leading.
        let lineHeight = baseFont.ascender - baseFont.descender + baseFont.leading
        let verticalPitch = Self.guideVerticalPitch(lineHeight: lineHeight, spacingMultiple: lineHeightMultiple)
        let horizontalPitch: CGFloat = 22

        // The text view is only as tall as its content; cover the visible
        // clip too so an empty tail of the window stays patterned.
        let covered = CGSize(
            width: bounds.width,
            height: max(bounds.height, enclosingScrollView?.contentView.bounds.height ?? 0)
        )

        // Phase-locked to where the text starts, but run back to the view's
        // own edge: starting at the inset left the band above the first line
        // blank, which with the header hidden is the strip under the traffic
        // lights, so the paper looked like it began partway down the window.
        let xs = stride(from: Self.guideStart(textOrigin: textContainerInset.width, pitch: horizontalPitch),
                        through: covered.width, by: horizontalPitch)
        let ys = stride(from: Self.guideStart(textOrigin: textContainerInset.height, pitch: verticalPitch),
                        through: covered.height, by: verticalPitch)

        switch guide {
        case .dots:
            color.setFill()
            for y in ys where y >= dirtyRect.minY - 2 && y <= dirtyRect.maxY + 2 {
                for x in xs where x >= dirtyRect.minX - 2 && x <= dirtyRect.maxX + 2 {
                    NSBezierPath(ovalIn: NSRect(x: x - 1, y: y - 1, width: 2, height: 2)).fill()
                }
            }
        case .grid:
            let path = NSBezierPath()
            path.lineWidth = 0.5
            for x in xs where x >= dirtyRect.minX && x <= dirtyRect.maxX {
                path.move(to: NSPoint(x: x, y: 0))
                path.line(to: NSPoint(x: x, y: covered.height))
            }
            for y in ys where y >= dirtyRect.minY && y <= dirtyRect.maxY {
                path.move(to: NSPoint(x: 0, y: y))
                path.line(to: NSPoint(x: covered.width, y: y))
            }
            color.setStroke()
            path.stroke()
        case .none:
            break
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // Non-contiguous layout lays out only what is asked for. Asking for
        // the rect being drawn, and only that, before anything paints keeps
        // the cost bounded by the screen while making sure the glyphs exist
        // when the text and the current-line band are drawn (an offscreen
        // render drew the band with no text over it otherwise).
        if let layoutManager, let textContainer {
            var rect = dirtyRect
            rect.origin.x -= textContainerInset.width
            rect.origin.y -= textContainerInset.height
            layoutManager.ensureLayout(forBoundingRect: rect, in: textContainer)
        }
        drawGuide(in: dirtyRect)
        super.draw(dirtyRect)
        drawMathResults(in: dirtyRect)
        let selected = selectedRanges.map(\.rangeValue)
        for placed in placedImages() where placed.rect.intersects(dirtyRect) {
            placed.image.draw(
                in: placed.rect,
                from: .zero,
                operation: .sourceOver,
                fraction: placed.isDimmed ? 0.45 : 1,
                respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.high.rawValue]
            )
            if Self.isImage(placed, coveredBy: selected) {
                imageSelectionTint.setFill()
                placed.rect.fill(using: .sourceOver)
            }
        }
        if let indicator = listDropIndicator, indicator.intersects(dirtyRect) {
            drawListDropIndicator(indicator)
        }
    }
}
