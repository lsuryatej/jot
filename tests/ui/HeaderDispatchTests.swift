import AppKit
import Foundation
import SwiftUI

// The header's Checklist and Highlight buttons used to dispatch through
// `NSApp.sendAction(_:to: nil, from: nil)`, which walks the key window's
// responder chain. A rapid second click corrupted text instead of unwrapping
// it, and the fault was in how the click reached the view rather than in the
// toggle logic — which round-trips fine under direct calls, as
// tests/HighlightTests.swift already shows. That made the bug invisible to the
// headless suite: it has no key window and therefore no responder chain.
//
// The buttons now post `jotRequestToggleChecklistFromHeader` /
// `jotRequestToggleHighlightFromHeader`, which `ChecklistTextView` observes
// itself via `enableHeaderToggleButtons()`. This exercises that path with the
// view installed as the first responder of a real key window, which is the
// condition the old dispatch depended on and the old suite could not create.

@MainActor
private func makeHostedTextView(_ text: String) -> (window: NSWindow, view: ChecklistTextView) {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 420, height: 320),
        styleMask: [.titled, .closable, .resizable],
        backing: .buffered,
        defer: false
    )
    let view = ChecklistTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 320))
    view.baseFont = .monospacedSystemFont(ofSize: 13, weight: .regular)
    view.textStorage?.delegate = view
    view.string = text
    view.applyChecklistStyling()
    view.enableHeaderToggleButtons()

    window.contentView = view
    window.center()
    bringUpAndWaitUntilKey(window)
    window.makeFirstResponder(view)
    pump(0.2)
    return (window, view)
}

func runHeaderDispatchTests() {
    MainActor.assumeIsolated {
        suite("checklist toggle round-trips through the header notification in a key window") {
            let original = "buy milk\nwalk the dog"
            let (window, view) = makeHostedTextView(original)
            defer { window.close() }

            check(window.isKeyWindow, "text view's window is key")
            check(window.firstResponder === view, "text view is the first responder, so the old responder-chain dispatch would have reached it")

            view.setSelectedRange(NSRange(location: 0, length: (original as NSString).length))
            NotificationCenter.default.post(name: .jotRequestToggleChecklistFromHeader, object: nil)
            pump(0.1)
            let unchecked = "- [ ] buy milk\n- [ ] walk the dog"
            equal(view.string, unchecked, "first toggle turns both lines into checklist items")

            // Once lines are items, the toggle flips their checked state rather
            // than removing them, so the round trip is two more presses, not
            // one. Whatever selection the first toggle left behind is used as
            // is, which is the shape the header-button bug took in real use.
            NotificationCenter.default.post(name: .jotRequestToggleChecklistFromHeader, object: nil)
            pump(0.1)
            equal(view.string, "- [x] buy milk\n- [x] walk the dog", "second toggle checks both items")

            NotificationCenter.default.post(name: .jotRequestToggleChecklistFromHeader, object: nil)
            pump(0.1)
            equal(view.string, unchecked, "third toggle lands back exactly where the first one left it")
            check(!view.string.contains("- [ ] - ["), "no doubled checklist markers")
            check(view.string.contains("buy milk") && view.string.contains("walk the dog"),
                  "the note's own words survive the round trip intact")
        }

        suite("highlight toggle round-trips through the header notification in a key window") {
            let original = "ship the thing today"
            let (window, view) = makeHostedTextView(original)
            defer { window.close() }

            check(window.isKeyWindow, "text view's window is key")

            // "thing" — the shape the real bug took: wrap, then click again
            // using whatever selection the first toggle left behind.
            let target = (original as NSString).range(of: "thing")
            view.setSelectedRange(target)
            NotificationCenter.default.post(name: .jotRequestToggleHighlightFromHeader, object: nil)
            pump(0.1)
            equal(view.string, "ship the ==thing== today", "first toggle wraps the selection")

            NotificationCenter.default.post(name: .jotRequestToggleHighlightFromHeader, object: nil)
            pump(0.1)
            equal(view.string, original, "second toggle unwraps rather than nesting")
            check(!view.string.contains("="), "no stray highlight markers left behind")

            // A third and fourth pass, to be sure the round trip is stable
            // rather than accidentally balanced once.
            NotificationCenter.default.post(name: .jotRequestToggleHighlightFromHeader, object: nil)
            pump(0.1)
            NotificationCenter.default.post(name: .jotRequestToggleHighlightFromHeader, object: nil)
            pump(0.1)
            equal(view.string, original, "a second wrap/unwrap pair also lands back on the original")
        }
    }
}

/// Squeezed, "Checklist" and "Highlight" used to wrap one letter to a line,
/// and the header grew down over the note. Its words turn into icons instead,
/// so the note keeps its height at every width the panel can be given.
func runHeaderWidthTests() {
    MainActor.assumeIsolated {
        suite("header: one line tall however narrow the window is") {
            let directory = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("jot-ui-tests-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = NoteStore(fileURL: directory.appendingPathComponent("notes.json"), allowsLegacyMigration: false)
            store.save((1...12).map { Note(text: "Note \($0)") })
            let notes = NotesManager(store: store, saveDebounce: 0)
            let settings = SettingsManager(defaults: UserDefaults(suiteName: "uitest-\(UUID().uuidString)")!)
            settings.showsHeader = true
            // The longest font name asks for the most room.
            notes.currentFontName = NoteFont.all.max { $0.count < $1.count }
            let panel = FloatingPanel(rootView: ContentView(notesManager: notes, settings: settings))
            defer { panel.orderOut(nil) }

            @MainActor
            func editorHeight(atWidth width: CGFloat) -> CGFloat? {
                panel.setFrame(NSRect(x: 160, y: 160, width: width, height: 420), display: true)
                pump(0.15)
                panel.contentView?.layoutSubtreeIfNeeded()
                @MainActor
                func editor(in view: NSView?) -> NSScrollView? {
                    guard let view else { return nil }
                    if let found = view as? SwipeScrollView { return found }
                    return view.subviews.lazy.compactMap { editor(in: $0) }.first
                }
                return editor(in: panel.contentView)?.frame.height
            }
            guard let roomy = editorHeight(atWidth: 600) else {
                check(false, "the panel shows an editor")
                return
            }
            for width in [400.0, 340, 300, 200] {
                equal(editorHeight(atWidth: width), roomy, "\(Int(width))pt asked, \(Int(panel.frame.width))pt given: same height for the note")
            }
            check(panel.frame.width < 320, "and the window can still be made narrow (\(panel.frame.width))")
        }
    }
}

/// The header once offered SwiftUI three copies of itself to choose from. The
/// font menu and stepper in them are AppKit controls that ask for a new layout
/// whenever they are measured, so it never finished choosing: with nobody
/// touching it, Jot used most of a processor core.
func runHeaderIdleTests() {
    MainActor.assumeIsolated {
        suite("header: at rest when nobody is using it") {
            let fixtures = makeSettingsFixtures()
            defer { try? FileManager.default.removeItem(at: fixtures.directory) }
            fixtures.settings.showsHeader = true
            let panel = FloatingPanel(rootView: ContentView(notesManager: fixtures.notes, settings: fixtures.settings))
            defer { panel.orderOut(nil) }
            for width in [600.0, 361, 300] {
                panel.setFrame(NSRect(x: 160, y: 160, width: width, height: 420), display: true)
                panel.orderFront(nil)
                pump(0.6)
                let before = clock()
                pump(1)
                let used = Double(clock() - before) / Double(CLOCKS_PER_SEC)
                check(used < 0.2, "\(Int(width))pt wide: \(used)s of processor time in a second")
            }
        }
    }
}

/// The header picks words or icons from arithmetic, so the arithmetic has to
/// match what the controls really take: too little and they are squeezed, too
/// much and the icons come early.
func runHeaderFitTests() {
    MainActor.assumeIsolated {
        suite("header: the room each version is given is the room it takes") {
            let fixtures = makeSettingsFixtures()
            defer { try? FileManager.default.removeItem(at: fixtures.directory) }
            let view = ContentView(notesManager: fixtures.notes, settings: fixtures.settings)
            for name in NoteFont.all {
                fixtures.notes.currentFontName = name
                let spare = HeaderFit.allCases.map { fit in
                    fit.width(noteCount: fixtures.notes.notes.count, fontName: name)
                        - NSHostingView(rootView: view.headerRow(fit).fixedSize()).fittingSize.width
                }
                check(spare.allSatisfy { (0...8).contains($0) }, "\(name): \(spare.map { Int($0) })pt to spare")
            }
        }
    }
}
