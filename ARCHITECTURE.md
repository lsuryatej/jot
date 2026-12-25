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
| `src/DateMath.swift` | Durations and dates in math |
| `src/TimeZones.swift` | `3pm IST in New York` |
| `src/MathTags.swift` | `total #food` |
| `src/CurrencyRates.swift` | Opt-in live exchange rates, cached |
| `src/UpdateChecker.swift` | Opt-out GitHub release check |
| `src/TextStatistics.swift` | Word counts and selection sum/average |
| `src/Checklist.swift` | Checklist parsing, rewriting, and list mode |
| `src/CodeBlock.swift` | Code-block keyword matching and the copyable body |
| `src/CodeFence.swift` | Finding fenced code blocks, and blanking them out for every other parser |
| `src/CodeHighlighter.swift` | Comments, strings, numbers and keywords in fenced code, per language |
| `src/Emphasis.swift` | Bold, italic and inline-code spans, and toggling them |
| `src/Highlight.swift` | `==highlight==` spans |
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
| `src/NoteFont.swift` | The fonts a note can be set in |
| `src/NoteContext.swift` | What a note can be tied to: an app, website or folder |
| `src/ContextNotes.swift` | Rules for ties: what counts as the same place, and which note fits it |
| `src/ContextReader.swift` | Which app the user came from, and asking a browser or Finder what is open |
| `src/TiedNotes.swift` | Tying notes, and the 150 ms lookup behind the hotkey |
| `src/PinnedNotes.swift` | Cmd+1 to 9, and the rule that a pin, tie or day belongs to one note |
| `src/DailyNote.swift` | Today's note: its key and heading, shared with the command-line tool |
| `src/FreshNote.swift` | When the hotkey starts a new note after a while away |
| `src/NoteMenus.swift` | The Pinned Notes and Tie Note submenus and their palette commands |
| `src/CommandPalette.swift` | Cmd+K: matching, ranking, recents |
| `src/CommandPaletteCatalogue.swift` | Every command as data, checked against the real menus by a test |
| `src/CommandPaletteView.swift` | The palette's overlay |
| `src/MenuCommands.swift` | Runs the menus' own items from the palette |
| `src/AppCommands.swift` | App-delegate commands: the palette, the hotkey, opening notes |
| `src/NoteViewState.swift` | Each note's caret and scroll, remembered for the session |
| `src/GlobalSearch.swift` | Cross-note search, matching every note's text directly |
| `src/GlobalSearchView.swift` | The Cmd+Shift+F overlay |
| `src/LinkShrink.swift` | Finds long URLs and the domain worth keeping visible |
| `src/Attachments.swift` | Inline image storage and markdown references |
| `src/ImageReference.swift` | Finding image references in text |
| `src/ReminderDirective.swift` | Reading `remind 3pm` lines |
| `src/ReminderScheduler.swift` | The notifications for them |
| `src/TextRecognition.swift` | Vision-backed screenshot to text |
| `src/AppleNotesSync.swift` | Runs one Apple Notes sync, and what it remembers between them |
| `src/NotesSyncEngine.swift` | The rules: what to copy which way, and which notes never to write to |
| `src/AppleNotesLibrary.swift` | Talking to Notes.app |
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
| `src/NoteStore.swift` | Where notes are kept: the folder's location, backups, migrations, unsaved text |
| `src/NoteLibrary.swift` | The folder itself: one `.md` per note, `.jot/index.json`, conflicts, the lock |
| `src/FolderWatcher.swift` | Notices changes made outside Jot |
| `src/NotesFolderPanel.swift` | Choosing or moving the notes folder |
| `src/CommandLink.swift` | Linking the `jot` command into a terminal's path |
| `cli/` | The `jot` command, built from the storage files above and nothing with a window |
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
| `tests/cli-check.sh` | The built `jot` command, and it and the app writing at once |
| `tests/live/` | Tries Apple Notes sync against the real app. By hand only |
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
