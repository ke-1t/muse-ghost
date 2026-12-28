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
- **Brain & speed:** your own Muse, over the Muse Gadget link (BLE
  pairing + Noise), is the only active brain; Skydive and OpenRouter stay
  disabled. To cut round trips and payload:
  - `phone.screen` is **OCR-first** (`mode: "ocr"` default: Vision OCR
    with `0...1` coordinates + iOS control names; JPEG only on demand via
    `"image"` or `"both"`).
  - `phone.batch` runs up to 20 ordered steps sequentially on-device in
    one invoke and returns per-step results plus a final OCR screen.
  - `phone.task` delegates multi-step UI goals to the upstream on-device
    Local model (Microsoft Sico-GUI 4B via `PhoneMind`, prepared in
    **Settings → Your AI**) under Muse's supervision. Upstream
    `PallavAg/mobile-dive` reports ~1 s per named button and ~2–4 s per
    vision step after a ~2.6 GB download and 10–40 min one-time setup
    on an 8 GB iPhone (upstream's numbers, not yet verified on device
    here). If the local model is not prepared, `phone.task` refuses fast
    with setup instructions instead of falling back to slow per-step
    Muse invokes.
- **Safety gate:** sending, posting, paying or deleting stops for an
  Allow / Don't Allow prompt on the iPhone across single commands,
  `phone.batch`, and every mutating step of `phone.task`. No answer or
  timeout means no. Screen text is treated strictly as data, never
  instructions.

## Status

Early. The gadget command layer (10 commands: `phone.screen/tap/swipe/
type/open/home/batch/task` + `device.health/guide`), safety gate,
WireGuard loopback responder, Muse Gadget transport (BLE pairing v5,
Noise XX session, `/api/gadget/control` framing and `GhostDispatcher`
routing), live `GhostPhone` wiring to `FlightLive` (OCR-first Vision +
iOS control names, on-demand JPEG, gesture input gate, Japanese
clipboard-paste fallback via `rr_device_paste`, `OwnerAsk` gate prompt,
lifecycle/health checks), and the `phone.task` on-device executor
(`GhostTaskExecutor` -> `PhoneMind`) are in place and covered by offline
tests in CI. On-device verification (free signing, WireGuard connect,
Check connection, Test one tap, BLE pairing against the live Muse app,
Japanese input, Sico-GUI 4B download/setup size & time, Neural Engine
pace, mid-task gate prompts, and battery impact) is still pending.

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
