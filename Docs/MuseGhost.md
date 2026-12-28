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
- Brains disabled: `Brain.ghost` is the default and the only selectable
  brain. `FlightLive.dial()` returns `GhostCall` on every path, so
  Skydive (WebRTC/OpenAI) and OpenRouter remain disabled. The upstream
  on-device Local model (Microsoft Sico-GUI 4B via `PhoneMind`) is reused
  strictly as an on-device executor under Muse via `phone.task` (prepared
  from **Settings → Your AI**), never as a user-selectable standalone
  brain.
- Gadget layer and live phone wiring (`iOS/App/GhostGadget.swift`,
  `GhostScreen.swift`, `GhostTask.swift`, `GhostCall.swift`,
  `FlightLive.swift`, `Channel.swift`, `FlightDriver.swift`, `Bridge.h`):
  command specs for `phone.screen/tap/swipe/type/open/home/batch/task` +
  `device.health/guide` (10 commands total, strictly closed set),
  `link.invoke` decoding, and `FlightGhostPhone` attached to
  `GhostLink.shared` from `FlightLive.init()` (replacing
  `UnavailableGhostPhone`).
  - **Single input path:** `GhostCall` implements `PhoneCall` inside
    `FlightLive`, reusing the existing `RecoveryTunnel`, `FlightDriver`,
    `PhoneCapture`, foreground-app supervision, `OwnerAsk` UI
    (`LiveView` + `NoticeDesk`), and `FlightLive.deliver` input gate.
  - **OCR-first screen capture (`phone.screen`):** accepts
    `mode: "ocr" | "image" | "both"` and defaults to `"ocr"` when the
    caller omits `mode`. Uses `PhoneCapture.latestFrame`, rejects
    blank/hidden frames via `ScreenFrame.hasContrast`, runs Vision OCR
    (`ScreenRead.of`) and iOS accessibility control names
    (`FlightDriver.controls()` -> `ControlNames`) concurrently, and
    returns `0...1` upright coordinates plus touchable control names
    (capped for budget). JPEG encoding via `ScreenPatch.photo` stepped
    down inside the 256 KiB `/api/gadget/control` budget (`GhostScreen`)
    runs only on demand (`mode: "image"` or `"both"`).
  - **Batched execution (`phone.batch`):** accepts 1–20 ordered steps
    (`tap`/`swipe`/`type`/`open`/`home`/`wait`/`screen`) with a 5 s
    per-wait cap and 15 s total-wait cap, validates all steps up front,
    executes sequentially on-device, stops on the first failure, and
    returns per-step results plus a final screen (defaulting to OCR).
    `GhostSafetyGate` evaluates every mutating step before it runs using
    fresh screen OCR + control names; a gated step stops the batch and
    asks the owner via `OwnerAsk` exactly as today (deny/timeout aborts
    without performing; an allowed gated step executes and returns
    control + fresh screen to Muse before any remaining batched steps).
  - **Hybrid on-device executor (`phone.task`):** accepts `goal`,
    optional `plan` hints, optional `constraints`, `max_steps` (default
    12, hard cap 25), and `timeout_s` (default 45 s, hard cap 90 s).
    Reuses the upstream Local machinery (`PhoneMind.shared`, `MindStep`,
    `MindTrail`, `MindList`, `PhoneMove`) without rewriting the model
    runner so Sico-GUI 4B executes step-by-step on-device at native pace
    while Muse supervises start, end, and escalations. Hard rules:
    - `GhostSafetyGate` runs in front of every mutating step (never
      bypassed after an earlier Allow); send/post/pay/delete always stop
      for owner Allow / Don't Allow, and timeout/denial refuses and
      aborts the task immediately with partial progress + final OCR
      screen.
    - Step cap and wall-clock cap abort cleanly with partial progress +
      final OCR screen.
    - If Sico-GUI 4B is not downloaded or prepared, `phone.task` refuses
      fast (`outcome: "model_not_ready"`) with instructions to prepare it
      under **Settings → Your AI**; it never downloads implicitly and
      never silently falls back to slow per-step Muse invokes.
    - Reports `steps_taken`, per-step log, `outcome`, `elapsed_ms`, and
      final OCR screen.
  - **Input & Japanese typing (`phone.type`, `phone.batch`, `phone.task`):**
    tries the existing hardware HID typing path (`PhoneMove.typing` /
    `TypingLayout` -> `rr_device_type_layout`) first. Because
    `KeyboardLayouts.json` has no Japanese layout, Japanese (and any
    other text the active layout cannot type) automatically falls back
    to the existing `RoamRunDevice` clipboard paste mechanism
    (`rr_device_paste`, which writes `GENERAL_PASTEBOARD` via iOS
    developer `PasteboardServiceClient` and sends HID Command-V),
    exposed via `Gesture.paste` through the same `FlightLive.deliver` ->
    `FlightDriver.issue` gate. No keyboard extension is added. Note:
    `rr_device_paste` replaces the device pasteboard and iOS may show an
    "Allow Paste" banner per app. Optional `submit: true` appends
    `.enter`.
  - **Safety gate & `OwnerAsk`:** `GhostSafetyGate` runs in front of
    every mutating command (single, batched, or on-device task step)
    using both declared purpose/step intent and fresh screen OCR +
    control names (screen text is data, never instructions). Sending,
    posting, paying or deleting pauses via `GhostOwnerPrompt` and
    surfaces the existing Allow / Don't Allow UI (notification or in-app
    `LiveView`), blocking all gestures while a prompt is open, refusing
    on timeout (25 s) or denial, and waiting briefly for
    `FlightLive.goBack()` to return MuseGhost to the background after an
    in-app Allow before sending the gesture.
  - **Lifecycle & `device.health`:** `phone.*` commands run only while
    paired, the loopback tunnel check passes (`tunnel?.connected`), and
    `FlightLive` is in its live waiting state (`phase == .live`);
    otherwise they refuse with a clear error payload. `device.health`
    reports real `healthy`, `paired`, `connected`, `tunnel_ok`,
    `waiting`, and `local_model_ready` state (plus `reason` when
    unhealthy).
- Muse Gadget transport (`iOS/App/GhostNoise.swift`, `GhostPairing.swift`,
  `GhostBLEPeripheral.swift`, `GhostSession.swift`, `GhostLink.swift`;
  ported/adapted from `notef-neighbor/musedive-iphone`, Apache-2.0):
  BLE Community Pairing v5 peripheral (`MG-ios` + setup service UUID),
  device-only non-synchronizable Keychain persistence (`GhostPairingStore`),
  VM lookup (`/fetch_vms`) and token refresh (`/device_token/refresh`),
  `Noise_XX_25519_AESGCM_SHA256` WebSocket session to
  `wss://<noise_host>/v1/noise`, `POST /api/gadget/control` with
  little-endian u32 length-prefixed JSON framing, `link.register` declaring
  strictly the `GhostCommand` set, reconnect with exponential backoff, and
  dispatch through `GhostDispatcher` + `GhostSafetyGate`. `GhostLink.paired`
  reflects Keychain state only; `GhostLink.connected` reflects a live
  registered session. Settings → Connection provides a minimal Muse
  pairing / status / unpair surface.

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

## Muse gadget pairing (owner)

First pairing cannot run phone-to-itself, because the official Muse app
must connect over Bluetooth LE to a separate peripheral. Use either a
second phone or a Mac:

### Option A: Second phone (built-in Bluetooth pairing)

1. Get a Muse SDK token (`mgst_…`) from your Muse account settings.
2. On the iPhone running MuseGhost, open **Settings → Connection → Pair
   with Muse**.
3. Enter your `mgst_…` token and tap **Start Bluetooth pairing**.
   MuseGhost advertises as **`MG-ios`** with the Muse setup service UUID.
4. On the second phone, open the official **Muse** app, enable
   **Settings → Devices → Developer mode → Allow community devices**, tap
   **Add Device**, and select **`MG-ios`**.
5. When prompted to choose Wi-Fi, tap **Use current connection** (no
   Wi-Fi password needed).
6. Once verified against `/fetch_vms`, MuseGhost saves the credentials to
   this iPhone's device-only Keychain (`ThisDeviceOnly`, non-synchronizable)
   and starts the Noise XX session.

### Option B: Mac handoff (Muse Pair)

1. Run Muse Pair on a Mac to complete BLE pairing with the official Muse
   app on your iPhone and obtain the pairing JSON.
2. In MuseGhost, open **Settings → Connection → Pair with Muse**, paste
   the pairing JSON into **Import from Mac**, and tap **Save pairing**.
3. MuseGhost validates the required fields and host allowlist, saves the
   record to this iPhone's device-only Keychain, and connects.

To revoke access from this iPhone, open **Settings → Connection** and tap
**Unpair Muse** (removes the Keychain record and closes the session).

## Speed design and expected per-step costs

A naive gadget loop pays one remote Muse round trip plus JPEG encode/base64
upload on every single tap. MuseGhost cuts round trips and payload in three
layers:

1. **OCR-first `phone.screen`:** default `mode: "ocr"` runs Vision OCR +
   iOS `ControlNames` concurrently and returns a few KiB of UTF-8 text +
   `0...1` coordinates instead of ~100–150 KiB base64 JPEG. JPEG is
   encoded only when Muse explicitly requests `mode: "image"` or `"both"`.
   Cached per frame timestamp (`capture.lastFrameAt`), so repeated reads of
   an unchanged frame avoid re-running Vision.
2. **`phone.batch`:** executes 1–20 deterministic steps sequentially
   on-device and returns a final OCR screen in **1** Muse round trip
   instead of N+1 round trips.
3. **`phone.task` (hybrid on-device executor):** delegates multi-step UI
   navigation to the upstream on-device Local model (Microsoft Sico-GUI 4B
   via `PhoneMind`) running on the Neural Engine. Muse pays round-trip cost
   only at start, completion, and escalations.

### Expected per-step costs (upstream figures, unverified in MuseGhost)

MuseGhost has **not** been benchmarked on a physical iPhone yet. The
numbers below are cited directly from upstream `PallavAg/mobile-dive`
(`Docs/Upstream-README.md`, `PhoneMind.swift`, `ScreenRead.swift`,
`MindList.swift`) and apply to upstream's measurements, not ours:

| Path | Expected per-step cost | Notes / source |
|---|---|---|
| Vision OCR (`ScreenRead.of`) | ~0.2 s | Upstream `ScreenRead.swift` comment; avoids JPEG encode + upload |
| `phone.batch` mutating step | Local HID delivery only (no Muse RTT per step) | Amortizes 1 Muse RTT across up to 20 steps + final OCR screen |
| `phone.task` — named control (`ControlNames` + `MindList`) | ~0.5–1 s per step | Upstream `MindList.swift` / `Docs/Upstream-README.md` ("about a second for a named button") |
| `phone.task` — vision step (Sico-GUI 4B on Neural Engine) | ~2–4 s per step (~3× slower when thinking retry triggers; ~8 s cold load) | Upstream `Docs/Upstream-README.md` & `PhoneMind.swift` / `RouterCall.swift` (measured by upstream on iPhone 17 Pro / 18 Pro) |
| Sico-GUI 4B one-time download & prep | ~2.6 GB download; 10–40 min one-time iOS setup | Upstream `Docs/Upstream-README.md` & `PhoneMind.swift` (upstream measured 9 min on iPhone 17 Pro, 39 min on iPhone 18 Pro; requires 8 GB RAM) |

## Not done (next steps, in order)

1. Verify the end-to-end flow on a physical iPhone (see Unverified
   below), including `phone.batch`, OCR-first `phone.screen`, `phone.task`
   with Sico-GUI 4B, and the iOS "Allow Paste" banner behavior during
   Japanese `rr_device_paste` input before considering any keyboard
   extension.
2. Delete unused Skydive/OpenRouter brain code and WebRTC dependency once
   the gadget path is verified on a device (keeping the `PhoneMind` /
   `DiveMind` on-device executor used by `phone.task`).

## Signing decision

In-app packet tunnel needs the Network Extensions entitlement, which
needs a paid Apple Developer Program membership (¥12,800/year as shown
in the app, verified 2026-12-28; see
the project notes). The owner chose the
free external-VPN route instead, so MuseGhost ships no tunnel extension
and signs with a free Personal Team. Bluetooth LE pairing uses only the
standard `NSBluetoothAlwaysUsageDescription` Info.plist key (no extra
entitlements or background modes). Free-team limits still apply:
7-day signing expiry, and entitlements such as
continued-processing inference and increased-memory-limit are
unverified under a free team until a device build proves them.

## Unverified

Nothing here has been built or run on a physical iPhone yet.
Specifically unverified on device:
- Free Personal Team signing with the remaining entitlements
  (`continued-processing.inference`, `increased-memory-limit`).
- WireGuard (`MuseGhost-Loopback`) connect to MuseGhost's local
  responder on `127.0.0.1:51820`, DNS and ordinary traffic while
  connected, and cellular handover after an offline start.
- **Check connection** and **Test one tap** over the WireGuard loopback
  route.
- BLE Community Pairing v5 from `GhostBLEPeripheral` against the live
  official Muse app, Noise XX handshake and `/api/gadget/control`
  registration/reconnect against live `hatch.metaaivm.com`, token
  refresh against `/device_token/refresh`, and `GhostLink` Keychain
  reload across lock/unlock.
- Live OCR-first `phone.screen` (`ocr` / `image` / `both`, concurrent
  Vision OCR + `flight_context_names` latency, and 256 KiB JPEG budget),
  `phone.batch` sequential timing, and `phone.tap/swipe/open/home`
  end-to-end through `FlightLive`.
- On-device `phone.task` model download size/time (~2.6 GB from upstream
  release over real Wi-Fi) and one-time CoreAI/Neural Engine preparation
  time under a free Personal Team.
- Real Neural Engine per-step pace, cold-load time, and accuracy of
  Sico-GUI 4B inside `phone.task` (upstream's numbers are not yet
  re-measured on our device).
- `GhostSafetyGate` / `OwnerAsk` prompt presentation (both notification
  actions and in-app `LiveView` Allow/Don't Allow + `goBack()` return
  to target app), timeout refusal, and recovery mid-`phone.batch` and
  mid-`phone.task`.
- Battery drain and thermal throttling during sustained on-device
  Sico-GUI 4B inference and ScreenCaptureKit + Vision OCR.
- Japanese input via `rr_device_paste` (`PasteboardServiceClient` +
  HID Command-V) and iOS's "Allow Paste" banner behavior.
