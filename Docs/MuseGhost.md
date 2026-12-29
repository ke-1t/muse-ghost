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
- In-app Link chat & on-device voice input (`iOS/App/GhostChat.swift`,
  `GhostSpeech.swift`, `GhostNoise.swift`, `GhostSession.swift`,
  `GhostLink.swift`, `LiveView.swift`, `GhostCall.swift`, `FlightLive.swift`,
  `macOS/App/MuseGhostMacApp.swift`, `GhostMacController.swift`; wire shapes
  ported from `facebookincubator/muse-gadget-sdk` `link_client.py`,
  `muse_turn.py`, `terminal_chat.py`, and `noise/transport.py`, Apache-2.0):
  - **Dedicated side-chat `session_id`:** a UUIDv4 `chat_session_id` is
    generated once per paired device and persisted in device-only Keychain
    inside `GhostPairingRecord` (legacy stored records migrate once on load;
    ephemeral iPhone pairing JSON exports omit `chat_session_id` so each
    device gets its own isolated UUID). Sending to a fresh UUID creates a
    dedicated Muse side chat.
  - **Multiplexed Noise XX chat streams:** `GhostNoiseTransport.encryptHTTPRequest`
    and `GhostNoiseSession` multiplex `POST /chat/stream` (attributed via
    `device_id: node_id` so Muse routes gadget commands back to this device)
    and `POST /chat/subscribe` (NDJSON event stream, 256 KiB line cap,
    malformed-line resilient) on the `.daemon` service alongside the
    `.gadget` `/api/gadget/control` stream, sharing the strictly ordered
    outbound Noise queue and existing exponential reconnect backoff.
  - **Foreground subscription & reducer (`GhostChatReducer`):** subscribes
    while the app is in foreground (cancelling only the `/chat/subscribe`
    stream when backgrounded while keeping `/api/gadget/control` alive),
    handles HTTP 404 cleanly before a brand-new side chat's first message
    and immediately subscribes after the first `send_chat`, suppresses local
    `message.user` echoes by acknowledged message ID, merges live
    `delta.message_start` / `delta.text_append` / `delta.message_done` with
    canonical `message.assistant` (`assistant-msg-` prefix) rows while
    filtering `commentary` transcript items, and tracks `agent.status` /
    `task.status` activity. No `/chat/history` endpoint exists in the SDK, so
    history stays in-memory for the active app session.
  - **iPhone text + on-device voice UI (`LiveView`, `GhostSpeechRecognizer`):**
    Home screen text field + mic tap-toggle + send button (shown both when
    ready/idle and during a live screen-sharing session) with clear
    recording state (live partial transcript, red stop-and-send, cancel) and
    scrollable sent bubbles + streamed Muse replies. Voice uses Apple
    `Speech.framework` strictly on-device (`requiresOnDeviceRecognition`,
    `ja-JP` / `en-US` per `AppLanguage`), with localized `en`/`ja`
    `NSMicrophoneUsageDescription` and `NSSpeechRecognitionUsageDescription`.
    During a live screen-sharing session, `GhostSpeechRecognizer` taps
    `GhostVoice`'s existing 48 kHz mono Int16 PCM stream instead of opening a
    competing `AVAudioEngine` / `AVAudioSession`.
  - **Mac text chat UI (`MuseGhostMacApp`, `GhostMacController`):**
    `Chat with Muse` card in the main window with scrollable sent/assistant
    bubbles, live streaming replies, activity status, and text input.
  - **Safety unchanged:** owner text/voice input is treated as owner
    instruction to their own Muse; `GhostSafetyGate`, foreground checks, and
    sensitive-screen protections remain untouched, and no tokens, credentials,
    or chat messages are logged.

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
must connect over Bluetooth LE to a separate peripheral. Choose **either**
Method 1 (recommended) or Method 2:

### Method 1: Via MuseGhost for Mac (recommended)

No third-party pairing app is required — MuseGhost for Mac includes a built-in
ephemeral iPhone pairing exporter (`Export iPhone Pairing JSON` /
`iPhone用ペアリングJSONを書き出す`) that never overwrites or disturbs the Mac's
own Muse pairing record:

1. Issue a Muse SDK token (`mgst_…`) at `gadgets.muse.ai`.
2. Open **MuseGhost** on your Mac, click **Export iPhone Pairing JSON**,
   enter the `mgst_…` token there (do **not** enter the SDK token in
   MuseGhost on the iPhone — that field is only for Method 2), and click
   **Start iPhone Pairing**. The Mac advertises over BLE with the exact
   iPhone identity (`MG-ios`, setup service UUID `7fdd3d1c-…`, Community
   Pairing v5) using separate ephemeral keys.
3. On your iPhone, open the official **Muse** app, enable **Settings →
   Devices → Developer mode → Allow community devices**, tap **Add
   Device**, select **`MG-ios`**, and choose **Use current connection**
   for Wi-Fi.
4. Once BLE verification and the one-shot ephemeral Noise XX
   `link.register` (`MuseGhost iPhone`) finish, MuseGhost for Mac clears
   the token field and displays the pairing JSON in memory only (never
   saved to disk). Click **Copy Pairing JSON** — do not share, post, or
   screenshot it — and click **Clear JSON** (or close the panel) when done.
5. In MuseGhost on the iPhone, open **Settings → Connection → Pair with
   Muse**, paste the pairing JSON into Method 1 (or tap **Scan QR code**
   to scan a pairing QR code such as from Muse Pair via VisionKit
   `DataScannerViewController` with an `AVFoundation` fallback — both
   feed the same JSON validator), and tap **Save pairing**.
   MuseGhost validates the required fields and host allowlist, saves the
   record to this iPhone's device-only Keychain (`ThisDeviceOnly`,
   non-synchronizable), and connects.

### Method 2: Bluetooth via a second phone (only without a Mac)

1. Issue a Muse SDK token (`mgst_…`) at `gadgets.muse.ai`.
2. On the iPhone running MuseGhost, open **Settings → Connection → Pair
   with Muse**, enter your `mgst_…` token in the Method 2 field, and tap
   **Start Bluetooth pairing**. MuseGhost advertises as **`MG-ios`** with
   the Muse setup service UUID.
3. On the second phone, open the official **Muse** app, enable
   **Settings → Devices → Developer mode → Allow community devices**, tap
   **Add Device**, and select **`MG-ios`**.
4. When prompted to choose Wi-Fi, tap **Use current connection** (no
   Wi-Fi password needed).
5. Once verified against `/fetch_vms`, MuseGhost saves the credentials to
   this iPhone's device-only Keychain (`ThisDeviceOnly`, non-synchronizable)
   and starts the Noise XX session.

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

## MuseGhost for Mac (`jp.studiolouis.museghost.mac`)

MuseGhost for Mac registers the owner's Mac as a Muse gadget using the
exact same transport and safety layers as iPhone — shared, not forked:

- **Shared core (`iOS/App/` compiled into both targets):**
  `GhostCore.swift` (`GhostSafetyGate`, `GhostOwnerPrompt`, `GhostJSONValue`,
  `GhostScreenMode`, `GhostControlItem`, `GhostScreenCapture`,
  `GhostBatchLimits`, `GhostMessageHandler`), `OwnerAsk.swift`,
  `GhostNoise.swift`, `GhostPairing.swift`, `GhostBLEPeripheral.swift`,
  `GhostSession.swift`, `GhostLink.swift`, `ScreenFrame.swift`,
  `ScreenPatch.swift`, and `GhostScreenCore.swift`.
  - Parameterized via `GhostLinkProfile` (`.iPhone` vs `.mac`) so Mac
    registers `MuseGhost Mac` (`model_id: "museghost-mac"`,
    `userAgent: "museghost-mac/1.0.0"`, separate Keychain service
    `jp.studiolouis.museghost.mac.muse`) and advertises over BLE as
    **`MG-mac`** (6 bytes, within the 8-byte BLE advertisement budget
    beside the 128-bit setup service UUID).
  - No Network Extension, no VPN, no WireGuard responder, no ESP32 board,
    and no Rust/WebRTC/CoreAIModels dependency.
- **Project & UI (`macOS/project.yml`, `Tools/prepare-mac.sh`,
  `macOS/App/MuseGhostMacApp.swift`, `GhostMacController.swift`,
  `GhostMacIPhoneExport.swift`):**
  - Standalone macOS 15+ XcodeGen spec (`build/Mac/src/MuseGhostMac.xcodeproj`),
    non-sandboxed (`com.apple.security.app-sandbox: false`) so `CGEvent`
    and Accessibility work under a free Personal Team or unsigned local run.
  - Compact SwiftUI main window + `MenuBarExtra` showing Muse pairing
    status, Bluetooth (`MG-mac`) & JSON pairing, a distinct ephemeral
    **Export iPhone Pairing JSON** (`MG-ios`, `GhostIPhonePairingExporter`)
    helper so first-time iPhone pairing needs no third-party tool and never
    touches the Mac's own Keychain pairing record, Connect/Disconnect,
    Unpair, Screen Recording & Accessibility TCC status with Grant/Refresh
    controls, and prominent **Allow / Don't Allow** Safety Gate prompts.
- **Commands (`macOS/App/GhostMacGadget.swift` — strictly closed 8-command set):**
  1. `mac.screen` (`mode: "ocr" | "image" | "both"`, default `"ocr"`):
     captures the **main display** (`CGMainDisplayID()`) via
     `ScreenCaptureKit` (`SCScreenshotManager.captureImage`), runs Vision
     OCR (`RecognizeTextRequest`, keeping full upright frame including menu
     bar and window toolbars) and bounded Accessibility control-tree
     collection from the frontmost app's focused window concurrently, and
     returns `0...1` top-left coordinates + controls. JPEG is encoded only
     on demand inside the shared 256 KiB frame budget.
  2. `mac.click`: `0...1` main-display coordinates, optional `button`
     (`left`|`right`|`middle`), `clicks` (`1...3`), `modifiers`.
  3. `mac.type`: pure printable single-line ASCII via chunked `CGEvent`
     Unicode events; Japanese, non-ASCII, and multiline text automatically
     fall back to `NSPasteboard.general` + `Cmd+V` (with best-effort
     clipboard restoration when unchanged), plus optional `submit: true`
     (Return).
  4. `mac.key`: named keys (`return`, `escape`, `tab`, arrows, F1–F12,
     etc.) and `+`-delimited shortcuts (`cmd+l`, `cmd+shift+p`) plus
     optional `modifiers` array and `repeat` (`1...20`).
  5. `mac.open`: opens or activates an app by display name or bundle ID via
     `NSWorkspace`, validating against path traversal and control
     characters.
  6. `mac.batch`: 1–20 ordered steps (`click`/`type`/`key`/`open`/`wait`/
     `screen`) with 5 s per-wait / 15 s total-wait caps, upfront
     validation, stop on first failure, per-step `GhostSafetyGate` check
     (stopping remaining steps after a gated action), and OCR-first final
     screen.
  7. `device.health`: reports `healthy`, `paired`, `connected`,
     `screen_recording_ok`, `accessibility_ok`, `missing_permissions`,
     `platform: "macos"`, `display_scope: "main_display_only"`, and
     explicit `reason`.
  8. `device.guide`: documents speed-first batching, OCR-first capture,
     main-display-only v1 coordinate scope, permission requirements,
     absence of `mac.task` in v1, and the safety gate.
  - **`mac.task` (future work):** intentionally not registered in v1 (no
    on-device GUI executor on Mac yet).
- **Coordinates & permissions (`macOS/App/GhostMacScreen.swift`,
  `GhostMacInput.swift`):**
  - Coordinates are `0...1` of the main display's upright frame
    (`CGDisplayBounds(CGMainDisplayID())`). Multi-display setups operate on
    the main display only in v1 (documented in `device.guide`).
  - Owner grants two TCC permissions manually in **System Settings →
    Privacy & Security**: **Screen & System Audio Recording** and
    **Accessibility**. Missing permissions produce explicit refusal errors
    rather than silent no-ops.
- **Visual identity & palette:**
  - App icons (`AppIcon` on iOS and macOS) and in-app artwork
    (`LaunchMark` and `GhostArt` on iOS; `GhostArt` on macOS) use the
    owner's **Jolly riding cursor** identity, while keeping Control
    Center / Dynamic Island (`Ghost.symbolset`) and the macOS menu bar
    (`MenuBarGhost`) as clean monochrome templates. Upstream Mobile Dive
    icon, launch art, `Skydive` symbol, and maker X logo assets are
    removed.
  - Display name is **MuseGhost** on both iOS (`CFBundleDisplayName` /
    `CFBundleName`, Control Center widget, Dynamic Island, Developer Mode
    pairing host) and macOS (`CFBundleDisplayName` / `CFBundleName`,
    menu bar, window title), keeping existing bundle identifiers
    (`jp.studiolouis.museghost`, `.Controls`, `.mac`) unchanged.
  - **Palette restored to upstream design (2026-12-29):** the earlier
    indigo/violet rebrand palette was reverted. Both iOS (`FlightPalette`,
    `LaunchInk`, `CallIsland`, `CallButton`, `StartAction`) and macOS
    (`MacPalette` + cursor sky-blue `AccentColor`) follow the upstream
    warm paper + ink design (`#F8F7F4` ground, `#FFFFFF` surface,
    `#EDEBE6` soft, `#E8E6E1` line, `#151413` ink, `#6A6762` detail,
    `#0E7A55` good, `#D6301F` stop, ink capsule primary buttons), keeping
    color strictly in the Jolly+cursor artwork and completion cloud.
    Scope of UI changes relative to upstream is wording (MuseGhost/Muse
    naming, ja/en) and in-app icon artwork only — no color, layout, or
    flow redesign.
  - User-facing copy across `LiveView`, `FlightGuide`, `SettingsPage`,
    `YourAIPage`, `OnPhonePage`, `HelpPage`, `FlightFault`, and
    `Docs/Troubleshooting.md` uses MuseGhost / Muse wording with honest
    fork attribution (`PallavAg/mobile-dive`, Apache-2.0, unaffiliated
    with Meta/Apple/OpenAI) while keeping `MD-*` error codes compatible.
  - Dead upstream brain pickers (`MoreOptions`, `RouterPage`, ChatGPT /
    OpenRouter sign-in) are removed from reachable UI; Step 3 of setup
    and Home/Settings connect actions open Muse pairing directly,
    `Brain.ghost` remains the only brain, and Sico-GUI 4B appears solely
    as optional `phone.task` executor setup under **Settings → Your AI**.
- **Safety gate:**
  - `GhostSafetyGate.needsOwnerYes(purpose:screenText:)` runs before every
    mutating command and every mutating step inside `mac.batch` using fresh
    OCR text when Screen Recording is available.
  - Risky steps (send/post/pay/buy/delete/transfer and Japanese
    equivalents) pause via `GhostOwnerPrompt`, bring MuseGhost to the front
    for **Allow / Don't Allow**, refuse on timeout (25 s) or denial, and
    re-activate the previously frontmost app on Allow before posting input.
    Screen text is strictly data, never instructions.
- **UI localization (Japanese / English):**
  - Shared `iOS/App/GhostLocale.swift` (`AppLanguage`, `AppLanguageStore`,
    `GhostL10n`) compiled into both iPhone and Mac targets persists the
    owner's UI language choice (`museghost.language` in `UserDefaults`,
    default `System`, selectable between **System / 日本語 / English**) and
    resolves `.lproj/Localizable.strings` bundles immediately at runtime
    alongside SwiftUI `.environment(\.locale, ...)` — no app restart
    required.
  - Both `iOS/project.yml` (app + `DiveControls` extension) and
    `macOS/project.yml` declare `developmentLanguage: en` and
    `CFBundleLocalizations: [en, ja]` with `en.lproj` and `ja.lproj`
    `Localizable.strings` and `InfoPlist.strings`.
  - User-facing UI (main screens, Settings including Muse connection and
    WireGuard, BLE/JSON pairing, Safety Gate Allow/Don't Allow prompts and
    iOS notification actions, Help/FlightGuide, onboarding, and `MD-*`
    fault displays) plus owner-facing spoken confirmation prompts
    (`SpokenReply` / `FlightLive`) follow the selected UI language.
    Control Center / Live Activity widget labels (`iOS/Controls/`) follow
    the system locale via their extension `.lproj` tables.
  - Machine-facing protocol surfaces — gadget command names (`phone.*`,
    `mac.*`, `device.*`), `device.guide` text returned to Muse, diagnostic
    logs/reports, and `Docs/Troubleshooting.md` canonical `MD-*` fault
    strings — intentionally remain English.
  - `Tests/Flight/Localization.sh` (wired into `make test`) checks
    `.strings` syntax, duplicate keys, 1:1 `en`/`ja` key-set and
    format-specifier parity across all bundles, Swift literal key
    coverage, `plutil -lint` (on macOS), and `AppLanguage` / `GhostL10n`
    unit tests (`Tests/Flight/Localization.swift`).

## Not done (next steps, in order)

1. Verify the end-to-end iPhone flow on a physical iPhone (see Unverified
   below), including `phone.batch`, OCR-first `phone.screen`, `phone.task`
   with Sico-GUI 4B, and the iOS "Allow Paste" banner behavior during
   Japanese `rr_device_paste` input before considering any keyboard
   extension.
2. Verify MuseGhost for Mac live on a Mac (unsigned zip & Personal Team
   run, Screen Recording + Accessibility TCC flow, BLE `MG-mac` pairing
   from the Muse app, Noise XX registration, ScreenCaptureKit + Vision OCR
   + AX control names, Japanese `Cmd+V` paste fallback, and Safety Gate
   window focus/re-activation).
3. Delete unused Skydive/OpenRouter brain code and WebRTC dependency once
   the iPhone gadget path is verified on a device (keeping the `PhoneMind`
   / `DiveMind` on-device executor used by `phone.task`).
4. Future work: add an on-device Mac executor (`mac.task`) and
   multi-display support after v1 Mac verification.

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
- Live Link chat (`POST /chat/stream` + `POST /chat/subscribe`) with a fresh
  Keychain `chat_session_id` UUID (404-before-first-send -> create side chat
  -> subscribe -> streamed `delta.text_append` / `message.assistant` replies)
  and on-device Apple Speech recognition (`ja-JP` / `en-US`) both idle and
  tapping live `GhostVoice` PCM during a screen-sharing session.

Specifically unverified on a live Mac (`MuseGhostMac`):
- Installing and launching `MuseGhostMac-unsigned.zip` (Gatekeeper
  quarantine removal / ad-hoc signing) and signing with a free Personal
  Team in Xcode.
- Manual TCC grant flow for **Screen & System Audio Recording** and
  **Accessibility** (including app restart behavior after granting Screen
  Recording and `CGPreflightScreenCaptureAccess` / `AXIsProcessTrusted`
  refresh).
- BLE Community Pairing v5 from macOS `CBPeripheralManager` (`MG-mac`)
  against the official Muse app on a phone, Keychain persistence under
  `jp.studiolouis.museghost.mac.muse` without entitlements, and live Noise
  XX `/api/gadget/control` registration with `model_id: "museghost-mac"`.
- Ephemeral **Export iPhone Pairing JSON** flow (`MG-ios` BLE advertising
  from macOS + one-shot Noise XX `link.register` as `MuseGhost iPhone` +
  JSON handoff into MuseGhost on iPhone) against the live official Muse app
  while keeping the Mac's own pairing record undisturbed.
- Live `SCScreenshotManager.captureImage` main-display capture on single-
  and multi-display Macs, Vision OCR latency & coordinate accuracy on
  Retina scaling, and Accessibility BFS control extraction across native
  AppKit, Catalyst, browser, and Electron windows.
- Live `CGEvent` mouse clicks (single/double/right/modifiers), direct
  ASCII typing, Japanese `NSPasteboard` + `Cmd+V` paste fallback and
  clipboard restoration timing, `mac.key` shortcuts across non-US/JIS
  keyboards, and `mac.open` across `/Applications` and running apps.
- Live Safety Gate prompt window activation (`NSApp.activate()` +
  `openWindow(id: "main")` when minimized or menu-bar-only), timeout
  refusal, and target-app focus restoration (`previousApp.activate()`)
  before executing the approved step.
- Live Mac Link chat (`Chat with Muse` card over `POST /chat/stream` +
  `POST /chat/subscribe`) sending instructions to Muse while Muse operates
  other windows on the main display.
