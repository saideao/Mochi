#!/bin/sh
# Prepare local GitHub release assets. Never create a signing key or upload files.
set -eu
fail() { echo "release: $*" >&2; exit 1; }
[ "$#" -le 1 ] || fail "Usage: ./release.sh [notes.md]"
notes=${1:-}
case "$notes" in
    '') ;;
    /*) ;;
    *) notes="$PWD/$notes" ;;
esac
if [ -n "$notes" ]; then [ -s "$notes" ] && [ -f "$notes" ] || fail "Missing or empty release notes"; fi
cd "$(dirname "$0")"

source_value() { plutil -extract "$1" raw -o - Info.plist; }
version=$(source_value CFBundleShortVersionString)
build=$(source_value CFBundleVersion)
repo=$(source_value MochiRepository)
key=$(source_value SUPublicEDKey)
bundle_id=io.github.saideao.Mochi
account=${MOCHI_SPARKLE_ACCOUNT:-$bundle_id}
printf '%s\n' "$version" | grep -Eq '^[0-9]+(\.[0-9]+){1,2}$' || fail "Invalid version"
printf '%s\n' "$repo" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+$' || fail "Expected owner/repo"
[ "$(source_value CFBundleIdentifier)" = "$bundle_id" ] || fail "Unexpected bundle ID in Info.plist"
[ -n "$key" ] || fail "Missing SUPublicEDKey in Info.plist"
base="https://github.com/$repo/releases"
prefix="$base/download/v$version/"
out="$PWD/build/releases/v$version"
[ ! -e "$out" ] && [ ! -L "$out" ] || fail "Already exists: $out"

mkdir -p build/releases
work=$(mktemp -d "$PWD/build/releases/.mochi.XXXXXX")
trap 'rm -rf "$work"' EXIT
sparkle=$(./sparkle.sh "$work/sparkle")
public=$("$sparkle/bin/generate_keys" --account "$account" -p) || fail "No existing Sparkle key for $account"
[ "$public" = "$key" ] || fail "Keychain public key does not match SUPublicEDKey"
app="$work/Mochi.app"
MOCHI_CHANNEL=release ./build.sh "$app"
check_info() {
    [ "$(plutil -extract "$1" raw -o - "$app/Contents/Info.plist")" = "$2" ] || fail "Unexpected $1 in release app"
}
check_info CFBundleIdentifier "$bundle_id"
check_info CFBundleVersion "$build"
check_info CFBundleShortVersionString "$version"
check_info MochiChannel release
check_info SUFeedURL "$base/latest/download/appcast.xml"
check_info SUPublicEDKey "$key"
check_info SURequireSignedFeed true
check_info SURequireFeedBundleIdentifier true
lipo "$app/Contents/MacOS/mochi" -verify_arch arm64 x86_64
lipo "$app/Contents/Frameworks/Sparkle.framework/Sparkle" -verify_arch arm64 x86_64
codesign --verify --deep --strict --all-architectures "$app"

# Only the ZIP goes into the feed. The DMG is for first-time installations.
mkdir "$work/feed" "$work/image" "$work/result"
name="Mochi-$version"
zip="$work/feed/$name.zip"
feed="$work/feed/appcast.xml"
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
if [ -n "$notes" ]; then cp "$notes" "$work/feed/$name.md"; fi
"$sparkle/bin/generate_appcast" --account "$account" --embed-release-notes \
    --download-url-prefix "$prefix" -o "$feed" "$work/feed"

"$sparkle/bin/sign_update" --account "$account" --verify "$feed"
xml() { xmllint --nonet --xpath "$1" "$feed"; }
expect() { [ "$(xml "string($1)")" = "$2" ] || fail "Unexpected appcast field: $1"; }
item=/rss/channel/item
expect "count($item)" 1
expect "count($item/enclosure)" 1
expect "$item/*[local-name()='version']" "$build"
expect "$item/*[local-name()='shortVersionString']" "$version"
expect "//*[local-name()='bundleIdentifier'] | //@*[local-name()='bundleIdentifier']" "$bundle_id"
expect "$item/enclosure/@url" "$prefix$name.zip"
expect "$item/enclosure/@length" "$(stat -f %z "$zip")"
expect "count($item/*[local-name()='releaseNotesLink'])" 0
if [ -n "$notes" ]; then expect "boolean(normalize-space($item/description))" true; fi
signature=$(xml "string($item/enclosure/@*[local-name()='edSignature'])")
[ -n "$signature" ] || fail "Missing ZIP signature"
"$sparkle/bin/sign_update" --account "$account" --verify "$zip" "$signature"

mv "$app" "$work/image/"
ln -s /Applications "$work/image/Applications"
hdiutil create -volname Mochi -srcfolder "$work/image" -format UDZO "$work/result/$name.dmg"
hdiutil verify "$work/result/$name.dmg"
mv "$zip" "$feed" "$work/result/"
# Publish the three files together, refusing to replace a concurrent build.
xcrun swift -e 'import Darwin
    let a = CommandLine.arguments
    if renamex_np(a[1], a[2], UInt32(RENAME_EXCL)) != 0 { perror("Save release"); exit(1) }
' "$work/result" "$out"
echo "Prepared $out"
