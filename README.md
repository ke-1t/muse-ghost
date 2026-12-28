# MuseGhost 👻

**Let your Muse tap, swipe and type on your iPhone — no extra hardware.**

MuseGhost turns the iPhone itself into a Muse gadget. The phone pairs with
itself through iOS developer services over a local loopback tunnel, so your
Muse can see the screen and send taps, swipes and text. No ESP32 board, no
second device, no jailbreak.

Unofficial community project. Not affiliated with or endorsed by Meta or
Apple. "Muse" is Meta's product; this app just speaks the Muse Gadget
protocol to your own account.

## How it works

- **Loopback tunnel:** the official [WireGuard](https://apps.apple.com/app/wireguard/id1441195209)
  app (free, open source) connects to a small WireGuard responder built into
  MuseGhost itself. Only `10.7.0.1/32` enters the tunnel, so normal traffic
  and DNS are untouched. No Network Extension entitlement, which means a
  free Personal Team can sign the app.
- **Input:** taps, swipes and typing go through the same iOS developer
  services path as [Mobile Dive](https://github.com/PallavAg/mobile-dive),
  which this project forks.
- **Brain:** your own Muse, over the Muse Gadget link (BLE pairing + Noise).
  The upstream OpenAI/OpenRouter/on-device brains are disabled.
- **Safety gate:** sending, posting, paying or deleting stops for an
  Allow / Don't Allow prompt on the iPhone. No answer means no.

## Status

Early. The gadget command layer, safety gate, WireGuard loopback responder,
Muse Gadget transport (BLE pairing v5, Noise XX session,
`/api/gadget/control` framing and `GhostDispatcher` routing), and live
`GhostPhone` wiring to `FlightLive` (screen JPEG + Vision OCR, gesture
input gate, Japanese clipboard-paste fallback via `rr_device_paste`,
`OwnerAsk` gate prompt, lifecycle/health checks) are in place and covered
by offline tests in CI. On-device verification (free signing, WireGuard
connect, Check connection, Test one tap, BLE pairing against the live Muse
app, Japanese input, and gate prompt) is still pending.

## Build

Xcode 27.3, XcodeGen, Rust 1.95.0. From the repository root:

```sh
rustup toolchain install 1.95.0
rustup target add --toolchain 1.95.0 aarch64-apple-ios
FLIGHT_FETCH_LOCKED=1 bash Tools/prepare.sh
open build/TestFlight/src/MuseGhost.xcodeproj
```

`make test` runs the offline checks. See [Docs/Development.md](Docs/Development.md)
and [Docs/MuseGhost.md](Docs/MuseGhost.md) for the fork's design notes.

## Credits and license

Fork of [PallavAg/mobile-dive](https://github.com/PallavAg/mobile-dive)
(Apache-2.0); the upstream README is kept at
[Docs/Upstream-README.md](Docs/Upstream-README.md). The WireGuard responder is
an original implementation from the WireGuard protocol specification; no
AGPL/GPL code is included. Licensed under Apache-2.0, see [LICENSE](LICENSE)
and [NOTICE](NOTICE).
