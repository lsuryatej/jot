# Jot

A plain-text scratchpad for macOS. No Electron, no dependencies, no telemetry.

![platform](https://img.shields.io/badge/platform-macOS%2014%2B-black?logo=apple&logoColor=white)
![swift](https://img.shields.io/badge/Swift-AppKit%20%2B%20SwiftUI-orange?logo=swift&logoColor=white)
![dependencies](https://img.shields.io/badge/dependencies-zero-brightgreen)
![license](https://img.shields.io/github/license/lsuryatej/jot)
![download size](https://img.shields.io/badge/download-~2.3MB-blue)

Option+A summons a note from anywhere. It floats, docks to the menu bar, sits
in a screen-edge sidebar, or lives in the Dock. Every note is a Markdown file
in a folder you choose, with checklists, lists, headings, code blocks, themes,
inline math with totals, dates, unit and currency conversion, timers,
reminders, images, OCR, a command palette, notes tied to the app or website
you're in, a `jot` command for the terminal, and a 30-day Recently Deleted,
built on nothing but Swift, AppKit, and SwiftUI. No Xcode project, no package
manager, no runtime dependency: `swiftc` compiles it directly, about a 2.3 MB
download with zero non-system libraries linked in.

https://github.com/user-attachments/assets/ee0bb026-4726-4322-8937-3f7a50abe910

<sup>21 seconds: inline math, checklists, the Screen Edge sidebar, and timers.</sup>

## Contents

- [Install](#install)
- [Quick start](#quick-start)
- [Writing](#writing)
- [Formatting](#formatting)
- [Math & units](#math--units)
- [Timers & reminders](#timers--reminders)
- [Images](#images)
- [Notes & navigation](#notes--navigation)
- [Automation](#automation)
- [Display modes](#display-modes)
- [Appearance](#appearance)
- [Keyboard shortcuts](#keyboard-shortcuts)
- [Accessibility](#accessibility)
- [Privacy & permissions](#privacy--permissions)
- [Updating](#updating)
- [Building from source](#building-from-source)
- [Why this exists](#why-this-exists)

## Install

```bash
brew install lsuryatej/jot/jot
```

Or, without Homebrew:

```bash
curl -fsSL https://raw.githubusercontent.com/lsuryatej/jot/main/install.sh | bash
```

Both install a prebuilt, checksum-verified `Jot.app` to `/Applications` (or
`~/Applications` if that's not writable) and never ask for `sudo`.

Jot is ad-hoc signed, not notarized. There's no paid Apple Developer account
behind this project. Both install paths strip the quarantine flag before you
ever open the app (`install.sh` directly, the Homebrew cask via a
`postflight` step), so neither should trigger a Gatekeeper "Not Opened"
dialog. If you see one anyway, most likely from a copy that predates one of
these fixes, right-click the app → Open, or go to System Settings → Privacy
& Security → **Open Anyway**.

**Removing a Homebrew-installed copy:** use `brew uninstall --cask jot`, not
`rm -rf`. Deleting the app directly leaves Homebrew's own install receipt
pointing at a copy that no longer exists, and the next `brew install` reports
"already installed" and does nothing.

## Quick start

1. Press **Option+A** anywhere. The note appears; press it again to hide it.
2. Type. Everything saves as you go, there is no Save.
3. Try a calculation: `rent = 1240`, then `rent * 12` on the next line. The
   answer appears in the right margin.
4. Type `list` alone on the first line of a new note (**Cmd+N**) and every
   line below becomes a checkbox.
5. Type `5m timer` anywhere and a countdown starts.
6. Move between notes with **Cmd+Option+←/→** or a two-finger swipe.
7. Press **Cmd+K** to find any note or command by name.
8. Click the menu bar icon to show or hide Jot; right-click it for Settings,
   updates, and Quit. **Cmd+,** opens Settings while Jot is in front.

## Writing

Every note is a Markdown file on disk. Each feature below reads structure out of
what you typed and styles it on screen, but the file keeps exactly your
characters, so a note is still readable in `cat` and still renders as
markdown in Obsidian, Bear, or GitHub.

**Checklists.** Type `list` alone on the first line and the whole note
becomes a checklist. Every line below it turns into an item, and Return keeps
making more. Pasting multi-line text splits it into items, one per line.
Outside a list note, any `- [ ]` line is a checkbox too, and **Cmd+L** (or the
header's Checklist button) turns the current line or a whole selection into
items, then checks and unchecks them. Click a checkbox to toggle it,
Tab/Shift-Tab nest items, completed items dim and strike through. To
rearrange, drag an item by its checkbox, bullet or number, or press
**Ctrl+Cmd+↑/↓** with the caret in it; nested items move with their parent. The file
stays plain markdown (`- [ ]` / `- [x]`), so it renders as a real task list
elsewhere.

![A checklist on translucent paper, completed items struck through](docs/screenshots/checklist.png)

**Bulleted lists.** Start a line with `- ` and Return continues the bullet.
Return on an empty bullet ends the list instead of stacking markers. Only `-`
counts: `*` and `+` are already spent on emphasis and math.

**Ordered lists.** Type `1.` at the start of a line, anywhere in any note,
and it's a list item. Return continues it, `2.`, then `3.`, and Return on an
empty item ends the list. Only numbers count: `a.` and `iv.` are ordinary
text. Markers render bold beside their text. The file keeps exactly what
you typed; nothing is renumbered behind your back. The one exception is
moving an item: a list numbered in sequence is renumbered to stay in order.

![Numbered lists in a note](docs/screenshots/ordered-lists.png)

**Code notes.** Type `code` alone on the first line and the whole note
renders as monospaced code. Everything this app normally reads out of your
text stays switched off inside it: no checklists, no headings, no
highlights, no shrunk links, no math results, no timers or reminders. `==` is
an operator again, `# ` is a comment, and Tab inserts a tab. **Cmd+C** with
nothing selected copies the whole block, keyword line excluded, so you can
put the caret anywhere in it and paste the code straight out.

**Code blocks.** Put code between two lines of three backticks (or `~~~`),
anywhere in a note. It turns monospaced, nothing in it is read as Markdown,
math or a list, and Tab types a tab. Name a language after the first
backticks (`swift`, `js`, `python`, `json`, `html`, `css`, `sh`, `sql`, `go`,
`rust`, `c`, `java`, `kotlin`, `ruby`, `yaml`) to colour its keywords, strings,
numbers and comments. Until the closing line is there, it is ordinary text.

**Keywords.** `list`, `code`, `timer`, `pomodoro`, and `remind` are all
configurable in Settings → Notes & Timers. `list` and `code` only count when
they are the whole first line, so "listen to the podcast" stays an ordinary
note.

**Screenshot to text.** **Shift+Cmd+V** reads the image on your clipboard
with Apple's Vision framework and inserts the text it finds. Fully offline,
no cloud OCR service involved.

**Line tools.** Paste something messy, select it and press **Cmd+K**: sort the
lines, remove duplicates or blank lines, trim spaces, join lines, or change
case. Sorting, removing and trimming work on the whole note when nothing is
selected. Nested list items stay with their parent, numbered lists count on,
and code blocks, images and links are left alone. Each is one **Cmd+Z** to
undo. Sorting happens between blank lines and headings, which stay put.

**Moving and duplicating lines.** **Ctrl+Cmd+↑/↓** moves the current line or the
selected ones, and **Cmd+D** puts a copy below.

**Counts and totals.** A footer shows live word, character, and line counts,
and selecting text with two or more numbers in it shows their sum and
average. Select `rent $1,240.50 and food $310.25` and see the total without
leaving the note.

![The footer's live word/character/line count, on True Dark with a dot-grid guide](docs/screenshots/counts-footer.png)

## Formatting

Markers stay in the file and fold out of view on screen, leaving just the
styled text behind.

**Headings.** Start a line with `#` through `######` and a space, and it
renders as a heading, sized by its level. The hashes fold out of view. When
the first line is a heading, its text becomes the note's title. `#hashtag`
with no space stays ordinary text.

![Three heading levels above a body line, hashes folded out of view](docs/screenshots/headings.png)

**Bold, italic, and inline code.** `**bold**`, `*italic*` and `` `code` ``
render with their markers folded away. **Cmd+B** and **Cmd+I** write the
markers for you, on exactly what you selected: part of a bold phrase can be
unbolded, a selection that overlaps one extends it, and bold and italic
combine (`***both***`). A selection over several lines formats each line. With
no selection, a caret inside a styled phrase takes its markers off, inside a
plain word styles that word, and anywhere else drops an empty pair with the
caret between. If the markers can't express the result, nothing changes.
Each press is one Cmd+Z. Underscore emphasis
(`_like this_`) is deliberately left literal, so `some_var_name` never turns
italic halfway through.

**Highlights.** Select text and press **Shift+Cmd+H** (or the header's
Highlight button) to wrap it in `==like this==`, Obsidian's own highlighter
syntax, so it still renders as a real highlight wherever else the note ends
up. Press it again on highlighted text to strip the markers back off. With
nothing selected it drops an empty pair and puts the caret between them.

**Links.** A long URL collapses to just its domain, `example.com` instead of
the full `https://www.example.com/some/very/long/path?query=1`.
**Cmd+click** a link to open it in your browser (or mail client, for an email
address); only http, https and mailto links open. A plain click on a shortened
link expands it back to the full URL for editing, and it folds again once the
caret leaves it. The file always has the whole URL.

## Math & units

```
budget = 5000
budget * 1.2          → 6000
10 + 20%               → 12
20% of 50              → 10
5 km to miles          → 3.1069 mi
50 usd to inr           → 4385.96 inr
```

A recursive-descent parser evaluates the whole note top to bottom on every
keystroke. Results are drawn in the right margin and never touch the text.
Click one to copy it.

- **Operators:** `+ - * / ^` and parentheses, plus the words `plus` and
  `minus`. Numbers can carry thousands separators (`1,240.50`).
- **Variables:** `name = value` on one line is visible to every line below
  it. A variable alone on a line shows its value.
- **Percentages:** `20% of 50`, `50 + 20%`, `50 - 20%`, `20% on 50`,
  `20% off 50`.
- **Prose stays prose.** A line with no operator is left alone, even if it
  starts with a number, so "5 apples" never turns into a calculation.
- **Units** convert with `to`, `in`, or `as`, offline, from a fixed table:
  length (mm, cm, m, km, in, ft, yd, mi), mass (mg, g, kg, oz, lb), time (s,
  min, h, day, week), data (B, KB, MB, GB), and temperature (C, F, K). Spelled
  out names work too (`kilometers`, `pounds`). Adding mixed units keeps the
  left one: `5 km + 3 m` is 5.003 km.
- **Currency:** three-letter codes (`50 usd to eur`), and `$50` reads as US
  dollars. Live rates are off by default (see
  [Privacy](#privacy--permissions)); with them off, an explicit `to`
  conversion uses the last cached rate or a built-in snapshot. A sum that
  mixes currencies without live rates shows "rates off" in the margin
  instead of a number; click it to jump to the setting.
- **Totals:** a line that is only `total`, `sum`, `subtotal`, `average`,
  `avg`, `mean` or `count` (optionally ending in `:` or `=`) sums up the
  numbers above it, back to the previous blank line or total. Plain numbers
  count (`12`, `$40`, `3 km`), prose lines in between are skipped, and
  `total`, `avg` and `count` stacked under each other all describe the same
  group. A total typed after a blank line covers the group just above the
  gap. If you define a variable called `total`, your variable wins.
- **Tags:** put a `#tag` on lines anywhere in a note, `coffee 4.50 #food`,
  and `total #food` adds up the ones above it. `average` and `count` work too.
- **`prev`** is the result of the nearest line above that has one.
- **Durations:** `1:30 + 0:45` is `2:15`, in hours and minutes or
  `h:mm:ss`, and a column of them has a total.
- **Dates:** `days until 25 Dec`, `24 Dec 2026 + 3 weeks`, or one date minus
  another. A date alone on a line stays a date.
- **Time zones:** `3pm IST in New York`, `time in Tokyo`. Offline, from macOS's
  own zone data. `IST` means India.
- **Functions:** `sqrt`, `abs`, `round` (with an optional number of
  decimals, `round(2.345, 2)`), `floor`, `ceil`, `ln`, `log`, `min`, `max`,
  and the constant `pi`.

```
12.50
8.25
3

total                  → 23.75
avg                    → 7.9167
```

![Live currency conversion, result drawn in the right margin](docs/screenshots/currency-conversion.png)

## Timers & reminders

**Timers.** `5m timer`, `30s timer`, `2h timer`. A countdown chip appears in
the corner. A timer belongs to the note that started it, keeps running while
you move to other notes (the chip then names the note it belongs to), and
won't restart itself after firing. One timer runs at a time; starting
another takes over.

**Pomodoro.** `pomodoro 25/5` starts a work/break cycle: work minutes, then
break minutes. The chip says which half you're in ("Work" or "Break"), and
each phase fires the celebration before starting the next one automatically.
It keeps alternating for as long as the line stays in the note.

**Celebrations.** When a timer or Pomodoro phase ends you get a sound and,
if you want it, confetti: Cannons from the bottom corners, Rain from above,
or a single Burst, or Sound only. Eight system sounds to pick from. The
celebration never takes focus from what you're typing.

![A confetti burst celebrating a finished timer](docs/screenshots/timer.png)

**Reminders.** `remind 3pm`, `remind tomorrow 9am`, `remind fri at 10:30`,
`remind next monday noon`, or `remind in 20 minutes`. A reminder fires a real
macOS notification at that clock time, whether or not Jot is in front. Times
can be `3pm`, `3:30pm`, `15:30`, `noon`, or `midnight`; a bare `9` with no
am/pm is ignored rather than guessed at. A time that has already passed today
rolls to tomorrow. A toast confirms what was understood ("Reminder set for
Tomorrow at 9:00 AM"), so a typo shows up right away. Any number of reminders
can be pending, and deleting the line cancels its reminder. The first
reminder asks for notification permission.

## Images

Paste or drop an image and it stays an image, drawn inline in the note. The
picture is saved as a PNG in `Attachments/` beside your notes, and the text
keeps a markdown image reference pointing at that file, the same syntax
Obsidian uses, so a note with a picture in it is still something you can
read in `cat`. **Cmd+V** keeps a pasted image as an image; **Shift+Cmd+V**
reads the text out of it instead.

## Notes & navigation

**Global hotkey.** Option+A toggles the note from anywhere, rebindable in
Settings → General (or Shortcuts). Registered through Carbon's
`RegisterEventHotKey`, which needs no Accessibility permission and consumes
the keystroke, so it won't also type `å` into whatever app is in front.

**Many notes.** **Cmd+N** starts a new note. **Cmd+Option+→** and
**Cmd+Option+←** move to the next or previous note, the keyboard equivalent of
a two-finger swipe; moving past the last note starts a new one. With the
header hidden, a brief badge names the note you landed on. Blank notes are
tidied away as you move between notes.

**Command palette.** **Cmd+K** lists your recent notes and every command.
Type a few letters of either and press Return. If nothing matches, Return
starts a note with what you typed.

**Pinned notes.** Give a note a number from 1 to 9 under Pinned Notes, in the
right-click menu or the palette, and **Cmd+1** to **Cmd+9** opens it. Pinning
to a number that is taken moves it.

**Notes tied to what you are doing.** Tie a note to the app you came from, or
to the website or folder open in it, from the same menu ("Tie Note to
Xcode"). From then on the hotkey opens that note whenever you are there: the
website first, then the folder, then the app. Websites work with Safari,
Chrome, Edge, Brave, Arc and Vivaldi, by host name, so a note tied to
`github.com` opens on every page there. Safari doesn't tell other apps that a
window is private, so a private Safari window counts like any other. In
Firefox, tie the note to the app.

**Today's note.** Today's Note, in the palette, the menus or `jot://today`,
opens a note headed with the date, and makes it the first time each day.
Nothing is saved until you write in it.

**A fresh note after a while.** Off by default. Settings → General can have
the hotkey start a new note once Jot has been hidden for 5 minutes, 15
minutes or an hour.

**Reorder.** **Cmd+Option+↑** and **Cmd+Option+↓** walk the open note up or down
the list one slot at a time. In the Screen Edge sidebar, hover a card and
drag it by the grip in its corner; the stack parts around the drag and the
order you leave it in is the saved order.

**Find.** **Cmd+F** opens the real macOS find bar with match highlighting,
with **Cmd+G** / **Shift+Cmd+G** for next and previous and **Cmd+E** to use
the selection.

**Search every note.** **Shift+Cmd+F** searches all your notes at once, with
the match in bold. Up and Down move through the results, Return jumps to the
selected line, and Esc closes it.

**Delete and Recently Deleted.** **Shift+Cmd+Delete**, or Delete Note in a
note's right-click menu, removes the note, and **Cmd+Z** brings it straight
back. Deleted notes also wait in **Recently Deleted** for 30 days (7, 30, 90
days or forever, in Settings → Privacy & Sync), where one click puts a note
back in its old place. Find it in the menu bar icon's right-click menu, or
under File in Dock mode.

**Restore from Backup.** The same menus list Jot's dated backups with their
note counts. Restoring one saves your current notes first, as a "before a
restore" entry in the same list, so a restore can always be undone.

**Collect Clipboard.** **Shift+Cmd+K** turns the current note into an
inbox: everything you copy in other apps is added to it on its own line,
with a running count in the footer. Copying the same thing twice in a row
adds it once. Jot skips copies marked private (1Password and Bitwarden mark
theirs), copies made while a known password manager is the front app
(including Apple's Passwords app and Keychain Access, which don't mark
theirs), and its own copies. A password copied from somewhere Jot can't
recognise, such as a menu bar password manager it doesn't know, can still
be collected, so stop collecting before copying secrets. **Esc** or Shift+Cmd+K
again stops it.

**Export as Markdown.** Export Note or Export All Notes writes `.md` files
plus an `Attachments` folder for the images, which Obsidian opens as a vault
as is. Export never overwrites a file; a name already taken gets a number.

**Share.** The share button in the header sends the note's text to any macOS
share target: Mail, Messages, AirDrop, Notes, and so on.

**Apple Notes sync.** Off by default. Turn it on in Settings → Privacy & Sync
and each note is copied into a "Jot" folder in Apple Notes, one direction
only, with its images coming along. Nothing written there is read back. A
note you edit in Apple Notes, or that has something in it Jot can't write
(a table, a drawing, a native checklist), is left alone from then on, and Jot
says so once. Deleting a note in Jot never deletes it in Notes. One you delete
in Notes stays in Jot and is not sent again. In Dock mode the Jot menu also has
**Sync to Apple Notes** for an immediate push.

**Where notes live.** In `~/Library/Application Support/Jot/Notes`, one `.md`
file per note with images in `Attachments/` beside them. Edit them in any
editor and Jot picks the change up. What Markdown has no place for (order,
fonts, pins, ties) is in a hidden `.jot/index.json`; without it you lose
those, never text. If a note changes in Jot and outside it at the same
moment, both versions are kept.

Settings → Privacy & Sync has **Move Notes Folder…**, for a folder you'd
rather have in Documents or an Obsidian vault. Notes are copied and checked
before Jot switches, and the old folder stays. Outside the notes folder, in
`~/Library/Application Support/Jot`, are ten rotating dated backups
(`Backups/`), Recently Deleted (`trash.json`) and command extensions
(`Extensions/`). Settings are in `UserDefaults` under
`com.suryatejlalam.Jot`.

Updating from 1.7 or earlier moves your notes into the folder on first
launch, and keeps the old `notes.json` as it was. If you open an older Jot
after that, what you write there is added the next time the new one starts.

## Automation

**`jot://` links.** Raycast, Alfred, Shortcuts, or a plain `open` in
Terminal can drive Jot:

| Link | Does |
|---|---|
| `jot://new?text=…` | Start a new note, optionally with text |
| `jot://append?text=…` | Add a line to the current note |
| `jot://today?text=…` | Open today's note, optionally adding a line |
| `jot://search?q=…` | Open search across all notes |
| `jot://open?index=2` | Show the second note |
| `jot://show` / `jot://toggle` | Show Jot / show or hide it |

Add `x-success=` with a URL to be called back when the command finishes.
There is deliberately no link that deletes or overwrites anything.

**Command line.** Jot comes with a `jot` command that works on the notes
folder directly, whether or not Jot is open. Turn it on in Settings → General,
or run `/Applications/Jot.app/Contents/Helpers/jot install-cli`.

```
jot new "Call the bank"
pbpaste | jot new
jot add Groceries "- oat milk"
jot today "Shipped the build"
jot list
jot show Groceries
jot search milk
```

Name a note by its title, the start of it, its number in `jot list`, or its
id. If several fit, `jot` lists them and changes nothing. `--json` gives
output for scripts. Notes that are only in iCloud are downloaded first; if
that takes too long, `jot` says so instead of guessing. macOS has its own `jot`, which prints numbers; it stays
at `/usr/bin/jot`. To keep both, install Jot's under another name:
`jot install-cli ~/bin/jotnotes`.

**Command extensions.** Off by default. Turn them on in Settings → Privacy &
Sync, click **Open Extensions Folder**, and add a folder per extension with an
`extension.json` and an `index.js`:

```json
{"name": "shout", "version": "1.0.0", "dataScope": "line"}
```

```js
var ext = new Extension({name: "shout", version: "1.0.0"});
new Command({name: "shout", parameters: [new Parameter({type: "string", name: "text"})],
  type: "replaceLine", extension: ext,
  execute: function (p) {
    return new ReturnObject({status: "success", payload: this.getParsedParams(p)[0].toUpperCase() + "!"});
  }});
```

Then type `::shout(hello)` on a line and press **Cmd+Return**: the line
becomes `HELLO!`. Commands can replace the line, insert below it, or replace
the whole note. Each run gets a fresh JavaScriptCore sandbox with no
network or file access, sees only the line or note its manifest asks for,
and is stopped after one second.

## Display modes

Five modes, switchable live in Settings → General:

| Mode | Behaviour |
|---|---|
| Floating | Always on top, no Dock icon, never steals focus. |
| Menu Bar | Ordinary window level, toggled from the menu bar icon. |
| Menu Bar Dropdown | Drops down under the icon, hides when you click away. |
| Dock | Dock icon and app switcher entry, like a normal app. |
| Screen Edge | A sidebar docked to the left or right screen edge, holding every note as its own card. |

**Screen Edge** reveals itself when you rest the cursor against that edge or
click the bar that sits there, and slides away when the pointer leaves. A
hover reveal never takes the keyboard from the app you're in; click into a
card to type. Each card has its own delete button (Cmd+Z brings the note
back), a grip to reorder it, and a handle to resize it (double-click the
handle to fit the card to its content); a button at the top adds a note. The sidebar's width and side are in
Settings.

![The Screen Edge sidebar, holding a checklist, a math note, and a currency conversion as separate cards](docs/screenshots/screen-edge.png)

## Appearance

**Papers.** Six surfaces: Frosted, Glass, Solid, True Dark, Cream, and
White. The translucent ones follow the system's light or dark mode and take
an optional colour tint (graphite, amber, rose, moss, indigo), previewed on
their picker entries. The opaque papers bring their own ink colours rather
than following the system mode, so True Dark stays dark in daylight and White
stays white at night. Text, secondary labels, and accent-coloured marks are
held to readable contrast on every paper.

![A note under a purple glass tint, one of five colour washes over the translucent papers](docs/screenshots/glass-tint.png)

**Guides.** Optional writing guides under the text, dot grid or square
grid, drawn to follow your font and line spacing.

**Highlight current line.** Off by default. Turn it on in Settings →
Appearance and a faint band sits behind the line the caret is on, every
wrapped part of it, so the caret is easy to find in a long paragraph. It
hides while you have a selection.

**Header and footer.** The header shows "Note N of M", the Checklist and
Highlight buttons, this note's font and size, and Share. The footer shows the
counts. Hide either in Settings, or both at once with **Cmd+/**, down to
nothing but text on paper.

**Typography, per note.** Eight curated system fonts (SF Mono, SF Pro, New
York, SF Rounded, Menlo, Monaco, American Typewriter, Helvetica Neue) plus a
size, set independently for whichever note you have open, so switching one
note to a serif for reading doesn't drag every other note along with it.
Reachable from the header's font menu and size stepper, or Settings →
Typography, which also holds a separate "Default for new notes" pair. Letter
spacing and line spacing are app-wide. Curated rather than the system Font
Panel on purpose: every feature here repaints font attributes across the
whole note on every keystroke, so a per-character pick from Font Book would
look like it worked and then vanish on the next edit.

**Theme notes.** Type `theme` alone on a note's first line and that note
becomes a theme for the whole app, live as you type:

```
theme
paper: #223038
ink: #e8e4d8
accent: #7cc4ff
size: 14
guides: dots
```

One `key: value` pair per line: `paper` (a hex; the chrome, cards and ink
derive from it), `tint` (a named wash for the translucent papers instead),
`ink`, `accent` (a hex for math results, checked items and links, in place of
your system accent), `font`, `size`, `spacing` (line height), `tracking`
(letter spacing), and `guides` (`dots`, `grid`, or `none`). An accent too
faint to read on the paper is darkened (or lightened, on a dark paper) until
it reaches 4.5:1, 7:1 under Increase Contrast, keeping its hue. Anything unrecognised is ignored
rather than rejected, so prose can sit among the settings as commentary. The
theme exists only while its note does: edit it like any other text, delete
it and the app falls back to your Settings. When several notes are themes,
the bottom-most one wins. Nothing separate is saved anywhere.

![The Appearance settings pane](docs/screenshots/appearance-settings.png)

*(Screenshot predates the Settings redesign: Settings now splits into
General, Appearance, Typography, Notes & Timers, Shortcuts, and Privacy &
Sync panes rather than one long scroll.)*

## Keyboard shortcuts

Settings → Shortcuts lists these too.

| Shortcut | Action |
|---|---|
| **Option+A** (configurable) | Show or hide Jot from anywhere on macOS |
| **Cmd+K** | Command palette: find a note or a command |
| **Cmd+N** | New note |
| **Cmd+1** to **Cmd+9** | Open a pinned note |
| **Cmd+Option+→** / **Cmd+Option+←** | Next / previous note |
| **Cmd+Option+↑** / **Cmd+Option+↓** | Move the current note up / down the list |
| **Shift+Cmd+Delete** | Delete the current note (Cmd+Z brings it back) |
| **Cmd+W** | Close the frontmost window: hides the note, or closes Settings |
| **Cmd+L** | Toggle the checkbox on the current line, or every line selected |
| **Tab** / **Shift+Tab** | Nest / un-nest a checklist item |
| **Ctrl+Cmd+↑** / **Ctrl+Cmd+↓** | Move the line or selected lines up / down; a list item moves within its list, its nested items with it |
| **Cmd+D** | Duplicate the line or selected lines |
| **Cmd+B** / **Cmd+I** | Bold / italicise the selection or the word at the caret, again to remove |
| **Cmd+=** (or **Cmd++**) / **Cmd+-** / **Cmd+0** | Bigger / smaller / actual text size: the current note's own size, or every card's in Screen Edge |
| **Shift+Cmd+H** | Highlight the selection, or start one at the caret, again to remove |
| **Shift+Cmd+V** | Read the clipboard image as text (OCR) instead of pasting it |
| **Shift+Cmd+K** | Start or stop collecting the clipboard into the current note (Esc also stops) |
| **Cmd+Return** | Run the `::command` extension on the current line |
| **Cmd+C** (nothing selected, in a `code` note) | Copy the whole code block |
| **Cmd+F** | Find in the current note |
| **Cmd+G** / **Shift+Cmd+G** | Find next / previous |
| **Cmd+E** | Use the selection for find |
| **Shift+Cmd+F** | Search every note |
| **Cmd+/** | Toggle the header and footer together |
| **Ctrl+Cmd+F** | Enter or exit full screen (Dock and Menu Bar modes) |
| **Cmd+M** | Minimize (Dock mode) |
| **Cmd+,** | Settings |
| **Cmd+H** | Hide Jot |
| **Cmd+Q** | Quit |
| Cmd+click a link | Open it (http, https and mailto only) |
| Click a shortened link | Expand it to the full URL for editing |
| Two-finger swipe | Next / previous note (single-note display modes) |

Cut, Copy, Paste, Select All, Undo and Redo are the standard
Cmd+X/C/V/A/Z/Shift+Cmd+Z you'd expect anywhere on macOS.

The menu bar only shows in Dock mode. Everywhere else, right-click in a note
for Bold, Italic, Bigger, Smaller, Pinned Notes, Tie Note, Move Note Up/Down
and Delete Note, and right-click the menu bar icon for New Note, Delete Note,
Today's Note, Pinned Notes, Tie Note, Collect Clipboard, Export, Recently Deleted, Restore from Backup, Check for Updates, Settings
and Quit.

## Accessibility

**VoiceOver.**

- Math results, which are only drawn in the margin, are spoken. When the
  result on the caret's line changes and your typing pauses, VoiceOver
  announces it ("equals 48"). Only the caret's line, so editing a variable
  doesn't read out every line below it.
- On a line with a result, the actions menu (VO-Cmd-Space) can copy it.
- A **Results** rotor (VO-U, then arrow to Results) steps through every line
  with a result, reading "line 4 equals 48" and moving the VoiceOver cursor
  there. Type in the rotor to filter by value.
- An image in a note reads as the single word "Image", not its file path.
- Icon buttons are labelled: Share note, New note, Delete note, Reorder note,
  Resize note, Close search. Screen Edge cards read as "Note 2 of 5" and
  offer a Delete note action; the timer chip reads as one sentence ("Pomodoro
  work, 12:34 remaining"); search results read their note and snippet.

**Reduce Motion.** The Screen Edge sidebar fades in place instead of
sliding; the swipe badge and reminder toast fade instead of dropping in;
reorders and jumps to a search match happen without animating, and a dragged
card no longer shrinks. Timer confetti still plays, since it is something you
picked; choose **Sound only** in Settings → Notes & Timers to turn it off.

**Increase Contrast.** Hairlines around the window and cards strengthen, the
decorative lit edge and tint wash step aside, and secondary text and the
accent colour used for math results and checked items darken (or lighten, on
dark papers) further. The accent keeps your system accent's hue on Frosted,
Glass, Solid, White and Cream, adjusted to at least 4.5:1 against the paper
normally and 7:1 under Increase Contrast.

## Privacy & permissions

By default, Jot's only network request is **one anonymous update check a
day**. The only two things that can ever leave your machine, both toggleable
in Settings → Privacy & Sync:

- **Live currency rates**, off by default. On, it's one request a day to a
  public, key-free exchange-rate API. Nothing about you or your notes is in
  the request.
- **Update checks**, on by default. A stale copy silently missing bug fixes
  is a worse outcome than one anonymous GET a day to GitHub's public releases
  API. Turn it off in Settings if you'd rather not.

Nothing else. No analytics, no crash reporting, no identifiers. Settings →
Privacy & Sync lists everything in Jot that can reach the network, and a
test fails if the code gains a network call that list doesn't mention.
Command extensions run with no network or file access at all.

Permissions macOS may ask for, each only when you use the feature:

- **Notifications**, the first time you type a `remind` line.
- **Automation (Notes)**, the first time Apple Notes sync runs. It talks to
  Notes.app locally via AppleScript and never touches the network.
- **Automation (your browser, or Finder)**, the first time you tie a note to a
  website or a folder. After that Jot asks which one is open when you press
  the hotkey, and only if some note is tied to one. Only the host name or the
  folder is kept, in your notes folder.

The global hotkey needs no Accessibility permission, and OCR runs on device.

![Timer celebration picker, both network-facing toggles, and the Apple Notes sync toggle](docs/screenshots/privacy-settings.png)

## Updating

With update checks on, Jot looks at GitHub once a day. When a newer release
exists, the menu bar icon's right-click menu shows **Update Available**;
otherwise it offers **Check for Updates…** to look right now.

- **Installed with Homebrew:** choosing the update runs `brew upgrade` for
  you and relaunches into the new version. `brew upgrade jot` from a terminal
  works too.
- **Installed with `install.sh`:** Jot won't replace itself; it offers to
  open the GitHub releases page so you can download the new version. Running
  the install command again also updates in place.

The first launch after a feature update (2.0, 2.1, not 2.0.1) shows a short
"New in Jot" window listing what changed, including any feature update you
skipped. A fresh install doesn't show it.

## Building from source

```bash
git clone https://github.com/lsuryatej/jot.git
cd jot
./build.sh && open Jot.app
```

```bash
./test.sh      # logic tests, no Xcode project, no simulator, just swiftc
./test-ui.sh   # opt-in: real windows, real clicks, real SwiftUI
```

`./test.sh` is the one you run constantly. It compiles the logic layer and
finishes in seconds. `./test-ui.sh` is separate because it brings up a real
`NSApplication` and real windows, sends real mouse events through AppKit
hit-testing into real SwiftUI buttons, and reads the result back out of the
rendered pixels. That catches the layout and live-interaction bugs the fast
suite structurally cannot see, and it costs seconds per run, so it stays out
of the default suite. Still swiftc only, still no dependencies.

**Xcode is required**, not just the Command Line Tools. The macOS 27 beta CLT
ships a `swiftc` that can't read its own SDK. Xcode bundles a matched
toolchain and SDK pair, so `build.sh` locates one explicitly (checking
`/Applications/Xcode-beta.app`, then `/Applications/Xcode.app`) instead of
trusting `xcode-select`. On a non-beta macOS this constraint likely doesn't
apply at all, a normal Xcode install should just work.

### Continuous verification

Both install paths above are checked by CI, not just by hand. Every release
in [`release.yml`](.github/workflows/release.yml):

- refuses to build if the tag and `Info.plist` versions disagree,
- **`bump-homebrew-cask`** points the
  [Homebrew tap](https://github.com/lsuryatej/homebrew-jot) at the new
  version and checksum, so the in-app updater's `brew upgrade` can see it,
  and the GitHub release itself stays unpublished until this succeeds, so a
  failed tap bump can't leave a public release the updater can't install,
- **`smoke-test-install-sh`** and **`smoke-test-brew`** each install the
  published release on a fresh runner, the way a user would, and check the
  version, the ad-hoc signature, and that the app is not quarantined.

[`brew-smoke-test.yml`](.github/workflows/brew-smoke-test.yml) repeats the
Homebrew check daily and fails if the cask installs anything older than the
latest release.

Both ran through a genuinely fresh machine before the quarantine fix was
trusted, not just the machine it was written on.

File-by-file layout, what's tested where, and build-output details live in
[ARCHITECTURE.md](ARCHITECTURE.md).

## Why this exists

Most "quick note" apps on macOS are either a $5-59 indie tool (Antinote,
Numi, Soulver) or a full Electron shell burning 150MB+ before you've typed a
word. Jot does the scratchpad basics, math that works, images you can drop
in, quick recall, in a download of about 2.3 MB.

### How it compares

Prices and feature lists as of October 2026, read off each app's own site.
All three are solid, well-made tools, this is just what you get for free with
Jot versus what they charge for.

| | **Jot** | [Antinote](https://antinote.io/) | [Numi](https://numi.app/) | [Soulver 4](https://soulver.app/) |
|---|---|---|---|---|
| Price | Free, open source | $5 one-time | Free; $29.99 unlocks unlimited notes + iCloud | $59 one-time (+ optional data subscription) |
| Size | ~2.3 MB download, zero dependencies | Closed | Closed | ~18 MB download, closed |
| Inline math with variables | Yes | Yes | Yes | Yes |
| Unit conversion | Yes, offline | Yes | Yes | Yes |
| Currency conversion | Yes, opt-in live rates | Yes, live rates, incl. crypto | Yes, live rates, incl. crypto | Yes, live by default |
| Checklists | Yes | Yes | No | No |
| Images pasted inline | Yes | No (images become OCR text) | No | No |
| Screenshot to text (OCR) | Yes, offline | Yes, offline | No | No |
| Display modes | 5: floating, dock, menu bar, dropdown, screen edge | 3: dock, menu bar, dropdown | Window | Window |
| Search across all notes | Yes | Yes | N/A | Yes |
| Long links collapse to their domain | Yes | Yes | N/A | N/A |
| Sync across devices | No | Optional iCloud; iOS app in development | iCloud, paid | iCloud; iPhone and iPad apps |
| Scripting / themes | Opt-in JS command extensions (sandboxed, no network), `jot://` URL scheme, `jot` command line; themes (notes) | JS extensions, URL schemes, CLI, Shortcuts; themes | JS plugins, CLI, Alfred | CLI, URL schemes, Automator |
| Apple Notes / export | One-way Apple Notes sync, opt-in; Markdown export (Obsidian-ready) | One-click export (also Obsidian, Bear) | No | No |
| Network requests | One daily update check (can be turned off); live rates opt-in | Rates, update checks, iCloud; each has its own switch | Live rates; iCloud if paid | Live data on by default |
| Platforms | macOS | macOS | macOS, Windows, Linux | macOS, iPhone, iPad |
| Source | Open, MIT | Closed | App closed; CLI and plugins on GitHub | Closed |

Jot doesn't beat any of these on every axis. Against Antinote specifically:
no sync across devices, no export to Bear, and a smaller extension system
(no network access, no command autocomplete, no catalog). Antinote is also a mature, several-year-old product; Jot is new. What
Jot gives you instead is free and open source, images that stay images
inline, five display modes including a screen-edge sidebar, sync into Apple
Notes rather than a one-off export, and a zero-telemetry stance:
one anonymous update check a day that you can turn off, live rates opt-in.

### Not done yet

- No sync across devices.
- Apple Notes sync is one-way, nothing written there is read back.
- iCloud Drive as the notes folder hasn't been tested yet.
- The build targets `arm64` only.

## License

[MIT](LICENSE)
