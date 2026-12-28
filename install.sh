#!/bin/sh
# Install a verified build without quitting apps or changing their permissions.
set -eu
if [ "$#" -ne 0 ]; then
    echo "Usage: ./install.sh" >&2
    exit 1
fi
cd "$(dirname "$0")"
apps="$HOME/Applications"
app="$apps/Mochi.app"
mkdir -p "$apps"

require_bundle() {
    plist="$1/Contents/Info.plist"
    if [ -L "$1" ] || [ ! -f "$plist" ] ||
       [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$plist")" != io.github.saideao.Mochi ] ||
       [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$plist")" != mochi ]; then
        echo "Refusing to replace an unrelated bundle or link: $1" >&2
        exit 1
    fi
}

if [ -e "$app" ] || [ -L "$app" ]; then require_bundle "$app"; fi

# The staging directory and the destination share a volume, so the new app
# can take the old one's place without breaking a hook in the middle of a run.
work=$(mktemp -d "$apps/.mochi-install.XXXXXX")
trap 'rm -rf "$work"' EXIT
stage="$work/Mochi.app"
./build.sh "$stage"
require_bundle "$stage"
codesign --verify --deep --strict --all-architectures "$stage"
test -x "$stage/Contents/MacOS/mochi"

action=create
if [ -e "$app" ] || [ -L "$app" ]; then
    # Verify the installed copy again after compilation, then test the backup.
    require_bundle "$app"
    backups="$HOME/Library/Application Support/Mochi/Backups"
    mkdir -p "$backups"
    backup=$(mktemp -d "$backups/$(date -u +%Y%m%dT%H%M%SZ).XXXXXX")/Mochi.app.zip
    ditto -c -k --sequesterRsrc --keepParent "$app" "$backup"
    unzip -tq "$backup"
    ditto -x -k "$backup" "$work/check"
    diff -qr "$app" "$work/check/Mochi.app"
    echo "Backup: $backup"
    action=swap
fi

# A first install must never replace a bundle created by a concurrent installer.
xcrun swift -e 'import Darwin
    let a = CommandLine.arguments
    // RENAME_SWAP alone preserves the previous directory spelling.
    if a[3] == "swap" {
        guard let actual = realpath(a[2], nil), rename(actual, a[2]) == 0 else { perror("Rename Mochi"); exit(1) }
    }
    let mode = UInt32(a[3] == "swap" ? RENAME_SWAP : RENAME_EXCL)
    guard renamex_np(a[1], a[2], mode) == 0 else { perror("Install Mochi"); exit(1) }
' "$stage" "$app" "$action"

codesign --verify --deep --strict --all-architectures "$app"
ls -1 "$apps" | grep -Fxq 'Mochi.app'
echo "Installed $app. Quit any running copy, then open this one."
