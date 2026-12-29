#!/bin/sh
# Read-only smoke checks on a packaged Mochi app, without invoking any user hooks.
set -eu
[ "$#" = 1 ] || { echo 'Usage: Tests/CheckBundle.sh path/to/Mochi.app' >&2; exit 1; }
bundle=$1
plist="$bundle/Contents/Info.plist"
bin="$bundle/Contents/MacOS"
value() { plutil -extract "$1" raw "$plist"; }
codesign --verify --strict --deep --all-architectures "$bundle"
[ "$(value CFBundleIdentifier)" = io.github.saideao.Mochi ]
[ "$(value CFBundleExecutable)" = mochi ]
[ -x "$bin/mochi" ]
[ ! -L "$bin/mochi" ]
for face in mochiMenuAsking mochiMenuApproval; do
    [ -s "$bundle/Contents/Resources/$face.png" ]
    [ -s "$bundle/Contents/Resources/$face@2x.png" ]
done
[ -s "$bundle/Contents/Resources/Mochi-LICENSE.txt" ]
case "$(value MochiChannel)" in
    offline)
        [ ! -e "$bundle/Contents/Frameworks/Sparkle.framework" ]
        if otool -L "$bin/mochi" | grep -q 'Sparkle.framework'; then exit 1; fi
        ;;
    source|release)
        [ -s "$bundle/Contents/Resources/Sparkle-LICENSE.txt" ]
        [ -x "$bundle/Contents/Frameworks/Sparkle.framework/Autoupdate" ]
        [ "$(value SUFeedURL)" = "https://github.com/$(value MochiRepository)/releases/latest/download/appcast.xml" ]
        [ "$(value SUScheduledCheckInterval)" = 86400 ]
        [ "$(value SUSignedFeedFailureExpirationInterval)" = 0 ]
        for key in SUEnableAutomaticChecks SURequireSignedFeed SURequireFeedBundleIdentifier SUVerifyUpdateBeforeExtraction; do
            [ "$(value "$key")" = true ]
        done
        for key in SUAutomaticallyUpdate SUAllowsAutomaticUpdates SUEnableSystemProfiling SUAllowsPackageUpdates SUAllowsKeyRotationBeforeExtraction; do
            [ "$(value "$key")" = false ]
        done
        if [ "$(value MochiChannel)" = release ]; then
            lipo "$bin/mochi" -verify_arch arm64 x86_64
        fi
        ;;
    *) exit 1 ;;
esac
echo "Verified Mochi $(value CFBundleShortVersionString) ($(value CFBundleVersion)), $(value MochiChannel)"
