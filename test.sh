#!/bin/sh
set -eu
cd "$(dirname "$0")"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
${SWIFTC:-swiftc} -swift-version 5 -o "$out/tests" Sources/Core.swift Sources/Hooks.swift Sources/Windows.swift Sources/OldName.swift Sources/Orca.swift Sources/Watcher.swift Sources/Presentation.swift Tests/*.swift
"$out/tests"
