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
lower="$apps/mochi.app"
legacy="$apps/Pal.app"
mkdir -p "$apps"

require_bundle() {
    plist="$1/Contents/Info.plist"
    if [ -L "$1" ] || [ ! -f "$plist" ] ||
       [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$plist")" != io.github.pal-menubar ] ||
       [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$plist")" != "$2" ]; then
        echo "Refusing to replace an unrelated bundle or link: $1" >&2
        exit 1
    fi
}

# The staging directory and the destination share a volume, so the new app
# can take the old one's place without breaking a hook in the middle of a run.
work=$(mktemp -d "$apps/.mochi-install.XXXXXX")
trap 'rm -rf "$work"' EXIT
stage="$work/Mochi.app"
./build.sh "$stage"
codesign --verify --strict "$stage"
test "$(readlink "$stage/Contents/MacOS/Pal")" = mochi
test -x "$stage/Contents/MacOS/Pal"

action=create
migration=
if [ -e "$app" ] || [ -L "$app" ]; then
    require_bundle "$app" mochi
    action=swap
fi
if [ -L "$legacy" ]; then
    link=$(readlink "$legacy")
    if [ "$link" != mochi.app ] && [ "$link" != Mochi.app ]; then
        echo "Refusing to replace an unrelated link: $legacy" >&2
        exit 1
    fi
elif [ -e "$legacy" ]; then
    require_bundle "$legacy" Pal
    migration=yes
fi

# On case-sensitive volumes an existing lower-case installation needs
# its own compatibility link. Never replace an unrelated bundle.
if [ "$action" = create ] && [ -d "$lower" ]; then
    require_bundle "$lower" mochi
    if [ -n "$migration" ]; then echo "Found two older installations." >&2; exit 1; fi
    legacy="$lower"
    migration=yes
fi

# Check both the archive and the restored contents before changing any app.
archive_bundle() {
    name=$(basename "$1")
    ditto -c -k --sequesterRsrc --keepParent "$1" "$backup/$name.zip"
    unzip -tq "$backup/$name.zip"
    ditto -x -k "$backup/$name.zip" "$work/check"
    diff -qr "$1" "$work/check/$name"
    echo "Backup: $backup/$name.zip"
}

if [ "$action" = swap ] || [ -n "$migration" ]; then
    backups="$HOME/Library/Application Support/mochi/Backups"
    mkdir -p "$backups"
    backup=$(mktemp -d "$backups/$(date -u +%Y%m%dT%H%M%SZ).XXXXXX")
    if [ "$action" = swap ]; then archive_bundle "$app"; fi
    if [ -n "$migration" ]; then
        archive_bundle "$legacy"
        # This relative link resolves once it trades places with Pal.app.
        migration="$backup/$(basename "$legacy" .app).previous"
        ln -s Mochi.app "$migration"
        chflags -h hidden "$migration"
    fi
fi

# Exchange the former app with the hidden link in one operation. Roll back
# the first rename if the file system does not support the second exchange.
xcrun swift -e 'import Darwin
    let a = CommandLine.arguments
    // RENAME_SWAP alone preserves the previous directory spelling.
    if a[3] == "swap" {
        guard let actual = realpath(a[2], nil), rename(actual, a[2]) == 0 else { perror("Rename Mochi"); exit(1) }
    }
    let mode = UInt32(a[3] == "swap" ? RENAME_SWAP : RENAME_EXCL)
    guard renamex_np(a[1], a[2], mode) == 0 else { perror("Install Mochi"); exit(1) }
    if !a[4].isEmpty && renamex_np(a[4], a[5], UInt32(RENAME_SWAP)) != 0 {
        perror("Migrate old bundle")
        if renamex_np(a[2], a[1], mode) != 0 { perror("Restore previous installation") }
        exit(1)
    }
' "$stage" "$app" "$action" "$migration" "$legacy"

codesign --verify --strict "$app"
ls -1 "$apps" | grep -Fxq 'Mochi.app'
if [ -L "$legacy" ]; then
    test "$legacy/Contents/MacOS/Pal" -ef "$app/Contents/MacOS/mochi"
fi
echo "Installed $app. Quit any running copy, then open this one."
