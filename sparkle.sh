#!/bin/sh
# Unpack a pinned upstream distribution. Only the verified archive is cached.
set -eu
[ "$#" = 1 ] || { echo "Usage: ./sparkle.sh new-directory" >&2; exit 1; }
mkdir "$1"
out=$(cd "$1" && pwd -P)
cd "$(dirname "$0")"
version=2.11.1
sha=d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98
name="Sparkle-$version.tar.xz"
mkdir -p build/deps
archive="$PWD/build/deps/$name"
if [ ! -f "$archive" ]; then
    tmp=$(mktemp "$PWD/build/deps/.sparkle.XXXXXX")
    trap 'rm -f "$tmp"' EXIT
    curl -qfsSL --proto '=https' --proto-redir '=https' --retry 2 --connect-timeout 15 \
        "https://github.com/sparkle-project/Sparkle/releases/download/$version/$name" -o "$tmp"
    printf '%s  %s\n' "$sha" "$tmp" | shasum -a 256 -c - >&2
    mv "$tmp" "$archive"
fi
printf '%s  %s\n' "$sha" "$archive" | shasum -a 256 -c - >&2
tar -xJf "$archive" -C "$out" './Sparkle.framework/*' './bin/*' './LICENSE'
codesign --verify --deep --strict "$out/Sparkle.framework"
printf '%s\n' "$out"
