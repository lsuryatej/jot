#!/bin/bash
set -euo pipefail

# Downloads the latest Jot release from GitHub and installs it — no Xcode,
# no Homebrew, no build step required. Usage:
#
#   curl -fsSL https://raw.githubusercontent.com/lsuryatej/jot/main/install.sh | bash
#
# What this does and does not do:
#   - Downloads a prebuilt, ad-hoc-signed Jot.app from a GitHub release.
#   - Verifies its checksum against the one published alongside it, and stops
#     if that checksum cannot be fetched.
#   - Installs to /Applications, falling back to ~/Applications if that is
#     not writable. The new copy is staged and its signature checked before
#     the existing install is touched, so a failure leaves the old one working.
#   - Clears the quarantine attribute so Gatekeeper does not block first
#     launch. A plain `curl` download is never quarantined in the first
#     place — only browser-mediated downloads are — but this covers the case
#     where the archive passed through something that did tag it.
#   - Never asks for sudo. If /Applications is not writable and neither is
#     ~/Applications, it says so and stops rather than trying to work
#     around it.

REPO="lsuryatej/jot"
APP_NAME="Jot.app"

say() { printf '%s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

command -v curl >/dev/null || die "curl is required"
command -v unzip >/dev/null || die "unzip is required"
# Keeps two installs from landing one inside the other (see the lock below).
# It has shipped with macOS for many years; without it there is no safe way
# to install, so stop here, before downloading anything.
command -v lockf >/dev/null || die "lockf is required to install safely and was not found. Install with Homebrew instead: brew install lsuryatej/jot/jot"
[ "$(uname)" = "Darwin" ] || die "Jot is a macOS app"

say "Finding the latest release..."
RELEASE_JSON="$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest")" \
  || die "could not reach GitHub. Check your connection and try again."

# `|| true` on these lookups: grep exits 1 when nothing matches, and under
# `set -e` with pipefail that would end the script right at the assignment,
# silently, before the fallback or the error message below could run.
VERSION="$(printf '%s' "$RELEASE_JSON" | grep -m1 '"tag_name"' | sed -E 's/.*"tag_name": *"v?([^"]+)".*/\1/' || true)"
[ -n "$VERSION" ] || die "could not read the latest version from GitHub's response"
# The versioned archive, which is the one with a .sha256 beside it. A release
# also carries the same zip as Jot.zip (for a stable download link) and the
# API does not promise asset order, so "the first .zip" could be that one and
# there would be no checksum to verify against. Older releases have only the
# versioned zip.
ZIP_URLS="$(printf '%s' "$RELEASE_JSON" | grep -o '"browser_download_url": *"[^"]*\.zip"' | sed -E 's/.*"(https:[^"]+)".*/\1/' || true)"
ZIP_URL="$(printf '%s\n' "$ZIP_URLS" | grep -F "/Jot-${VERSION}.zip" | head -1 || true)"
[ -n "$ZIP_URL" ] || ZIP_URL="$(printf '%s\n' "$ZIP_URLS" | grep -v '/Jot\.zip$' | head -1 || true)"
[ -n "$ZIP_URL" ] || die "no .zip asset found on the latest release"

say "Latest version: $VERSION"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

ZIP_PATH="$WORK_DIR/Jot.zip"
say "Downloading $ZIP_URL"
curl -fsSL "$ZIP_URL" -o "$ZIP_PATH" || die "download failed"

# No checksum, no install. Every release publishes one, so failing to get it
# means a network problem or a broken release, and neither is worth guessing at.
SUM_URL="$ZIP_URL.sha256"
SUM_FILE="$(curl -fsSL "$SUM_URL")" \
  || die "could not download the checksum for this release, so the app can't be verified. Not installing. Try again in a moment."
EXPECTED="$(printf '%s\n' "$SUM_FILE" | awk 'NR == 1 {print $1}')"
[[ "$EXPECTED" =~ ^[0-9a-f]{64}$ ]] || die "the published checksum file is not valid. Not installing."
ACTUAL="$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')"
[ "$EXPECTED" = "$ACTUAL" ] || die "checksum mismatch — the download may be corrupted or tampered with. Not installing."
say "Checksum verified."

say "Unzipping..."
unzip -q "$ZIP_PATH" -d "$WORK_DIR" || die "could not unzip the download"
[ -d "$WORK_DIR/$APP_NAME" ] || die "$APP_NAME not found in the archive"

if [ -w /Applications ]; then
    DEST="/Applications"
elif [ -w "$HOME/Applications" ] || mkdir -p "$HOME/Applications" 2>/dev/null; then
    DEST="$HOME/Applications"
else
    die "/Applications and ~/Applications are both unwritable. Not installing."
fi

# Everything that touches $DEST. Runs in a process of its own, under the
# install lock below, so it carries its own cleanup.
install_into_dest() {
    STAGE_DIR=""
    trap restore_or_clean EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP

    # Staged inside $DEST so it is on the same volume: the slow, fallible
    # copy happens here, and the swap below is only renames.
    STAGE_DIR="$(mktemp -d "$DEST/.jot-install.XXXXXX")" || die "could not write to $DEST"
    mkdir "$STAGE_DIR/new" "$STAGE_DIR/old"
    local staged="$STAGE_DIR/new/$APP_NAME"
    ditto "$WORK_DIR/$APP_NAME" "$staged" || die "could not copy the app to $DEST. Nothing was changed."

    # Belt and suspenders: strip quarantine even though a curl download
    # should never carry it. Only that attribute; anything else stays.
    xattr -dr com.apple.quarantine "$staged" 2>/dev/null || true

    # Jot is ad-hoc signed, so this proves the bundle is intact, not who
    # built it.
    codesign --verify --deep --strict "$staged" \
      || die "the app's code signature is not valid. Nothing was changed."
    say "Code signature is intact."

    if [ -e "$DEST/$APP_NAME" ] || [ -L "$DEST/$APP_NAME" ]; then
        say "Replacing the previous install at $DEST/$APP_NAME"
        mv "$DEST/$APP_NAME" "$STAGE_DIR/old/$APP_NAME" \
          || die "could not move the previous install out of the way. Nothing was changed."
    else
        say "Installing to $DEST/$APP_NAME"
    fi
    # Never `mv` onto something that is there: with a directory in the way,
    # mv moves into it instead of replacing it.
    if [ -e "$DEST/$APP_NAME" ] || [ -L "$DEST/$APP_NAME" ]; then
        die "something else put a Jot.app in $DEST while this ran. Nothing was replaced."
    fi
    mv "$staged" "$DEST/$APP_NAME" || die "could not move the new version into place."
}

# On every exit of install_into_dest: if the old app was moved aside and no
# new one took its place, put the old one back before deleting anything.
restore_or_clean() {
    [ -n "$STAGE_DIR" ] || return 0
    if { [ -e "$STAGE_DIR/old/$APP_NAME" ] || [ -L "$STAGE_DIR/old/$APP_NAME" ]; } \
        && [ ! -e "$DEST/$APP_NAME" ]; then
        if mv "$STAGE_DIR/old/$APP_NAME" "$DEST/$APP_NAME"; then
            say "Your previous install has been put back."
        else
            say "warning: your previous install is at $STAGE_DIR/old/$APP_NAME; move it back to $DEST." >&2
            return 0
        fi
    fi
    rm -rf "$STAGE_DIR" || true
}

# One install into $DEST at a time. Two at once could each move the app
# aside, and the later final `mv` would land inside the other's new Jot.app
# rather than replace it, with both reporting success.
#
# lockf(1) holds a kernel lock (flock) on $DEST itself while the install
# runs. The kernel grants it to exactly one process and drops it the moment
# that process exits, however it exits, so there is no lock file to clean
# up, no PID to read, and no stale lock to judge. -n: lock the existing
# folder rather than create a file; -t 0: a second run fails at once instead
# of waiting. stdin is closed for it because, under `curl | bash`, stdin is
# the rest of this script.
export DEST WORK_DIR APP_NAME
status=0
lockf -n -k -s -t 0 "$DEST" /bin/bash -c \
    "set -euo pipefail; $(declare -f say die install_into_dest restore_or_clean); install_into_dest" \
    </dev/null || status=$?
case "$status" in
    0) ;;
    75) die "another Jot install into $DEST is running. Let it finish, then run this again." ;;
    6[4-9]|7[0-8]) die "the install did not finish (lockf exit $status). Nothing should have changed; run this again." ;;
    *) exit "$status" ;;
esac

say ""
say "Jot $VERSION installed to $DEST/$APP_NAME"
say "Launch it with: open \"$DEST/$APP_NAME\""
say "Or find it in Applications and double-click it."
