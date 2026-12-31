import AppKit

extension Notification.Name {
    /// What a line tool did, "Removed 4 duplicate lines", to show briefly.
    /// The object is the text.
    static let jotLineToolMessage = Notification.Name("JotLineToolMessage")
}

/// Edit › Lines, and the keys for duplicating and moving lines. The rules are
/// in `LineTools`.
extension ChecklistTextView {
    /// Every item of Edit › Lines comes here, with its `LineTools.Tool` as tag.
    @objc func runLineTool(_ sender: Any?) {
        guard let tag = (sender as? NSValidatedUserInterfaceItem)?.tag, let tool = LineTools.Tool(rawValue: tag) else { return }
        run(tool)
    }

    func run(_ tool: LineTools.Tool) {
        // A list item keeps to its own list, and beeps at the end of it.
        if tool == .moveUp, moveListItem(.up) { return }
        if tool == .moveDown, moveListItem(.down) { return }

        switch LineTools.apply(tool, to: string, selection: selectedRange(), listKeyword: listKeyword, codeKeyword: codeKeyword) {
        case .unavailable:
            beep()
        case .unchanged(let message):
            if let message { NotificationCenter.default.post(name: .jotLineToolMessage, object: message) }
        case .edited(let edit, let message):
            applyLineEdit(edit, named: tool.undoName)
            scrollRangeToVisible(selectedRange())
            if let message { NotificationCenter.default.post(name: .jotLineToolMessage, object: message) }
        }
    }

    /// One `replace`, so one undo step, with coalescing broken first so it
    /// never merges into the typing before it.
    func applyLineEdit(_ edit: ListMove.Edit, named name: String) {
        breakUndoCoalescing()
        replace(range: edit.range, with: edit.replacement, selecting: edit.selection)
        undoManager?.setActionName(name)
        let edited = NSRange(location: edit.range.location, length: (edit.replacement as NSString).length)
        applyLinkFolding(in: (string as NSString).lineRange(for: edited))
    }

    func canRun(_ tool: LineTools.Tool) -> Bool {
        guard !string.isEmpty else { return false }
        // The one tool that depends on what is in the lines.
        guard tool == .join else { return true }
        return LineTools.apply(tool, to: string, selection: selectedRange(), listKeyword: listKeyword, codeKeyword: codeKeyword) != .unavailable
    }
}

extension LineTools.Tool {
    /// In the menu and the palette.
    var title: String {
        switch self {
        case .sortAscending: return "Sort Lines A to Z"
        case .sortDescending: return "Sort Lines Z to A"
        case .removeDuplicates: return "Remove Duplicate Lines"
        case .removeBlankLines: return "Remove Blank Lines"
        case .trimSpaces: return "Trim Spaces"
        case .join: return "Join Lines"
        case .uppercase: return "UPPERCASE"
        case .lowercase: return "lowercase"
        case .titleCase: return "Title Case"
        case .duplicate: return "Duplicate Line"
        case .moveUp: return "Move Line Up"
        case .moveDown: return "Move Line Down"
        }
    }

    /// As in "Undo Sort Lines".
    var undoName: String {
        switch self {
        case .sortAscending, .sortDescending: return "Sort Lines"
        case .uppercase, .lowercase, .titleCase: return "Change Case"
        case .moveUp, .moveDown: return "Move Line"
        default: return title
        }
    }
}
