#!/bin/bash
set -uo pipefail

# Runs the built `jot` the way a person would, against a temporary folder, and
# then several of them at once beside a stand-in for the running app. Run
# ./build.sh first, or give the path of another build.
#
#   tests/cli-check.sh [path/to/jot]

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOL="${1:-$ROOT/Jot.app/Contents/Helpers/jot}"
[ -x "$TOOL" ] || { echo "error: no tool at $TOOL. Run ./build.sh first." >&2; exit 1; }

WORK="$(mktemp -d)"
[ -d "$WORK" ] || exit 1
trap 'rm -rf "$WORK"' EXIT
export JOT_NOTES_FILE="$WORK/store/notes.json"
mkdir "$WORK/store"

# The only way anything here starts the tool. Without the override it would
# open the real notes, so nothing runs without it.
jot() {
    case "${JOT_NOTES_FILE:-}" in
        "$WORK"/*) "$TOOL" "$@" ;;
        *) echo "error: JOT_NOTES_FILE is not in the temporary folder. Stopping." >&2; kill $$; exit 1 ;;
    esac
}

CHECKS=0; FAILED=0
ok() { # label, expected, actual
    CHECKS=$((CHECKS + 1))
    if [ "$2" = "$3" ]; then echo "  ok   $1"; else
        FAILED=$((FAILED + 1)); printf '  FAIL %s\n         expected: %s\n         actual:   %s\n' "$1" "$2" "$3"
    fi
}
code() { "$@" >/dev/null 2>&1 </dev/null; echo $?; }

echo "one at a time"
ok "a new note"                  "New note: Groceries"   "$(jot new '# Groceries')"
ok "a line from a pipe"          "Added to: Groceries"   "$(echo '- oat milk' | jot add groc)"
ok "the note, exactly"           "$(printf '# Groceries\n- oat milk')" "$(jot show Groceries)"
ok "as a file"                   "$(printf '# Groceries\n- oat milk')" "$(cat "$WORK/store/Notes/Groceries.md")"
ok "text that starts with a dash" "Added to: Groceries"  "$(jot add Groceries '- eggs')"
ok "today's note"                "New note: $(date +%Y-%m-%d)" "$(jot today 'first thing')"
ok "and what is in it"           "$(printf '# %s\nfirst thing' "$(date +%Y-%m-%d)")" "$(jot today </dev/null)"
ok "the list, with tabs"         "$(printf '1\tGroceries\n2\t%s' "$(date +%Y-%m-%d)")" "$(jot list)"
ok "search"                      "$(printf '1\tGroceries\t2\t- oat milk')" "$(jot search OAT)"
ok "json"                        "Groceries" "$(jot list --json | plutil -extract 0.title raw -)"
ok "errors stay out of the output" "" "$(jot show nothing 2>/dev/null)"
ok "nothing found is 1"          1  "$(code jot show nothing)"
ok "wrong usage is 64"           64 "$(code jot nonsense)"
ok "no text is 64"               64 "$(code jot new)"
jot new "Groceries for Diwali" >/dev/null
ok "several notes is 2"          2  "$(code jot add gro x)"
ok "a closed pipe is no trouble" "1	Groceries" "$(jot list | head -1)"
ok "version matches the app"     "jot $(plutil -extract CFBundleShortVersionString raw "$ROOT/resources/Info.plist")" "$(jot version)"

echo "installing"
mkdir "$WORK/bin" "$WORK/other"
jot install-cli "$WORK/bin" >/dev/null
ok "a link that works"           "jot version" "$("$WORK/bin/jot" version | sed 's/ [0-9(].*/ version/')"
echo mine > "$WORK/other/jot"
ok "somebody else's file is refused" 64 "$(code jot install-cli "$WORK/other")"
ok "and left alone"              mine "$(cat "$WORK/other/jot")"

echo "notes that have not been moved out of 1.7"
mkdir "$WORK/old"
echo '[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","text":"from 1.7"}]' > "$WORK/old/notes.json"
BEFORE="$(cat "$WORK/old/notes.json")"
ok "refused"                     69 "$(JOT_NOTES_FILE="$WORK/old/notes.json" code jot new x)"
ok "reading too"                 69 "$(JOT_NOTES_FILE="$WORK/old/notes.json" code jot list)"
ok "nothing was made"            "notes.json" "$(ls -A "$WORK/old")"
ok "nothing was changed"         "$BEFORE" "$(cat "$WORK/old/notes.json")"

echo "beside the running app"
DEVELOPER_DIR="$(for d in /Applications/Xcode-beta.app /Applications/Xcode.app "$HOME/Downloads/Xcode-beta.app"; do
    [ -d "$d/Contents/Developer" ] && echo "$d/Contents/Developer" && break; done)"
"$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc" \
    -sdk "$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk" -target arm64-apple-macos14.0 -O \
    "$ROOT"/tests/cli/main.swift "$ROOT"/src/{Note,NoteContext,Headings,ImageReference,NoteExporter,NoteLibrary,NoteStore}.swift \
    -o "$WORK/app" || exit 1
mkdir "$WORK/busy"
export JOT_NOTES_FILE="$WORK/busy/notes.json"
jot new App >/dev/null; jot new Shared >/dev/null; jot new Quiet >/dev/null
# By id, since a conflict copy has the same title as its note.
SHARED="$(jot show Shared --json | plutil -extract id raw -)"
"$WORK/app" > "$WORK/app-lines" & APP=$!

ROUNDS="${JOT_CLI_ROUNDS:-40}"
# What each one says it wrote. A command that fails has promised nothing.
hammer() {
    for i in $(seq "$ROUNDS"); do
        jot add Quiet "quiet-$1-$i" >/dev/null && echo "quiet-$1-$i"
        jot add "$SHARED" "shared-$1-$i" >/dev/null && echo "shared-$1-$i"
        jot new "note-$1-$i" >/dev/null && echo "note-$1-$i"
        jot today "today-$1-$i" >/dev/null && echo "today-$1-$i"
    done
}
HAMMERS=()
for n in 1 2 3 4; do hammer $n > "$WORK/tool-lines-$n" 2> "$WORK/tool-errors-$n" & HAMMERS+=($!); done
wait "${HAMMERS[@]}"
touch "$WORK/busy/stop"
wait "$APP"
ok "the app stand-in finished" 0 $?

FOLDER="$WORK/busy/Notes"
awk 1 "$FOLDER"/*.md | sort > "$WORK/found"
cat "$WORK"/tool-lines-* | sort > "$WORK/tool"
sort "$WORK/app-lines" > "$WORK/typed"
ok "every command went through"         $((ROUNDS * 16)) "$(wc -l < "$WORK/tool" | tr -d ' ')"
ok "no line from the tool is missing"   "" "$(comm -23 "$WORK/tool" <(sort -u "$WORK/found") | head -5)"
ok "no line from the app is missing"    "" "$(comm -23 "$WORK/typed" <(sort -u "$WORK/found") | head -5)"
ok "nothing the tool made is there twice" "" "$(grep -E '^(note|quiet|today)-' "$WORK/found" | uniq -d | head -5)"
ok "one note for today"                 1 "$(grep -c '"daily"' "$FOLDER/.jot/index.json")"
ok "a note only the tool adds to has no copies" 1 "$(ls "$FOLDER" | grep -c '^Quiet')"
ok "the app's pin is kept"              9 "$(plutil -extract notes.0.pin raw "$FOLDER/.jot/index.json")"
ok "every file is in the index"         "$(ls "$FOLDER"/*.md | wc -l | tr -d ' ')" "$(jot list | wc -l | tr -d ' ')"
ok "no temporary files are left"        "index.json" "$(ls "$FOLDER/.jot")"
cat "$WORK"/tool-errors-* | sort | uniq -c | head -5

echo
echo "$((CHECKS - FAILED))/$CHECKS command-line checks passed"
[ "$FAILED" -eq 0 ]
