# BooDive (fork notes)

Fork of PallavAg/mobile-dive (Apache-2.0). Goal: Boo (the owner's Muse)
operates the iPhone, no ESP32 board. Upstream tap path (developer
services + in-app local VPN + DDI) is kept; upstream brains are not.

## Done in this skeleton

- Identifiers: `jp.studiolouis.boodive` (+ `.route`, `.Controls`),
  display name BooDive, provider match in `RecoveryTunnel.swift`,
  archive assertion updated.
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
needs a paid Apple Developer Program membership (verified 2026-12-28,
see boo-dive-plan/signing-and-blocker-2026-12-28.md).

External-VPN loopback (LocalDevVPN-style, free team) was considered
and **not adopted for v1**: mobile-dive's pairing, recovery and
foreground checks assume the in-app tunnel, so swapping it is a second
large change stacked on the transport work, and it adds a third-party
VPN app to the trust path. Revisit only if paid membership is refused.
