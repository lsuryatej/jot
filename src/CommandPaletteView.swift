import AppKit
import SwiftUI

extension Notification.Name {
    /// Posted by Cmd+K, wherever it is pressed; observed by whoever builds
    /// the `CommandPaletteModel`, which needs the notes and every action.
    static let jotRequestCommandPalette = Notification.Name("JotRequestCommandPalette")
}

/// The Cmd+K overlay. It fills the note's window like Cmd+Shift+F does
/// (`GlobalSearchView`), in the windowed modes and Screen Edge alike.
///
/// Focus stays in the field throughout and the field hands the list its keys,
/// for the reasons given there. What differs is closing: a command such as
/// Bold or Cut acts on whatever has the keyboard, so the editor gets it back
/// before the command runs rather than some time after.
struct CommandPaletteView: View {
    @ObservedObject var model: CommandPaletteModel
    @ObservedObject var settings: SettingsManager
    /// Takes the overlay off screen. Called before a chosen item runs.
    var onClose: () -> Void

    @State private var hoveredID: String?
    @State private var focus = PaletteFocus()
    @State private var speech = PaletteSpeech()

    private static let topID = "palette-top"

    var body: some View {
        VStack(spacing: 0) {
            searchField
            Divider()
            list
        }
        .background(surface)
        .onExitCommand(perform: close)
        .onChange(of: model.query) { _, _ in
            hoveredID = nil
            speech.sayLater { announcement }
        }
        .onDisappear { speech.cancel() }
    }

    // MARK: - Colours

    /// The paper itself where it is opaque, so the palette reads as part of
    /// the note; the window's own background over a translucent one, where
    /// the desktop behind would make a list hard to read.
    private var surface: Color {
        if let paper = settings.effectivePaperColor { return Color(nsColor: paper) }
        let isSolid = settings.increasesContrast || settings.reducesTransparency
        return Color(nsColor: .windowBackgroundColor).opacity(isSolid ? 1 : 0.98)
    }

    private var text: Color { Color(nsColor: settings.effectiveInk.text) }
    private var secondary: Color { Color(nsColor: settings.effectiveInk.secondary) }

    // MARK: - Field

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(secondary)
                .accessibilityHidden(true)
            PaletteField(
                text: $model.query, placeholder: "Find a note or command",
                textColor: settings.effectiveInk.text, placeholderColor: settings.effectiveInk.secondary,
                focus: focus, onKey: handle
            )
            Button(action: close) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(secondary)
            }
            .buttonStyle(.plain)
            .help("Close (Esc)")
            .accessibilityLabel("Close command palette")
        }
        .padding(10)
    }

    private func handle(_ key: PaletteKey) {
        switch key {
        case .up: model.moveUp()
        case .down: model.moveDown()
        case .first: model.moveToFirst()
        case .last: model.moveToLast()
        case .run:
            if let row = model.selectedRow { run(row) }
            return
        case .close:
            close()
            return
        }
        if let announcement { speech.say(announcement) }
    }

    // MARK: - List

    @ViewBuilder
    private var list: some View {
        if model.rows.isEmpty {
            VStack {
                Spacer()
                Text(model.typedText.isEmpty ? "Type to find a note or command" : "No matches")
                    .font(.caption)
                    .foregroundStyle(secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: 4).id(Self.topID)
                        ForEach(model.rows) { row in
                            VStack(alignment: .leading, spacing: 0) {
                                if let header = row.header { groupHeader(header) }
                                button(for: row)
                            }
                            .id(row.id)
                        }
                    }
                    .padding(.bottom, 4)
                }
                // Only as far as it takes, and never animated, so there is
                // nothing for Reduce Motion to turn off.
                .onChange(of: model.selection) { _, selection in
                    if selection.index == 0 {
                        proxy.scrollTo(Self.topID, anchor: .top)
                    } else if let row = model.selectedRow {
                        proxy.scrollTo(row.id, anchor: nil)
                    }
                }
                .onChange(of: model.query) { _, _ in proxy.scrollTo(Self.topID, anchor: .top) }
            }
        }
    }

    private func groupHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(secondary)
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
    }

    private func button(for row: PaletteRow) -> some View {
        let isSelected = model.selectedRow?.id == row.id
        return Button {
            run(row)
        } label: {
            label(for: row, isSelected: isSelected, isHovered: hoveredID == row.id)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                hoveredID = row.id
            } else if hoveredID == row.id {
                hoveredID = nil
            }
        }
        .accessibilityLabel(PaletteLabel.spoken(row.item))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// The system selection pair on the selected row and a quieter wash under
    /// the pointer, as in the search overlay: hovering shows where a click
    /// lands without moving the keyboard's selection.
    private func label(for row: PaletteRow, isSelected: Bool, isHovered: Bool) -> some View {
        let selectedText = Color(nsColor: .alternateSelectedControlTextColor)
        return HStack(spacing: 8) {
            Image(systemName: symbol(for: row.item.kind))
                .font(.caption)
                .foregroundStyle(isSelected ? selectedText : secondary)
                .frame(width: 14)
            Text(PaletteLabel.emphasised(row.item.title, row.matched))
                .foregroundStyle(isSelected ? selectedText : text)
                .lineLimit(1)
                .layoutPriority(1)
            if let subtitle = row.item.subtitle {
                Text(subtitle)
                    .foregroundStyle(isSelected ? selectedText : secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if let shortcut = row.item.shortcut {
                Text(shortcut)
                    .foregroundStyle(isSelected ? selectedText : secondary)
                    .fixedSize()
                    .layoutPriority(2)
            }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if isSelected {
                Color(nsColor: .selectedContentBackgroundColor)
            } else if isHovered {
                text.opacity(settings.increasesContrast ? 0.14 : 0.06)
            }
        }
        .contentShape(Rectangle())
    }

    private func symbol(for kind: PaletteItem.Kind) -> String {
        switch kind {
        case .command: return "command"
        case .extensionCommand: return "terminal"
        case .note: return "note.text"
        case .newNote: return "plus"
        }
    }

    // MARK: - Closing and running

    private func close() {
        focus.giveBack()
        onClose()
    }

    /// A turn later, so the overlay is on its way out before a command that
    /// blocks, such as one showing an alert, starts.
    private func run(_ row: PaletteRow) {
        guard let action = model.choose(row) else { return }
        close()
        DispatchQueue.main.async(execute: action)
    }

    private var announcement: String? {
        guard let index = model.selection.index, let row = model.selectedRow else { return nil }
        return PaletteLabel.announcement(row.item, position: index, count: model.rows.count)
    }
}

// MARK: - Speech

/// VoiceOver's focus is on the field, so the selected row is announced: at
/// once when an arrow key moves it, and after a pause when typing changes it,
/// so it does not talk over the letters being typed.
private final class PaletteSpeech {
    private var pending: DispatchWorkItem?

    func say(_ text: String) {
        cancel()
        guard VoiceOver.isRunning else { return }
        let element: Any = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp as Any
        NSAccessibility.post(
            element: element,
            notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }

    func sayLater(_ text: @escaping () -> String?) {
        cancel()
        guard VoiceOver.isRunning else { return }
        let work = DispatchWorkItem { [weak self] in
            if let text = text() { self?.say(text) }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func cancel() {
        pending?.cancel()
        pending = nil
    }
}

// MARK: - The field

/// The keys the field hands to the list.
enum PaletteKey: Equatable {
    case up, down, first, last, run, close

    init?(command: Selector) {
        switch command {
        case #selector(NSResponder.moveUp(_:)): self = .up
        case #selector(NSResponder.moveDown(_:)): self = .down
        // Cmd+Up and Cmd+Down, and Home and End.
        case #selector(NSResponder.moveToBeginningOfDocument(_:)),
             #selector(NSResponder.scrollToBeginningOfDocument(_:)): self = .first
        case #selector(NSResponder.moveToEndOfDocument(_:)),
             #selector(NSResponder.scrollToEndOfDocument(_:)): self = .last
        case #selector(NSResponder.insertNewline(_:)): self = .run
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.complete(_:)): self = .close
        default: return nil
        }
    }
}

/// Who had the keyboard before the palette, and giving it back.
final class PaletteFocus {
    private weak var window: NSWindow?
    private weak var previous: NSView?

    var isHeld: Bool { window != nil }

    func take(for field: NSView, in window: NSWindow) {
        if self.window == nil {
            self.window = window
            var holder = window.firstResponder as? NSView
            // A text field being edited is fronted by a shared editor, so
            // remember the field: the find bar's, say.
            if let editor = holder as? NSTextView, editor.isFieldEditor { holder = editor.delegate as? NSView }
            previous = holder === field ? nil : holder
        }
        window.makeFirstResponder(field)
    }

    /// Straight away, not on the next turn: the command about to run may put
    /// the keyboard somewhere itself, and a late return would take it back.
    func giveBack() {
        guard let window else { return }
        self.window = nil
        let holder = previous.flatMap { $0.window === window ? $0 : nil }
        if let target = holder ?? window.contentView.flatMap(Self.editor(in:)) { window.makeFirstResponder(target) }
    }

    /// For a palette taken down without `giveBack`, such as by a second Cmd+K.
    /// Does nothing if the keyboard has already gone somewhere.
    func giveBackIfUnclaimed() {
        guard let window else { return }
        if window.firstResponder === window { giveBack() } else { self.window = nil }
    }

    private static func editor(in view: NSView) -> NSView? {
        if view is ChecklistTextView { return view }
        for subview in view.subviews {
            if let found = editor(in: subview) { return found }
        }
        return nil
    }
}

/// `GlobalSearchField` with the palette's keys, colours and focus rules. An
/// `NSTextField` because a SwiftUI one keeps Up and Down for its caret.
struct PaletteField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var textColor: NSColor
    var placeholderColor: NSColor
    var focus: PaletteFocus
    var onKey: (PaletteKey) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onKey: onKey)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = FocusTakingField()
        field.focus = focus
        field.onClose = { [weak coordinator = context.coordinator] in coordinator?.onKey(.close) }
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        // Suggestions take Up, Down and Return for themselves while showing.
        field.isAutomaticTextCompletionEnabled = false
        field.setAccessibilityLabel(placeholder)
        field.delegate = context.coordinator
        field.stringValue = text
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        applyColors(to: field)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.onKey = onKey
        if field.stringValue != text { field.stringValue = text }
        applyColors(to: field)
    }

    private func applyColors(to field: NSTextField) {
        if field.textColor != textColor { field.textColor = textColor }
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .foregroundColor: placeholderColor, .font: field.font as Any,
        ])
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var onKey: (PaletteKey) -> Void

        init(text: Binding<String>, onKey: @escaping (PaletteKey) -> Void) {
            self.text = text
            self.onKey = onKey
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard let key = PaletteKey(command: commandSelector) else { return false }
            onKey(key)
            return true
        }
    }
}

private final class FocusTakingField: NSTextField {
    var focus: PaletteFocus?
    var onClose: () -> Void = {}
    private var resignObserver: NSObjectProtocol?

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became, let editor = currentEditor() as? NSTextView {
            editor.inlinePredictionType = .no
            editor.isAutomaticTextCompletionEnabled = false
        }
        return became
    }

    /// Cmd+K again closes it. The menu is not reliably asked outside Dock
    /// mode, and the editor's own handling may insist on having the keyboard.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.shortcutModifiers == [.command],
           event.charactersIgnoringModifiers?.lowercased() == "k" {
            onClose()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopObserving()
        guard let window else { return }
        // Going to another app closes it. Left open, the next press of the
        // hot key would focus the editor underneath, and typing would go into
        // a note hidden behind the list.
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in self?.onClose() }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            self.focus?.take(for: self, in: window)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, let focus, focus.isHeld {
            DispatchQueue.main.async { focus.giveBackIfUnclaimed() }
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func stopObserving() {
        resignObserver.map(NotificationCenter.default.removeObserver)
        resignObserver = nil
    }

    deinit { stopObserving() }
}

// MARK: - Reading the menus

extension PaletteMenuEntry {
    /// Every command in `menu` and its submenus, for `CommandPalette.drift`.
    /// A submenu filled in as it opens (Recently Deleted) counts as one
    /// command, since its rows are notes and dates rather than commands.
    static func entries(in menu: NSMenu) -> [PaletteMenuEntry] {
        menu.items.flatMap { item -> [PaletteMenuEntry] in
            if item.isSeparatorItem || item.isHidden { return [] }
            if let submenu = item.submenu, submenu.delegate == nil { return entries(in: submenu) }
            guard item.submenu != nil || item.action != nil else { return [] }
            return [PaletteMenuEntry(title: item.title, shortcut: shortcut(of: item))]
        }
    }

    private static func shortcut(of item: NSMenuItem) -> String? {
        guard let key = item.keyEquivalent.first else { return nil }
        let names: [Character: String] = [
            "\u{8}": "⌫", "\u{7f}": "⌫", "\r": "↩",
            "\u{F700}": "↑", "\u{F701}": "↓", "\u{F702}": "←", "\u{F703}": "→",
        ]
        let mask = item.keyEquivalentModifierMask
        var text = ""
        if mask.contains(.control) { text += "⌃" }
        if mask.contains(.option) { text += "⌥" }
        // A capital letter means Shift even when the mask does not say so.
        if mask.contains(.shift) || key.isUppercase { text += "⇧" }
        if mask.contains(.command) { text += "⌘" }
        return text + (names[key] ?? key.uppercased())
    }
}
