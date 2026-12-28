#!/bin/sh
# Build and verify a local bundle. Installation is a separate, explicit step.
set -eu
root=$(cd "$(dirname "$0")" && pwd -P)
bundle_id=io.github.saideao.Mochi
app=${1:-"$root/build/Mochi.app"}
if [ "$#" -gt 1 ] || [ "${app%.app}" = "$app" ]; then
    echo "Usage: ./build.sh [output.app]" >&2
    exit 1
fi
if ! xcrun --find swiftc >/dev/null 2>&1; then
    echo "Apple's command line tools are needed. Run: xcode-select --install" >&2
    exit 1
fi

mkdir -p "$(dirname "$app")"
out=$(cd "$(dirname "$app")" && pwd -P)
app="$out/$(basename "$app")"
if [ "$out" -ef "$HOME/Applications" ] || [ "$out" -ef /Applications ]; then
    echo "Use ./install.sh to install Mochi." >&2
    exit 1
fi
if [ -L "$app" ]; then
    echo "Refusing to replace a symbolic link: $app" >&2
    exit 1
elif [ -e "$app" ]; then
    id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null || true)
    if [ "$id" != "$bundle_id" ]; then
        echo "Refusing to replace an unrelated bundle: $app" >&2
        exit 1
    fi
fi

cd "$root"
work=$(mktemp -d "$out/.mochi-build.XXXXXX")
trap 'rm -rf "$work"' EXIT
bundle="$work/Mochi.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
channel=${MOCHI_CHANNEL:-source}
plist="$bundle/Contents/Info.plist"
cp Info.plist "$plist"
[ "$(plutil -extract CFBundleIdentifier raw "$plist")" = "$bundle_id" ] || {
    echo "Unexpected bundle identifier in Info.plist" >&2
    exit 1
}
plutil -insert MochiChannel -string "$channel" "$plist"
set -- -O -swift-version 5 -module-name Mochi
case "$channel" in
    source|release)
        sparkle=$(./sparkle.sh "$work/sparkle")
        repo=$(plutil -extract MochiRepository raw "$plist")
        plutil -insert SUFeedURL -string "https://github.com/$repo/releases/latest/download/appcast.xml" "$plist"
        mkdir -p "$bundle/Contents/Frameworks"
        ditto "$sparkle/Sparkle.framework" "$bundle/Contents/Frameworks/Sparkle.framework"
        cp "$sparkle/LICENSE" "$bundle/Contents/Resources/Sparkle-LICENSE.txt"
        set -- "$@" -D MOCHI_SPARKLE -F "$sparkle" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks
        ;;
    offline) ;;
    *) echo "Unknown MOCHI_CHANNEL: $channel" >&2; exit 1 ;;
esac
exe="$bundle/Contents/MacOS/mochi"
if [ "$channel" = release ]; then
    for arch in arm64 x86_64; do
        xcrun swiftc "$@" -target "$arch-apple-macos13" -o "$work/mochi-$arch" Sources/*.swift
    done
    xcrun lipo -create "$work/mochi-arm64" "$work/mochi-x86_64" -output "$exe"
else
    xcrun swiftc "$@" -target "$(uname -m)-apple-macos13" -o "$exe" Sources/*.swift
fi
test -x "$exe"
cp LICENSE "$bundle/Contents/Resources/Mochi-LICENSE.txt"
cp Resources/*.icns Resources/*.png "$bundle/Contents/Resources/"
chmod 644 "$plist" "$bundle/Contents/Resources/"*
test -s "$bundle/Contents/Resources/mochi.icns"
codesign --force --sign - "$bundle"
codesign --verify --deep --strict --all-architectures "$bundle"
codesign --verify --strict "$exe"

# Keep the last good build in place until the new one is ready.
if [ -d "$app" ]; then
    xcrun swift -e 'import Darwin
        let args = CommandLine.arguments
        guard let actual = realpath(args[2], nil), rename(actual, args[2]) == 0 else { perror("Rename build"); exit(1) }
        if renamex_np(args[1], args[2], UInt32(RENAME_SWAP)) != 0 { perror("Swap builds"); exit(1) }
    ' "$bundle" "$app"
else
    mv "$bundle" "$app"
fi
echo "Built $app"
