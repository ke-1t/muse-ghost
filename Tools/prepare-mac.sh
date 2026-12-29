#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
repo="$PWD"
src="$repo/build/Mac/src"
mkdir -p "$src/App" "$src/Shared"
rsync -a --delete macOS/App/ "$src/App/"
rm -f "$src/Shared/"*.swift
cp \
    iOS/App/OwnerAsk.swift \
    iOS/App/GhostLocale.swift \
    iOS/App/GhostCore.swift \
    iOS/App/GhostNoise.swift \
    iOS/App/GhostChat.swift \
    iOS/App/GhostPairing.swift \
    iOS/App/GhostBLEPeripheral.swift \
    iOS/App/GhostSession.swift \
    iOS/App/GhostLink.swift \
    iOS/App/ScreenFrame.swift \
    iOS/App/ScreenPatch.swift \
    iOS/App/GhostScreenCore.swift \
    "$src/Shared/"
cp macOS/project.yml "$src/"
cd "$src"
xcodegen generate >/dev/null
