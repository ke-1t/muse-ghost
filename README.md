# MuseGhost 👻

**Let your Muse operate your iPhone and your Mac — no extra hardware.**

MuseGhost turns an iPhone or a Mac directly into a Muse gadget over the
Muse Gadget protocol (BLE pairing v5 + Noise XX + `/api/gadget/control`).
No ESP32 board, no jailbreak, no paid Network Extension entitlement.

Unofficial community project. Not affiliated with or endorsed by Meta,
Apple, or OpenAI. "Muse" is Meta's product; this app just speaks the
Muse Gadget protocol to your own account.

## Platforms

### MuseGhost for iPhone (`jp.studiolouis.museghost`)
- **Loopback tunnel:** the official [WireGuard](https://apps.apple.com/app/wireguard/id1441952209)
  app (free, open source) connects to a small WireGuard responder built into
  MuseGhost itself. Only `10.7.0.1/32` enters the tunnel, so normal traffic
  and DNS are untouched. No Network Extension entitlement, which means a
  free Personal Team can sign the app.
- **Input:** taps, swipes and typing go through the same iOS developer
  services path as [Mobile Dive](https://github.com/PallavAg/mobile-dive),
  which this project forks.
- **In-app chat & voice:** type or speak directly in MuseGhost on iPhone
  (text + on-device Apple Speech recognition in Japanese/English matching
  the selected app language). Messages go to your paired Muse over the
  existing Noise XX session via the Muse Gadget SDK Link chat endpoints
  (`POST /chat/stream` and `POST /chat/subscribe`) in a dedicated per-device
  side chat (UUID stored in Keychain with the pairing record); streamed
  assistant replies appear directly in the app.
- **Commands (10):** `phone.screen` (OCR-first default, JPEG on demand),
  `phone.tap`, `phone.swipe`, `phone.type` (Japanese via clipboard paste),
  `phone.open`, `phone.home`, `phone.batch` (1–20 steps), `phone.task`
  (hybrid on-device executor via Microsoft Sico-GUI 4B / `PhoneMind`,
  prepared in **Settings → Your AI**), `device.health`, `device.guide`.

### MuseGhost for Mac (`jp.studiolouis.museghost.mac`)
- **No VPN, no Network Extension, no board:** runs directly as a native
  SwiftUI window + menu-bar app on macOS 15+, sharing the exact same
  Muse Gadget transport (`GhostNoise`, `GhostPairing`, `GhostBLEPeripheral`,
  `GhostSession`, `GhostLink`) and `GhostSafetyGate` as iPhone.
- **Capture & input:** `ScreenCaptureKit` + Vision OCR + Accessibility
  controls on the main display (`0...1` upright coordinates; multi-display
  is main display only in v1), `CGEvent` click/type/key (Japanese via
  `Cmd+V` clipboard paste fallback), and `NSWorkspace` app launch.
- **In-app chat:** type instructions to your paired Muse directly in the
  MuseGhost Mac window (`Chat with Muse` card) over the same Link chat
  stream (`POST /chat/stream` + `POST /chat/subscribe`) with streamed
  replies rendered in-app.
- **Commands (8):** `mac.screen` (OCR-first default, JPEG on demand),
  `mac.click`, `mac.type`, `mac.key` (named keys & shortcuts), `mac.open`
  (name or bundle ID), `mac.batch` (1–20 ordered steps), `device.health`,
  `device.guide`. (`mac.task` on-device executor is future work.)
- **Two manual macOS permissions (TCC):** MuseGhost for Mac is
  non-sandboxed and requires the owner to grant two permissions manually in
  **System Settings → Privacy & Security**:
  1. **Screen & System Audio Recording** — required for `mac.screen`.
  2. **Accessibility** — required for `mac.click`, `mac.type`, `mac.key`,
     and reading UI control names.
  Missing permissions are reported by `device.health` and refused clearly
  rather than silently no-oping.

## Brain, speed & safety (both platforms)

- **Brain:** your own Muse, over the Muse Gadget link (BLE pairing +
  Noise XX), is the only active brain; Skydive and OpenRouter stay disabled.
- **Speed first:**
  - `phone.screen` / `mac.screen` default to **OCR-first** (`mode: "ocr"`):
    Vision OCR with `0...1` coordinates + accessibility control names; JPEG
    only on demand (`"image"` or `"both"`).
  - `phone.batch` / `mac.batch` run up to 20 ordered steps sequentially in
    one invoke and return per-step results plus a final OCR screen.
  - On iPhone, `phone.task` delegates multi-step UI goals to the upstream
    on-device Local model (Microsoft Sico-GUI 4B via `PhoneMind`). Upstream
    `PallavAg/mobile-dive` reports ~1 s per named button and ~2–4 s per
    vision step after a ~2.6 GB download and 10–40 min one-time setup on an
    8 GB iPhone (upstream's numbers, not yet verified on device here). If
    the local model is not prepared, `phone.task` refuses fast with setup
    instructions.
- **Safety gate:** sending, posting, paying or deleting stops for an
  **Allow / Don't Allow** prompt on the iPhone or Mac across single
  commands, batches, and every mutating step of `phone.task`. No answer or
  timeout means refuse. Screen text is treated strictly as data, never
  instructions.
- **UI language (Japanese / English):** both the iPhone and Mac apps
  support **System / 日本語 / English** (default: **System**). Switch
  anytime in **Settings → Language** on iPhone or in the **Settings**
  card / **Settings (⌘,)** / menu bar on Mac; changes apply immediately
  without restarting. Machine-facing gadget command names and
  `device.guide` stay in English.

## Install from CI artifacts

GitHub Actions builds unsigned artifacts on every push to `main`:

- **Mac (`MuseGhostMac-unsigned.zip`):**
  1. Download `MuseGhostMac-unsigned-zip` from the latest CI run and unzip
     `MuseGhostMac.app`.
  2. Because the CI artifact is unsigned, macOS Gatekeeper will block a
     plain double-click. Either sign it locally with your own free Personal
     Team in Xcode (see **Build** below), or remove the quarantine attribute
     and ad-hoc sign locally before launching:
     ```sh
     xattr -dr com.apple.quarantine MuseGhostMac.app
     codesign --force --deep --sign - MuseGhostMac.app
     open MuseGhostMac.app
     ```
  3. Grant **Screen & System Audio Recording** and **Accessibility** in
     **System Settings → Privacy & Security** (click **Grant…** in the app,
     then **Refresh**; macOS may require restarting the app after granting
     Screen Recording).
  4. Click **Pair with Muse** to pair this Mac over Bluetooth (`MG-mac`)
     from the Muse app on your phone (or paste pairing JSON), then click
     **Connect**.
- **iPhone (`MuseGhost-unsigned.ipa`):**
  1. Download `MuseGhost-unsigned-ipa` from CI and sign with a free
     Personal Team (or build directly from Xcode below).
  2. Complete Developer Mode pairing and export `MuseGhost-Loopback.conf`
     into the official **WireGuard** app under **Settings → Connection**.
  3. **Pair with Muse (no third-party pairing tool needed):**
     - **Recommended (via MuseGhost for Mac):** open **MuseGhost** on
       your Mac, click **Export iPhone Pairing JSON**, enter a Muse SDK
       token (`mgst_…` from `gadgets.muse.ai`), and start pairing
       (`MG-ios`). In the official **Muse** app on your iPhone, enable
       **Settings → Devices → Developer mode → Allow community devices**,
       tap **Add Device**, choose **`MG-ios`**, and pick **Use current
       connection**. Copy the exported pairing JSON (ephemeral, never
       saved to disk, never disturbs your Mac's own pairing) and paste it
       into MuseGhost on your iPhone under **Settings → Connection → Pair
       with Muse → Method 1** (or tap **Scan QR code** if pairing via a
       QR-emitting helper such as Muse Pair).
     - **Without a Mac:** use Method 2 on the iPhone pairing screen to
       advertise `MG-ios` over Bluetooth and pair from a second phone
       running the Muse app.

## Build

### Mac (fast — no Rust, WebRTC, or CoreAIModels needed)

Xcode 27.3 and XcodeGen on macOS:

```sh
brew install xcodegen
bash Tools/prepare-mac.sh
open build/Mac/src/MuseGhostMac.xcodeproj
```

Select the `MuseGhostMac` scheme, pick your free Personal Team (or run
unsigned locally), and press Run.

### iPhone

Xcode 27.3, XcodeGen, Rust 1.95.0. From the repository root:

```sh
rustup toolchain install 1.95.0
rustup target add --toolchain 1.95.0 aarch64-apple-ios
FLIGHT_FETCH_LOCKED=1 bash Tools/prepare.sh
open build/TestFlight/src/MuseGhost.xcodeproj
```

`make test` runs all offline checks (including both iPhone and Mac gadget
suites). See [Docs/Development.md](Docs/Development.md) and
[Docs/MuseGhost.md](Docs/MuseGhost.md) for the fork's design notes.

## Status

Early. Both the iPhone gadget layer (10 commands: `phone.*` + `device.*`,
WireGuard loopback responder, BLE v5 + Noise XX transport, `FlightLive`
wiring, `phone.task` executor) and the Mac gadget app (8 commands:
`mac.*` + `device.*`, shared BLE v5 + Noise XX transport + safety gate,
ScreenCaptureKit + Vision OCR + Accessibility + CGEvent input, SwiftUI
window + menu bar app) are implemented and covered by offline tests and
unsigned CI builds. Live verification on a physical iPhone and a live Mac
against the Muse service is still pending (see [Docs/MuseGhost.md](Docs/MuseGhost.md#unverified)).

## Credits and license

Fork of [PallavAg/mobile-dive](https://github.com/PallavAg/mobile-dive)
(Apache-2.0); the upstream README is kept at
[Docs/Upstream-README.md](Docs/Upstream-README.md). The WireGuard responder is
an original implementation from the WireGuard protocol specification; no
AGPL/GPL code is included. Licensed under Apache-2.0, see [LICENSE](LICENSE)
and [NOTICE](NOTICE).
