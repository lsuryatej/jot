# Line tools and line keys

2026-12-31. Status: approved the same day, built on `feature/line-tools`.

## Why

People paste rough text into Jot (lists, logs, copied tables) and then have to
tidy it by hand or in another app. Notepad++ users know these as the Line
Operations menu, and Ctrl+D. Jot should do the common ones without getting any
busier to look at.

## Goals

- Clean up pasted text without leaving the note.
- Every command is one undo step, and never damages an image, a code block or a
  nested list.
- No new buttons, settings or right-click items.

## Non-goals

Tabs, macros, file compare, code folding, encodings, regular-expression
replace, and typing in several places at once.

## What the user gets

### In Cmd+K, and Edit > Lines in Dock mode

| Command | Does |
|---|---|
| Sort Lines A to Z | Ignores case; `item 2` comes before `item 10` |
| Sort Lines Z to A | The same, reversed |
| Remove Duplicate Lines | Keeps the first of each |
| Remove Blank Lines | |
| Trim Spaces | At both ends of each line; list indentation stays |
| Join Lines | Puts one space between them and drops the list markers of the joined lines |
| UPPERCASE, lowercase, Title Case | |
| Duplicate Line | Also Cmd+D |
| Move Line Up, Move Line Down | Also Ctrl+Cmd+Up/Down |

### What each command works on

- **Sort, remove, trim:** the selected lines. A partly selected line counts as
  whole. With nothing selected, the whole note.
- **Join:** the selected lines. With nothing selected, this line and the next.
- **Case:** exactly the selected characters. With nothing selected, the word at
  the caret, as Cmd+B does.
- **Duplicate, move:** the selected lines, or the caret's line.

Sort, remove and trim show a short message, such as "Removed 4 duplicate lines"
or "Already sorted". When nothing changes, no undo step is added. The result
stays selected if there was a selection.

### Keys

- **Ctrl+Cmd+Up/Down** moves any line. Inside a list it works as it does today:
  the item moves with its nested items and stops at the end of its list. An
  ordinary line steps over a whole list item or code block, never into one.
- **Cmd+D** puts a copy below and moves the caret to it, in the same column. A
  list item is copied with its nested items, and a list numbered in sequence is
  renumbered.

## Edge cases

- **`list` or `code` on the first line** stays first: no command moves or
  changes it, and nothing moves above it. With nothing selected, a heading on
  the first line stays first too.
- **Nested items** travel with their parent when sorting. Items sort by their
  text, not their checkbox or number, and lists numbered in sequence are
  renumbered. A checked and an unchecked copy are not duplicates.
- **Blank lines** split the text into blocks, and each block sorts on its own.
  Headings, rules (`---`) and code blocks do the same and stay where they are,
  and list items are never mixed with the lines around them. (Decided while
  building: sorting `# Fruit` or a code block in among the lines helps nobody.)
- **Fenced code** moves as one piece with the keys, and its contents are left alone. If the
  selection is wholly inside a fence, or the note is a `code` note, lines are
  treated as plain text and Trim Spaces keeps leading spaces.
- **Images and links:** case commands skip image references, links and inline
  code. Join is unavailable when the selection has an image or a fence in it.
- **Timers:** reordering, copying or recasing a line never starts a timer.
  Today a different timer line becoming the first one would start it.
  Reminders are safe already: the same line twice is one reminder.
- **Math** recalculates in the new order, so sorting lines that use `prev`, or
  variables set above them, can change answers. Cmd+Z undoes it.
- **Screen Edge mode:** the card that had the keyboard before Cmd+K.
- **Find bar or another field focused:** Cmd+D and Ctrl+Cmd+Up/Down do nothing
  to the note.

## Approaches

1. **Built in, next to the list-moving code (chosen).** A new `LineTools.swift`
   with no AppKit in it returns one text replacement, as `ListMove` does. It is
   easy to test, and reuses the rules for nesting and fences.
2. **Ship them as command extensions.** Less app code, but extensions are off by
   default, work on a typed `::command` and cannot see the selection.
3. **A toolbar or right-click submenu.** Easier to stumble on, but adds clutter
   to an app whose point is having little of it.

## Building it

Order: `LineTools` and its tests; the editor and the two keys; the palette,
Edit > Lines and Settings > Shortcuts; the timer guard; README.

Done means: unit tests for every command and edge case above, window tests for
both keys, the palette and undo, all existing tests passing, and a look at the
real app in normal and Screen Edge modes. Ships as 2.1.
