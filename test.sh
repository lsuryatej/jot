#!/bin/bash
set -euo pipefail

# NotesManager and NoteStore carry the app's real logic and are free of SwiftUI,
# so they compile straight into a test executable with swiftc. No Xcode project
# and no SwiftPM manifest needed, matching how build.sh works.

find_developer_dir() {
    for candidate in \
        "/Applications/Xcode-beta.app/Contents/Developer" \
        "/Applications/Xcode.app/Contents/Developer" \
        "$HOME/Downloads/Xcode-beta.app/Contents/Developer"
    do
        [ -x "$candidate/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc" ] && echo "$candidate" && return 0
    done
    return 1
}

DEVELOPER_DIR="$(find_developer_dir)" || {
    echo "error: no Xcode toolchain found." >&2
    exit 1
}

SWIFTC="$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
SDK="$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
OUT="$(mktemp -d)/NotesManagerTests"

# cli/main.swift is left out: it and tests/main.swift cannot both be the start of
# one program. tests/cli-check.sh runs the tool itself, once build.sh has made it.

# One object file per source, compiled several at a time, then linked. Handing
# swiftc everything in one go used a single core for most of the run.
FILES=(
    src/Note.swift
    src/NoteContext.swift
    src/ContextNotes.swift
    src/ContextReader.swift
    src/TiedNotes.swift
    src/NoteViewState.swift
    src/NoteFont.swift
    src/Headings.swift
    src/Highlight.swift
    src/Emphasis.swift
    src/GlobalSearch.swift
    src/GlobalSearchView.swift
    src/LinkShrink.swift
    src/ImageReference.swift
    src/Attachments.swift
    src/NotesSyncEngine.swift
    src/AppleNotesLibrary.swift
    src/AppleNotesSync.swift
    src/TextRecognition.swift
    src/Units.swift
    src/CurrencyRates.swift
    src/DateMath.swift
    src/TimeZones.swift
    src/MathTags.swift
    src/MathExpression.swift
    src/UpdateChecker.swift
    src/NoteLibrary.swift
    src/FolderWatcher.swift
    src/NoteStore.swift
    src/CommandLink.swift
    src/Trash.swift
    src/ClipboardCollector.swift
    src/URLCommand.swift
    src/NetworkDisclosure.swift
    src/NoteExporter.swift
    src/ExtensionPrelude.swift
    src/ExtensionHost.swift
    src/ReminderDirective.swift
    src/ReminderScheduler.swift
    src/PinnedNotes.swift
    src/DailyNote.swift
    src/FreshNote.swift
    src/NotesManager.swift
    src/TextStatistics.swift
    src/Checklist.swift
    src/CodeBlock.swift
    src/CodeFence.swift
    src/CodeHighlighter.swift
    src/OrderedList.swift
    src/ListMove.swift
    src/LineTools.swift
    src/KeyCombo.swift
    src/SettingsManager.swift
    src/GlassTint.swift
    src/ThemeNote.swift
    src/Celebration.swift
    src/Motion.swift
    src/EdgeReveal.swift
    src/SwipeNavigation.swift
    src/TextHeightBackgroundLayoutManager.swift
    src/ChecklistTextView.swift
    src/EditorFormatting.swift
    src/EditorInput.swift
    src/EditorCodeBlocks.swift
    src/EditorFences.swift
    src/EditorLists.swift
    src/EditorLines.swift
    src/EditorMouse.swift
    src/EditorDrawing.swift
    src/EditorCurrentLine.swift
    src/EditorImages.swift
    src/EditorImageEditing.swift
    src/EditorMath.swift
    src/EditorLinks.swift
    src/EditorFolding.swift
    src/EditorStyling.swift
    src/PlainTextEditor.swift
    src/EditorAccessibility.swift
    src/EdgeStackView.swift
    src/EdgeTrigger.swift
    src/PreferencesView.swift
    src/SettingsWindow.swift
    src/MainMenu.swift
    src/UndoRouter.swift
    src/EditorContextMenu.swift
    src/AppIntegrations.swift
    src/CommandPalette.swift
    src/CommandPaletteCatalogue.swift
    src/CommandPaletteView.swift
    src/NoteMenus.swift
    src/MenuCommands.swift
    src/NotesFolderPanel.swift
    tests/NotesManagerTests.swift
    tests/ReminderDirectiveTests.swift
    tests/ResizableCardTests.swift
    tests/UpdateCheckerTests.swift
    tests/ImageMarkdownVisibilityTests.swift
    tests/ImageLineLayoutTests.swift
    tests/GlassTintTests.swift
    tests/ThemeNoteTests.swift
    tests/CelebrationTests.swift
    tests/InteractionTests.swift
    tests/OrderedListTests.swift
    tests/BulletListTests.swift
    tests/UILayerTests.swift
    tests/HighlightTests.swift
    tests/EmphasisTests.swift
    tests/EmphasisWiringTests.swift
    tests/PerNoteFontTests.swift
    tests/CodeBlockTests.swift
    tests/CodeFenceTests.swift
    tests/MathCopyTests.swift
    tests/CoverageGapTests.swift
    tests/FoldedMarkerLayoutTests.swift
    tests/FormattingShortcutTests.swift
    tests/LinkClickTests.swift
    tests/BoldWeightTests.swift
    tests/SelectionResidueTests.swift
    tests/HeadingBoldTests.swift
    tests/AppearanceContrastTests.swift
    tests/AccentInkTests.swift
    tests/MotionTests.swift
    tests/EdgeRevealTests.swift
    tests/VoiceOverTests.swift
    tests/ModifierMaskTests.swift
    tests/ListMoveTests.swift
    tests/LineToolsTests.swift
    tests/LineToolsWiringTests.swift
    tests/NoteViewStateTests.swift
    tests/FontFallbackTests.swift
    tests/SettingsWindowLogicTests.swift
    tests/MainMenuTests.swift
    tests/DeleteNoteUndoTests.swift
    tests/TextSizeTests.swift
    tests/ContextMenuTests.swift
    tests/GlobalSearchKeyboardTests.swift
    tests/ThemeAccentTests.swift
    tests/CurrentLineHighlightTests.swift
    tests/EdgeStackTests.swift
    tests/EdgeTriggerTests.swift
    tests/TrashTests.swift
    tests/TrashWiringTests.swift
    tests/ClipboardCollectorTests.swift
    tests/URLCommandTests.swift
    tests/NoteExporterTests.swift
    tests/ExtensionHostTests.swift
    tests/MathAggregateTests.swift
    tests/MathTimeTests.swift
    tests/MathTagTests.swift
    tests/LongNoteTests.swift
    tests/NetworkDisclosureTests.swift
    tests/BackupRestoreTests.swift
    tests/WhatsNewTests.swift
    tests/ReviewFixTests.swift
    tests/ContextNotesTests.swift
    tests/CommandPaletteTests.swift
    tests/NoteMenusTests.swift
    tests/NoteLibraryTests.swift
    tests/NoteStorageTests.swift
    tests/FakeNotes.swift
    tests/AppleNotesSyncTests.swift
    tests/PinnedNotesTests.swift
    tests/DailyNoteTests.swift
    tests/FreshNoteTests.swift
    tests/SyncEditTests.swift
    cli/NotesFolder.swift
    cli/Commands.swift
    tests/CommandLineTests.swift
    src/WhatsNew.swift
    tests/main.swift
)

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OBJECTS="$(dirname "$OUT")/objects"
mkdir -p "$OBJECTS"
trap 'rm -rf "$(dirname "$OUT")"' EXIT
FLAGS=(-sdk "$SDK" -target arm64-apple-macos14.0 -module-name NotesManagerTests)
(
    cd "$OBJECTS"
    "$SWIFTC" "${FLAGS[@]}" -c -enable-batch-mode -j "${JOT_TEST_JOBS:-4}" "${FILES[@]/#/$ROOT/}"
)
"$SWIFTC" "${FLAGS[@]}" "$OBJECTS"/*.o -o "$OUT"

"$OUT"
