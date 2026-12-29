#!/bin/bash
# Offline checks of MuseGhost Noise XX handshake, /api/gadget/control framing,
# link.register payload shape, GhostDispatcher/GhostSafetyGate, and BLE pairing v5 vectors.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/flight-ghost-transport.XXXXXXXX")
trap 'rm -r "$work"' EXIT
swiftc -swift-version 5 -parse-as-library \
    iOS/App/{LaunchName,Channel,PilotAction,TypingLayout,FlightPolicy,OwnerWords,Direct,PhoneMove,PhoneSetting,OwnerAsk,GhostCore,GhostGadget,GhostNoise,GhostChat,GhostPairing,GhostSession}.swift \
    Tests/Flight/GhostTransport.swift \
    -o "$work/test-ghost-transport"
"$work/test-ghost-transport"
