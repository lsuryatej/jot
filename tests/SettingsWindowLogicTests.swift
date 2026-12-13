import AppKit
import Carbon.HIToolbox

// The Settings window's decisions that don't need a window: which pane it
// reopens on, how tall a pane may make it, which keys close it, and that each
// pane has a toolbar icon. The window itself is exercised for real by
// tests/ui/SettingsWindowTests.swift.

func runSettingsWindowLogicTests() {

    suite("Settings: the last pane is remembered") {
        let defaults = UserDefaults(suiteName: "settings-pane-\(UUID().uuidString)")!
        equal(SettingsCategory.lastViewed(in: defaults), .general, "a first open lands on General")

        for category in SettingsCategory.allCases {
            category.remember(in: defaults)
            equal(SettingsCategory.lastViewed(in: defaults), category, "\(category.title) round-trips")
        }

        defaults.set("a pane from some other version", forKey: SettingsCategory.lastPaneDefaultsKey)
        equal(SettingsCategory.lastViewed(in: defaults), .general, "an unknown stored pane falls back to General")
    }

    suite("Settings: every pane gets the same fixed height") {
        typealias L = SettingsWindowLayout
        equal(L.contentHeight(), L.paneHeight, "the fixed height, whatever the pane")
        equal(L.contentHeight(screenLimit: 500.4), 500, "a short screen caps it")
        equal(L.contentHeight(screenLimit: 2000), L.paneHeight, "a tall screen doesn't grow it")
        equal(L.contentHeight(screenLimit: 20), L.minPaneHeight, "a tiny screen still gets the floor")
    }

    suite("Settings: ⌘W and Escape close the window") {
        check(SettingsWindow.isCloseChord(characters: "w", modifierFlags: .command), "⌘W closes")
        check(SettingsWindow.isCloseChord(characters: "w", modifierFlags: [.command, .capsLock]),
              "⌘W closes with Caps Lock on")
        check(!SettingsWindow.isCloseChord(characters: "w", modifierFlags: [.command, .option]), "⌥⌘W does not")
        check(!SettingsWindow.isCloseChord(characters: "w", modifierFlags: [.command, .shift]), "⇧⌘W does not")
        check(!SettingsWindow.isCloseChord(characters: "w", modifierFlags: []), "a bare w does not")
        check(!SettingsWindow.isCloseChord(characters: "q", modifierFlags: .command), "⌘Q is not mistaken for it")

        let escape = UInt16(kVK_Escape)
        check(SettingsWindow.isEscape(keyCode: escape, modifierFlags: []), "Escape closes")
        check(SettingsWindow.isEscape(keyCode: escape, modifierFlags: .capsLock), "Escape closes with Caps Lock on")
        check(!SettingsWindow.isEscape(keyCode: escape, modifierFlags: .option), "⌥Escape is left alone")
        check(!SettingsWindow.isEscape(keyCode: UInt16(kVK_ANSI_W), modifierFlags: []), "another key is not Escape")
    }

    suite("Settings: every pane has a toolbar icon and a name") {
        for category in SettingsCategory.allCases {
            check(NSImage(systemSymbolName: category.icon, accessibilityDescription: nil) != nil,
                  "\(category.title)'s symbol \(category.icon) exists")
            check(!category.title.isEmpty, "\(category.rawValue) has a title for the toolbar and window")
        }
        equal(Set(SettingsCategory.allCases.map(\.title)).count, SettingsCategory.allCases.count,
              "pane titles are distinct, so the window title always says which pane is showing")
    }
}
