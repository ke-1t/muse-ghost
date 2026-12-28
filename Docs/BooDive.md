# BooDive (fork notes)

Fork of PallavAg/mobile-dive (Apache-2.0). Goal: Boo (the owner's Muse)
operates the iPhone, no ESP32 board. Upstream tap path (developer
services + DDI) is kept; upstream brains are not. The route back to the
phone is an external loopback VPN, not an in-app tunnel (see Signing).

## Done in this skeleton

- Identifiers: `jp.studiolouis.boodive` (+ `.Controls`), display name
  BooDive. No `.route` extension anymore.
- External loopback route: `RecoveryTunnel` only proves that the
  owner's VPN returns 10.7.0.1 to this phone (`LoopbackProbe`, random
  value to our own listener). It never starts, stops or reconfigures
  that VPN. The packet-tunnel extension, its entitlement and the
  "Replace another VPN" setting are removed, so the app can sign with
  a free Personal Team. Faults MD-20 to MD-23 and MD-31 now tell the
  owner to connect the loopback profile instead of allowing ours.
- Brains disabled: `Brain.boo` is the default and the only brain that
  can run. `FlightLive.dial()` returns the inert `BooCall` on every
  path, so Skydive (WebRTC/OpenAI), OpenRouter and Local never connect.
  Their code stays for now; deleting it is a later cleanup once the
  gadget path works on a device.
- Gadget layer (`iOS/App/BooGadget.swift`, new code): command specs for
  `phone.screen/tap/swipe/type/open/home` + `device.health/guide`,
  `link.invoke` decoding, dispatcher onto the existing `Gesture` input
  gate, and the safety gate. Send/post/pay/delete steps (judged by
  Boo's declared purpose and on-screen words) stop for the owner's
  Allow/Don't Allow; no answer means no.
- Link state (`iOS/App/BooLink.swift`): `paired`/`connected`, both
  false until pairing exists. Nothing can invoke commands yet.

## Loopback VPN setup (owner, on the iPhone)

1. Install Clash Mi from the App Store (free).
2. Add `Docs/BooDive-Loopback.yaml` as a profile named
   **BooDive Loopback**. Import it with `overwrite=false` so Clash Mi
   keeps the profile's DNS list instead of substituting its own.
3. Connect it before BooDive checks or sessions. Only 10.7.0.0/16
   enters the VPN; the rest goes direct. While it is on, DNS answers
   come from the profile's resolvers (1.1.1.1, 8.8.8.8, 9.9.9.9 over
   TLS), not the router or carrier.
4. iOS runs one VPN at a time: another VPN connecting pauses this one,
   and BooDive stops with MD-22 instead of guessing.

Why Clash Mi and not sing-box: the owner chose the free external-VPN
route on 2026-12-28, naming sing-box. Current sing-box App Store
builds reject `tun.loopback_address` (sing-box 1.14.9 changelog,
2026-12-11), so the official app cannot do this job anymore, and a
self-built sing-box would need the same paid entitlement as an in-app
tunnel. Clash Mi is the free app other on-device tools currently use
for the same 10.7.0.1 loopback. It is a third-party closed app in the
trust path; that is the trade for staying free.

## Not done (next steps, in order)

1. Transport: BLE pairing (protocol v5) + Noise XX session to the Muse
   VM (`wss://<noise_host>/v1/noise`, `POST /api/gadget/control`,
   length-prefixed JSON), per the public Muse Gadget SDK. First pairing
   cannot be phone-to-itself: Mac or second phone + QR handoff, keys in
   Keychain. This is the big remaining piece.
2. Wire `BooPhone` to FlightLive (screen JPEG + OCR text, perform via
   the input gate, OwnerAsk presentation).
3. Japanese typing via clipboard paste; check the paste banner on
   device before considering a keyboard extension.
4. Delete upstream brain code and WebRTC dependency once 1-2 work.

## Signing decision

In-app packet tunnel needs the Network Extensions entitlement, which
needs a paid Apple Developer Program membership (¥12,800/year as shown
in the app, verified 2026-12-28; see
boo-dive-plan/signing-and-blocker-2026-12-28.md). The owner chose the
free external-VPN route instead, so BooDive ships no tunnel extension
and signs with a free Personal Team. Free-team limits still apply:
7-day signing expiry, and entitlements such as
continued-processing inference and increased-memory-limit are
unverified under a free team until a device build proves them.

## Unverified

Nothing here has been built or run on a device yet. Specifically:
Clash Mi loopback on the owner's iPhone, Check connection and Test
one tap through it, cellular handover after an offline start, DNS and
ordinary traffic while the profile is connected, free-team signing
with the remaining entitlements, and Japanese typing.
