#!/bin/bash
# Offline checks of MuseGhost for Mac:
# - link.register payload shape (8 mac.* / device.* commands, no mac.task)
# - mac.screen / click / type / key / open / batch validation and mapping
# - Japanese clipboard paste fallback, shortcut parsing, permission refusals
# - GhostSafetyGate + GhostOwnerPrompt enforcement across single & batch steps
# - shared GhostScreen OCR formatting and bounded 256 KiB JPEG encoding
# No network, no TCC permissions, no live GUI events.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/flight-ghost-mac.XXXXXXXX")
trap 'rm -r "$work"' EXIT
swiftc -swift-version 5 -parse-as-library \
    iOS/App/{OwnerAsk,GhostLocale,GhostCore,GhostNoise,GhostChat,GhostPairing,GhostBLEPeripheral,GhostSession,GhostLink,ScreenFrame,ScreenPatch,GhostScreenCore}.swift \
    macOS/App/GhostMacGadget.swift \
    macOS/App/GhostMacIPhoneExport.swift \
    Tests/Flight/GhostMac.swift \
    -o "$work/test-ghost-mac"
"$work/test-ghost-mac"
