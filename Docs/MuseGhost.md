# MuseGhost (fork notes)

Fork of PallavAg/mobile-dive (Apache-2.0). Goal: the owner's Muse
operates the iPhone, no ESP32 board. Upstream tap path (developer
services + DDI) is kept; upstream brains are not. The route back to the
phone is an external loopback VPN, not an in-app tunnel (see Signing).

## Done in this skeleton

- Identifiers: `jp.studiolouis.museghost` (+ `.Controls`), display name
  MuseGhost. No `.route` extension anymore.
- External loopback route: MuseGhost runs a spec-only WireGuard
  responder (`iOS/App/GhostWireGuard.swift`, UDP on `127.0.0.1:51820`)
  that reflects IPv4 packets between `10.7.0.2` and `10.7.0.1` back to
  this phone for the official WireGuard app. `RecoveryTunnel` starts
  the responder before probing (`LoopbackProbe`), keeps it running
  while shared, and stops it on `close()`. MuseGhost never starts, stops
  or reconfigures WireGuard itself. The packet-tunnel extension, its
  entitlement and the "Replace another VPN" setting are removed, so
  the app can sign with a free Personal Team. Faults MD-20 to MD-23
  and MD-31 now tell the owner to connect WireGuard instead of
  allowing ours.
- Brains disabled: `Brain.ghost` is the default and the only brain that
  can run. `FlightLive.dial()` returns the inert `GhostCall` on every
  path, so Skydive (WebRTC/OpenAI), OpenRouter and Local never connect.
  Their code stays for now; deleting it is a later cleanup once the
  gadget path works on a device.
- Gadget layer (`iOS/App/GhostGadget.swift`, new code): command specs for
  `phone.screen/tap/swipe/type/open/home` + `device.health/guide`,
  `link.invoke` decoding, dispatcher onto the existing `Gesture` input
  gate, and the safety gate. Send/post/pay/delete steps (judged by
  Muse's declared purpose and on-screen words) stop for the owner's
  Allow/Don't Allow; no answer means no.
- Link state (`iOS/App/GhostLink.swift`): `paired`/`connected`, both
  false until pairing exists. Nothing can invoke commands yet.

## Loopback VPN setup (owner, on the iPhone)

1. Install the official **WireGuard** app from the App Store (free,
   open source).
2. In MuseGhost, open **Settings → Connection** and tap **Export
   WireGuard config** to share `MuseGhost-Loopback.conf` directly into
   WireGuard (or save to Files and import from file in WireGuard).
3. Turn on **MuseGhost-Loopback** in WireGuard before MuseGhost checks or
   sessions.
4. Keep MuseGhost running: WireGuard connects to MuseGhost's own local UDP
   responder on `127.0.0.1:51820`, so MuseGhost must be running to answer
   handshakes and reflect `10.7.0.1/32` traffic.
5. Only `10.7.0.1/32` enters the tunnel (`AllowedIPs = 10.7.0.1/32`).
   No `DNS` line is set, so iOS DNS and all ordinary traffic stay
   untouched.
6. Keys are generated per install on first use and stored in the
   device-only Keychain (not iCloud-synced, never embedded in source).
   Reinstalling MuseGhost generates new keys, so export and re-import
   `MuseGhost-Loopback.conf` after a clean reinstall.
7. iOS runs one VPN at a time: another VPN connecting pauses WireGuard,
   and MuseGhost stops with MD-22 instead of guessing.

Why official WireGuard + in-app responder: the owner chose the free
external-VPN route on 2026-12-28 to stay on a free Personal Team
without a paid Network Extensions entitlement. Current sing-box App
Store builds reject `tun.loopback_address` (1.14.9), and closed-source
proxy apps add an untrusted third party and hijack DNS. Pairing the
official open-source WireGuard app with a local WireGuard responder in
MuseGhost keeps DNS untouched, uses per-install keys, and stays free and
distribution-suitable.

## Not done (next steps, in order)

1. Transport: BLE pairing (protocol v5) + Noise XX session to the Muse
   VM (`wss://<noise_host>/v1/noise`, `POST /api/gadget/control`,
   length-prefixed JSON), per the public Muse Gadget SDK. First pairing
   cannot be phone-to-itself: Mac or second phone + QR handoff, keys in
   Keychain. This is the big remaining piece.
2. Wire `GhostPhone` to FlightLive (screen JPEG + OCR text, perform via
   the input gate, OwnerAsk presentation).
3. Japanese typing via clipboard paste; check the paste banner on
   device before considering a keyboard extension.
4. Delete upstream brain code and WebRTC dependency once 1-2 work.

## Signing decision

In-app packet tunnel needs the Network Extensions entitlement, which
needs a paid Apple Developer Program membership (¥12,800/year as shown
in the app, verified 2026-12-28; see
the project notes). The owner chose the
free external-VPN route instead, so MuseGhost ships no tunnel extension
and signs with a free Personal Team. Free-team limits still apply:
7-day signing expiry, and entitlements such as
continued-processing inference and increased-memory-limit are
unverified under a free team until a device build proves them.

## Unverified

Nothing here has been built or run on a device yet. Specifically:
WireGuard loopback with MuseGhost's responder on the owner's iPhone,
Check connection and Test one tap through it, cellular handover after
an offline start, DNS and ordinary traffic while the tunnel is
connected, free-team signing with the remaining entitlements, and
Japanese typing.
