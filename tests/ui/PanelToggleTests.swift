import AppKit
import Foundation
import SwiftUI

// Issue #8: the menu bar icon and the global hot key needed two presses.
//
// The toggle used to ask only `panel.isVisible`. That conflates "on screen"
// with "in front and taking keystrokes", and the two come apart constantly:
// Floating mode never steals focus, Menu Bar mode is an ordinary window that
// ends up behind whatever the user clicked next, and any mode loses the
// keyboard the moment the user goes back to work. In that state the first
// press took the hide branch on a note that was already buried, which reads as
// nothing happening, and the second press showed it.
//
// The headless suite structurally cannot see this: it has no window server, so
// no window is ever key and `isVisible` and `isKeyWindow` cannot disagree.
// Hence a real panel here, put into exactly the state the report describes.

@MainActor
private func makeHostedPanel() -> (panel: FloatingPanel, fixtures: (settings: SettingsManager, notes: NotesManager, directory: URL)) {
    let fixtures = makeSettingsFixtures()
    let panel = FloatingPanel(rootView: ContentView(notesManager: fixtures.notes, settings: fixtures.settings))
    panel.setFrame(NSRect(x: 120, y: 120, width: 400, height: 420), display: false)
    return (panel, fixtures)
}

/// A second window in this process, used to take key status away from the
/// panel without leaving it. Clicking into another app would do the same thing
/// to the panel, and is what the report describes, but a test cannot rely on
/// another app being there to click.
@MainActor
private func makeFocusThief() -> NSWindow {
    let window = NSWindow(
        contentRect: NSRect(x: 600, y: 120, width: 240, height: 180),
        styleMask: [.titled, .closable],
        backing: .buffered,
        defer: false
    )
    window.title = "focus thief"
    return window
}

func runPanelToggleTests() {
    MainActor.assumeIsolated {
        suite("the toggle decision itself") {
            equal(AppDelegate.toggleAction(isVisible: false, isFocused: false), .show,
                  "hidden: show it")
            equal(AppDelegate.toggleAction(isVisible: true, isFocused: true), .hide,
                  "visible and focused: the deliberate dismiss still hides")
            equal(AppDelegate.toggleAction(isVisible: true, isFocused: false), .show,
                  "visible but not focused: bring it forward, do not hide it (issue #8)")
            // Not reachable through `isInterfaceFocused`, which requires
            // visibility, but pinned so the rule stays a conjunction rather
            // than quietly becoming "focused implies hide".
            equal(AppDelegate.toggleAction(isVisible: false, isFocused: true), .show,
                  "not on screen: show, whatever focus claims")
        }

        suite("whether the note has the keyboard, when macOS and AppKit disagree") {
            check(AppDelegate.hasKeyboard(isKey: true, isActive: true, isInFront: true), "typing in it")
            check(AppDelegate.hasKeyboard(isKey: true, isActive: false, isInFront: false),
                  "typing in the floating note over another app")
            check(!AppDelegate.hasKeyboard(isKey: false, isActive: false, isInFront: false),
                  "another app has it (issue #8)")
            check(!AppDelegate.hasKeyboard(isKey: false, isActive: true, isInFront: true),
                  "another of Jot's windows has it")
            check(AppDelegate.hasKeyboard(isKey: false, isActive: false, isInFront: true),
                  "Jot is in front but was never told: the hot key has to hide the note, not show it forever")
        }

        suite("a real panel that is visible but has lost the keyboard") {
            let (panel, fixtures) = makeHostedPanel()
            let thief = makeFocusThief()
            defer {
                panel.orderOut(nil)
                thief.close()
                try? FileManager.default.removeItem(at: fixtures.directory)
            }

            bringUpAndWaitUntilKey(panel)
            check(panel.isVisible, "panel is on screen")
            check(panel.isKeyWindow, "panel holds the keyboard right after being shown")
            equal(AppDelegate.toggleAction(isVisible: panel.isVisible, isFocused: panel.isVisible && panel.isKeyWindow),
                  .hide,
                  "pressing the hot key on the note you are typing in dismisses it")

            bringUpAndWaitUntilKey(thief)
            check(panel.isVisible, "panel is still on screen after something else took focus")
            check(!panel.isKeyWindow, "panel no longer holds the keyboard")
            // The regression guard, stated in the terms of the old rule: this
            // is precisely the state in which `isVisible` alone said "hide".
            equal(AppDelegate.toggleAction(isVisible: panel.isVisible, isFocused: panel.isVisible && panel.isKeyWindow),
                  .show,
                  "the first press brings the buried note forward instead of hiding it")
        }
    }
}

/// The banner's text wraps, and what it needs at its narrowest is a very tall
/// column. Left in the window's own layout, that is the height it grew to.
func runStorageBannerTests() {
    MainActor.assumeIsolated {
        suite("storage banner: says what is wrong without resizing the window") {
            let (panel, fixtures) = makeHostedPanel()
            defer { panel.orderOut(nil) }
            panel.orderFront(nil)
            pump(0.2)
            let before = panel.frame.size
            fixtures.notes.storageProblem = .folderUnavailable("/Volumes/A Disk With a Long Name/Notes")
            pump(0.3)
            equal(panel.frame.size, before, "the same size with the banner up")
            fixtures.notes.reminderConfirmation = String(repeating: "a sentence that has to wrap ", count: 5)
            pump(0.3)
            equal(panel.frame.size, before, "and with a long message")
        }
    }
}

/// Hiding used to leave Jot the active app with no window, so the next keys
/// typed went nowhere. Which app comes forward is AppDelegate's to decide; what
/// the panel owes it is one call, after the window has gone, for every way of
/// closing and for no other way of leaving the screen.
func runPanelCloseCallbackTests() {
    MainActor.assumeIsolated {
        suite("panel: says when it was closed, once it is off screen") {
            let (panel, _) = makeHostedPanel()
            var wasVisible: [Bool] = []
            panel.onClose = { wasVisible.append(panel.isVisible) }
            panel.orderFront(nil)
            pump(0.1)
            panel.orderOut(nil)
            equal(wasVisible, [], "not for a hide the app asked for")
            bringUpAndWaitUntilKey(panel)
            panel.focusEditor()
            pump(0.1)
            sendKey(panel, characters: "\u{1b}", keyCode: 53)
            equal(wasVisible, [false], "Escape")
            panel.orderFront(nil)
            pump(0.1)
            panel.performClose(nil)
            pump(0.2)
            equal(wasVisible, [false, false], "Cmd+W and the red button")
        }
    }
}
