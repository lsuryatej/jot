# Architecture

File-by-file layout of Jot's source, for anyone building or contributing.
User-facing docs live in [README.md](README.md); this is the map for
finding where a given piece of behaviour lives.

## Layout

| Path | Role |
|---|---|
| `src/main.swift` | AppKit entry point |
| `src/Jot.swift` | App delegate, display modes, panel, status item |
| `src/MainMenu.swift` | Menu bar, including the Find items that drive Cmd+F |
| `src/EditorContextMenu.swift` | The editor's right-click note commands, for modes without a menu bar |
| `src/UndoRouter.swift` | One Edit › Undo over the editor's typing and note deletion |
| `src/SettingsManager.swift` | Preferences, display-mode and privacy-toggle definitions |
| `src/PreferencesView.swift` | Settings pane contents and the shortcut recorder |
| `src/SettingsWindow.swift` | Settings window: toolbar panes at one fixed size, per-pane title, remembered pane |
| `src/HotKeyController.swift` | Global shortcut registration |
| `src/KeyCombo.swift` | Shortcut model and its display form |
| `src/MathExpression.swift` | The math parser and evaluator |
| `src/Units.swift` | Unit conversion tables |
| `src/CurrencyRates.swift` | Opt-in live exchange rates, cached |
| `src/UpdateChecker.swift` | Opt-out GitHub release check |
| `src/TextStatistics.swift` | Word counts and selection sum/average |
| `src/Checklist.swift` | Checklist parsing, rewriting, and list mode |
| `src/CodeBlock.swift` | Code-block keyword matching and the copyable body |
| `src/CodeFence.swift` | Finding fenced code blocks, and blanking them out for every other parser |
| `src/CodeHighlighter.swift` | Comments, strings, numbers and keywords in fenced code, per language |
| `src/OrderedList.swift` | Numbered list parsing and continuation |
| `src/ListMove.swift` | Moving list items (keyboard and drag), nesting and renumbering |
| `src/Headings.swift` | Heading line parsing and marker ranges |
| `src/ThemeNote.swift` | Theme-as-note parsing and derived palettes |
| `src/GlassTint.swift` | Tint choices for the translucent papers |
| `src/Celebration.swift` | Timer celebration configuration: styles and sounds |
| `src/CelebrationWindow.swift` | The confetti window itself |
| `src/Motion.swift` | Reduce Motion: the injectable setting and what each animation becomes |
| `src/EdgeTrigger.swift` | Screen-edge trigger strip and hot side |
| `src/EdgeReveal.swift` | Edge sidebar show/hide: generation guard and slide geometry |
| `src/EdgeStackView.swift` | The edge sidebar and its note cards |
| `src/Note.swift` | The note model and its stable identity |
| `src/NoteViewState.swift` | Each note's caret and scroll, remembered for the session |
| `src/GlobalSearch.swift` | Cross-note search, matching every note's text directly |
| `src/GlobalSearchView.swift` | The Cmd+Shift+F overlay |
| `src/LinkShrink.swift` | Finds long URLs and the domain worth keeping visible |
| `src/Attachments.swift` | Inline image storage and markdown references |
| `src/TextRecognition.swift` | Vision-backed screenshot to text |
| `src/AppleNotesSync.swift` | One-way push into Apple Notes |
| `src/ContentView.swift` | Panel UI: header, editor, timer overlay, share |
| `src/PlainTextEditor.swift` | SwiftUI wrapper around the editor: settings in, text out, note switches |
| `src/ChecklistTextView.swift` | The editor's `NSTextView`: its stored state, selection, and loading a note. The `Editor*` files below extend it |
| `src/EditorStyling.swift` | Restyling after an edit: which lines, and what each looks like |
| `src/EditorFolding.swift` | Keeping markers and link paths out of the line while the text keeps them |
| `src/EditorInput.swift` | Shortcuts, Return, Tab, paste, dropped images |
| `src/EditorFormatting.swift` | Checklist, highlight, bold and italic commands |
| `src/EditorLists.swift` | List mode, and moving list items by keyboard or drag |
| `src/EditorCodeBlocks.swift` | The `code` keyword as the editor acts on it |
| `src/EditorFences.swift` | Fenced code in the editor: its colours, and what an edit to a fence repaints |
| `src/EditorMouse.swift` | Clicks and cursors |
| `src/EditorImages.swift` | Placing, sizing and tinting inline images |
| `src/EditorImageEditing.swift` | Images as single characters: selecting, typing beside, deleting, resizing |
| `src/EditorLinks.swift` | Shortened links and opening them |
| `src/EditorMath.swift` | Math results in the margin |
| `src/EditorDrawing.swift` | Caret, writing guides, paint order |
| `src/EditorCurrentLine.swift` | The current-line highlight |
| `src/TextHeightBackgroundLayoutManager.swift` | Highlight, code and selection backgrounds at the right height |
| `src/SwipeNavigation.swift` | Swipes, mouse wheels and side buttons that switch notes |
| `src/EditorAccessibility.swift` | VoiceOver for the editor: spoken math results, Results rotor, images as "Image" |
| `src/NotesManager.swift` | Note state, navigation, timer parsing |
| `src/NoteStore.swift` | Atomic file persistence, backups, and migrations |
| `src/Trash.swift` | Recently Deleted: `trash.json`, retention, restore |
| `src/ClipboardCollector.swift` | Collect Clipboard: polling, password and own-copy filters |
| `src/URLCommand.swift` | `jot://` link parsing |
| `src/NoteExporter.swift` | Markdown export with attachments |
| `src/ExtensionHost.swift` | Command extensions: loading, sandboxed JavaScriptCore runs, time limit |
| `src/ExtensionPrelude.swift` | The JavaScript API extensions are written against |
| `src/AppIntegrations.swift` | Wires the above into menus, the clipboard and URL handling |
| `src/NetworkDisclosure.swift` | The "everything that can reach the network" list in Settings |
| `src/WhatsNew.swift` | Release notes and when the "New in Jot" window shows |
| `src/WhatsNewWindow.swift` | That window |
| `tests/` | Logic tests, run by `./test.sh` |
| `tests/ui/` | Window harness, run by `./test-ui.sh` |
| `resources/Info.plist` | Bundle metadata |
| `resources/AppIcon.icns` | App icon, regenerated by `scripts/make-icon.swift` |
| `scripts/release.sh` | Builds and packages a release zip |
| `install.sh` | The curl-installable install path |

## Test isolation

`NotesManager`, `NoteStore`, `MathExpression`, `Checklist`, `CodeBlock`, `CodeFence`, `CodeHighlighter`, `OrderedList`, `ListMove`,
`GlobalSearch`, `LinkShrink`, and `Attachments` are deliberately free of
SwiftUI and AppKit, so every rule in them is covered by a dependency-free
test. The theme parser, glass tints, and celebration configuration touch
only colours and sounds, which behave headless, so they're tested too.
`./test.sh` runs about 5,900 checks total, that plus a UI-layer slice against real
`NSTextView` instances, in a few seconds.

## Build output

`Jot.app/` and `dist/` are build output and gitignored. `build.sh` deletes
and rebuilds the bundle every run, so a stale binary or signature can't
survive.
