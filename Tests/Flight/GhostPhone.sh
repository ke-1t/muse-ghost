#!/bin/bash
# Offline checks of GhostPhone command mapping, Japanese paste fallback,
# lifecycle refusals, device.health, GhostSafetyGate + GhostOwnerPrompt,
# and bounded JPEG + 0...1 OCR formatting. No network, no device.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/flight-ghost-phone.XXXXXXXX")
trap 'rm -r "$work"' EXIT
cp iOS/App/KeyboardLayouts.json "$work/"
swiftc -swift-version 5 -parse-as-library \
    iOS/App/{LaunchName,Channel,PilotAction,TypingLayout,FlightPolicy,OwnerWords,Direct,PhoneMove,PhoneSetting,OwnerAsk,ScreenFrame,ScreenPatch,ScreenRead,GhostCore,GhostNoise,GhostChat,GhostPairing,GhostSession,GhostGadget,GhostScreenCore,GhostScreen}.swift \
    Tests/Flight/GhostPhone.swift \
    -o "$work/test-ghost-phone"
"$work/test-ghost-phone"
