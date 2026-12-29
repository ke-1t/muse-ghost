#!/bin/bash
# Offline checks of MuseGhost speed layer:
# - phone.batch ordering, caps, stop-on-failure, GhostSafetyGate stop
# - OCR-first phone.screen modes (ocr/image/both) + ControlNames formatting
# - phone.task hybrid on-device executor caps, safety gate, and not-ready refusal
# No network, no device, no model download.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/flight-ghost-speed.XXXXXXXX")
trap 'rm -r "$work"' EXIT
cp iOS/App/KeyboardLayouts.json "$work/"
swiftc -swift-version 5 -parse-as-library \
    iOS/App/{LaunchName,Channel,PilotAction,TypingLayout,FlightPolicy,OwnerWords,Direct,PhoneMove,PhoneSetting,OwnerAsk,ScreenFrame,ScreenPatch,ScreenRead,MindStep,MindList,GhostCore,GhostNoise,GhostChat,GhostPairing,GhostSession,GhostGadget,GhostScreenCore,GhostScreen,GhostTask}.swift \
    Tests/Flight/GhostSpeed.swift \
    -o "$work/test-ghost-speed"
"$work/test-ghost-speed"
