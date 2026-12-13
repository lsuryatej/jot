import AppKit
import SwiftUI
import Carbon.HIToolbox

// The Settings window, built the way a standard macOS settings window is
// (HIG, Settings › macOS): a noncustomizable toolbar of panes, the window
// titled after the visible pane, the last pane restored on the next open,
// minimize and zoom dimmed, and one fixed size for every pane.
//
// The window used to follow each pane's height, easing taller or shorter on
// every switch. It read as the window jumping around, so it no longer does:
// every pane gets the same size, and a pane with more than fits scrolls inside
// its Form, with the usual scroll bars. Each pane is SwiftUI in its own
// `NSHostingController`; `SettingsTabViewController` pins its view's size at
// priority 999, above anything a pane reports, so nothing a pane does can
// resize the window.

// MARK: - Remembered pane

extension SettingsCategory {
    static let lastPaneDefaultsKey = "settingsLastPane"

    /// The pane the window last showed, or General on a first open or when
    /// the stored value names a pane that no longer exists.
    static func lastViewed(in defaults: UserDefaults) -> SettingsCategory {
        defaults.string(forKey: lastPaneDefaultsKey).flatMap(SettingsCategory.init(rawValue:)) ?? .general
    }

    func remember(in defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.lastPaneDefaultsKey)
    }
}

// MARK: - Geometry

enum SettingsWindowLayout {
    /// Every pane's width.
    static let paneWidth: CGFloat = 540

    /// Every pane's height. Tall enough for General, Appearance, Typography and
    /// Privacy & Sync to show whole; Notes & Timers and Shortcuts scroll.
    static let paneHeight: CGFloat = 600

    /// A floor for very small screens, so the window still reads as a window.
    static let minPaneHeight: CGFloat = 160

    /// Room left above and below the window when the screen is shorter than
    /// the window would be.
    static let screenMargin: CGFloat = 40

    /// The content height: the fixed pane height, unless the current screen
    /// (`screenLimit`) can't show that much.
    static func contentHeight(screenLimit: CGFloat? = nil) -> CGFloat {
        var height = paneHeight
        if let screenLimit { height = min(height, screenLimit.rounded(.down)) }
        return max(height, minPaneHeight)
    }
}

// MARK: - Window

/// The Settings window itself. Its only job beyond `NSWindow` is closing on
/// the two keys people expect a settings window to close on.
final class SettingsWindow: NSWindow {
    /// However the window comes forward, nothing starts focused.
    override func becomeKey() {
        super.becomeKey()
        clearInitialFocus(in: self)
    }

    /// The modifiers that make a chord distinct. Caps Lock, the numeric pad
    /// and the function key are left out, so Caps Lock never stops ⌘W.
    private static let chordModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    /// Whether a key-down is ⌘W. Plain ⌘ only: ⌥⌘W conventionally means
    /// "close all" and ⇧⌘W "close window group", neither of which applies.
    static func isCloseChord(characters: String?, modifierFlags: NSEvent.ModifierFlags) -> Bool {
        modifierFlags.intersection(chordModifiers) == .command
            && characters?.lowercased() == "w"
    }

    static func isEscape(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) -> Bool {
        keyCode == UInt16(kVK_Escape) && modifierFlags.intersection(chordModifiers).isEmpty
    }

    /// ⌘W, handled on the window rather than left to the main menu: outside
    /// Dock mode Jot is an accessory app and the menu is not reliably
    /// consulted, which is why this used to be a local event monitor (one
    /// that was never removed). The key window is asked first either way.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown,
           Self.isCloseChord(characters: event.charactersIgnoringModifiers,
                             modifierFlags: event.modifierFlags) {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Escape (and ⌘.) reach here once nothing in the pane wanted them. The
    /// hot-key recorder takes Escape earlier, in its own event monitor, to
    /// abandon a recording; a text field being edited takes it too, as
    /// AppKit's field editor answers `cancelOperation:` itself. Everywhere
    /// else it closes the window, the way it closes a sheet.
    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }

    /// Backstop for an Escape that arrives as a plain key-down rather than as
    /// `cancelOperation:`.
    override func keyDown(with event: NSEvent) {
        if Self.isEscape(keyCode: event.keyCode, modifierFlags: event.modifierFlags) {
            cancelOperation(nil)
            return
        }
        super.keyDown(with: event)
    }
}

// MARK: - Pane hosting

/// One pane's hosting controller. The pane fills the window's fixed size;
/// its Form scrolls when it has more than fits.
final class SettingsPaneHostingController: NSHostingController<AnyView> {
    let category: SettingsCategory

    /// SwiftUI gives a Form's first control default focus once the pane is
    /// actually on screen, which is later than the tab switch; clear it here.
    override func viewDidAppear() {
        super.viewDidAppear()
        clearInitialFocus(in: view.window)
    }

    init(category: SettingsCategory, settings: SettingsManager, notesManager: NotesManager) {
        self.category = category
        super.init(rootView: AnyView(
            SettingsPaneView(category: category, settings: settings, notesManager: notesManager)
                .frame(width: SettingsWindowLayout.paneWidth)
                .frame(maxHeight: .infinity, alignment: .top)
        ))
        // No size reporting: the window's size is fixed, not the pane's.
        sizingOptions = []
        title = category.title
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

}

// MARK: - Tabs

final class SettingsTabViewController: NSTabViewController {
    private let defaults: UserDefaults
    private let initialPane: SettingsCategory
    private var heightPin: NSLayoutConstraint?
    private var widthPin: NSLayoutConstraint?
    /// Off until the window is fully set up. NSTabViewController reports a
    /// selection of the first tab while it loads, which would otherwise
    /// overwrite the remembered pane with General before it is restored.
    private var remembersSelection = false

    /// Called after every pane switch, with the pane now showing.
    var paneDidChange: ((SettingsCategory) -> Void)?

    init(settings: SettingsManager, notesManager: NotesManager,
         defaults: UserDefaults, initialPane: SettingsCategory) {
        self.defaults = defaults
        self.initialPane = initialPane
        super.init(nibName: nil, bundle: nil)

        tabStyle = .toolbar
        // No transition: the incoming pane is simply drawn in place.
        transitionOptions = [.allowUserInteraction]
        canPropagateSelectedChildViewControllerTitle = true

        for category in SettingsCategory.allCases {
            let pane = SettingsPaneHostingController(
                category: category, settings: settings, notesManager: notesManager
            )
            let item = NSTabViewItem(viewController: pane)
            item.identifier = category.rawValue
            item.label = category.title
            item.image = NSImage(systemSymbolName: category.icon, accessibilityDescription: category.title)
            addTabViewItem(item)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let width = view.widthAnchor.constraint(equalToConstant: SettingsWindowLayout.paneWidth)
        let height = view.heightAnchor.constraint(equalToConstant: SettingsWindowLayout.minPaneHeight)
        // Below required, above anything a pane could ask for, so only
        // `fitToSelectedPane` sets the window's size.
        width.priority = NSLayoutConstraint.Priority(999)
        height.priority = NSLayoutConstraint.Priority(999)
        NSLayoutConstraint.activate([width, height])
        widthPin = width
        heightPin = height
        selectedTabViewItemIndex = SettingsCategory.allCases.firstIndex(of: initialPane) ?? 0
    }

    var selectedPane: SettingsPaneHostingController? {
        guard selectedTabViewItemIndex >= 0, selectedTabViewItemIndex < tabViewItems.count else { return nil }
        return tabViewItems[selectedTabViewItemIndex].viewController as? SettingsPaneHostingController
    }

    var selectedCategory: SettingsCategory {
        selectedPane?.category ?? initialPane
    }

    func select(_ category: SettingsCategory) {
        guard let index = SettingsCategory.allCases.firstIndex(of: category) else { return }
        selectedTabViewItemIndex = index
    }

    /// Called by the window controller once the window exists and has its
    /// first size, so selections from here on are the person's own.
    func finishSetup() {
        remembersSelection = true
        selectedCategory.remember(in: defaults)
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        let category = selectedCategory
        title = category.title
        view.window?.title = category.title
        if remembersSelection { category.remember(in: defaults) }
        // No control holds focus until the person presses Tab, as in the
        // system's own settings windows. Left to AppKit, the pane's first
        // control (General's Mode radio) took focus on some switches and not
        // others, so a focus ring faded in on a control nobody had touched.
        clearInitialFocus(in: view.window)
        fitToSelectedPane()
        paneDidChange?(category)
    }

    /// The fixed content height, capped by the screen the window is on.
    func targetContentHeight() -> CGFloat {
        var screenLimit: CGFloat?
        if let window = view.window, let screen = window.screen ?? NSScreen.main {
            let chrome = window.frame.height - window.contentLayoutRect.height
            screenLimit = screen.visibleFrame.height - chrome - 2 * SettingsWindowLayout.screenMargin
        }
        return SettingsWindowLayout.contentHeight(screenLimit: screenLimit)
    }

    /// Sets the window to its fixed size. Never animated: the size is the same
    /// for every pane, so on a pane switch this changes nothing.
    func fitToSelectedPane() {
        guard isViewLoaded, let heightPin else { return }
        let target = targetContentHeight()
        guard abs(heightPin.constant - target) >= 0.5 else { return }
        heightPin.constant = target
        view.window?.layoutIfNeeded()
    }
}

// MARK: - Controller

/// Owns the one Settings window. AppDelegate keeps a single instance and
/// calls `show(pane:)` for ⌘, and for the in-note hints that open a
/// specific pane.
final class SettingsWindowController: NSWindowController {
    let tabs: SettingsTabViewController

    init(settings: SettingsManager, notesManager: NotesManager,
         defaults: UserDefaults = .standard, initialPane: SettingsCategory? = nil) {
        let pane = initialPane ?? SettingsCategory.lastViewed(in: defaults)
        tabs = SettingsTabViewController(
            settings: settings, notesManager: notesManager, defaults: defaults, initialPane: pane
        )

        // Titled and closable only. Leaving out .miniaturizable and
        // .resizable is what dims the minimize and zoom buttons, as the HIG
        // asks of a settings window.
        let window = SettingsWindow(
            contentRect: NSRect(x: 0, y: 0,
                                width: SettingsWindowLayout.paneWidth,
                                height: SettingsWindowLayout.minPaneHeight),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenNone)
        window.autorecalculatesKeyViewLoop = true
        window.contentViewController = tabs
        window.title = pane.title
        // Noncustomizable, and showing which pane is active. NSTabViewController
        // builds the toolbar this way already; stated here so it stays so.
        window.toolbar?.allowsUserCustomization = false
        window.toolbar?.displayMode = .iconAndLabel

        super.init(window: window)

        // Sized once the screen is known, before the window is ever shown.
        window.layoutIfNeeded()
        tabs.fitToSelectedPane()
        tabs.finishSetup()
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var selectedCategory: SettingsCategory { tabs.selectedCategory }

    /// Brings the window forward. With a pane, switches to it first (the
    /// currency hint opens Privacy & Sync); without one, it stays on
    /// whichever pane it last showed.
    func show(pane: SettingsCategory? = nil) {
        if let pane { tabs.select(pane) }
        window?.makeKeyAndOrderFront(nil)
        // Ordering front hands focus to the initial first responder; clear
        // it for the same reason as on a pane switch.
        clearInitialFocus(in: window)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// No control holds focus until the person presses Tab. Cleared now, and
/// again a turn later: SwiftUI hands a newly shown Form's first control
/// default focus asynchronously, after AppKit's own pass, so clearing only
/// once left the ring on General's Mode radio on some opens and not others.
@MainActor
func clearInitialFocus(in window: NSWindow?) {
    guard let window else { return }
    window.makeFirstResponder(nil)
    DispatchQueue.main.async { [weak window] in
        guard let window else { return }
        // Only undo focus nobody asked for: leave it if the person has
        // already tabbed or clicked into a control.
        if window.firstResponder !== window, NSApp.currentEvent?.type != .keyDown,
           NSApp.currentEvent?.type != .leftMouseDown {
            window.makeFirstResponder(nil)
        }
    }
}
