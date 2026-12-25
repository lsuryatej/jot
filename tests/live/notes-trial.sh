#!/bin/bash
set -euo pipefail

# Tries Apple Notes sync on the real Notes app, with throwaway notes.
#
#   tests/live/notes-trial.sh --rehearse    against a stand-in; Notes is not touched
#   tests/live/notes-trial.sh --real-notes  against Notes
#
# With --real-notes it makes a folder called "Jot Sync Trial" in the default
# Notes account, which may be iCloud, and up to 15 notes in it, all titled
# "Trial ..." or "Conflict: Trial ...". It stops at once if that folder exists.
# At the end it deletes the notes in that folder that it made, which moves
# them to Recently Deleted, and then the folder if nothing else is in it.
#
# It lists the names of your Notes folders to find its own. It does not read
# any note outside that folder, and does not touch Jot's notes or settings.
# macOS will ask to let your terminal control Notes. To take that back, see
# System Settings > Privacy & Security > Automation.
#
# Not part of test.sh, and must never be.

case "${1:-}" in
    --rehearse|--real-notes) ;;
    *) sed -n '4,20p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
for DEVELOPER_DIR in "/Applications/Xcode-beta.app/Contents/Developer" "/Applications/Xcode.app/Contents/Developer" \
    "$HOME/Downloads/Xcode-beta.app/Contents/Developer"; do
    [ -x "$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc" ] && break
done
# The same sources test.sh compiles, so this cannot fall behind them.
SOURCES=()
while IFS= read -r file; do SOURCES+=("$ROOT/$file"); done \
    < <(sed -n '/^FILES=(/,/^)/p' "$ROOT/test.sh" | grep -oE 'src/[A-Za-z]+\.swift')
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

"$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc" \
    -sdk "$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk" -target arm64-apple-macos14.0 \
    "${SOURCES[@]}" \
    "$ROOT"/tests/FakeNotes.swift "$ROOT"/tests/live/main.swift -o "$OUT/trial"
"$OUT/trial" "$1"
