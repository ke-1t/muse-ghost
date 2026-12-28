#!/bin/bash
# Offline checks of BLAKE2s, WireGuard Noise_IKpsk2 handshake, transport reflection and replay protection.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/flight-wg.XXXXXXXX")
trap 'rm -r "$work"' EXIT
swiftc -swift-version 5 -parse-as-library iOS/App/GhostWireGuard.swift Tests/Flight/WireGuard.swift -o "$work/test-wg"
"$work/test-wg"
