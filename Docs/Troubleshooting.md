# Fix a problem

Every problem in MuseGhost has a code such as **MD-31** (kept compatible with upstream [PallavAg/mobile-dive](https://github.com/PallavAg/mobile-dive), Apache-2.0). The app shows what happened and what to do. This page has the same steps with more background. Tap **Details** in the app to copy a report.

## Try these first

1. Join Wi-Fi, keep the iPhone unlocked and stay in MuseGhost.
2. Connect the [loopback VPN](#loopback-vpn-required) and disconnect other VPNs.
3. Restart the iPhone and unlock it. This restarts the iOS service MuseGhost connects to.
4. In Settings → Connection, tap **Check connection**, then **Test one tap**. Both work without pairing with Muse.

## No Developer Mode

Developer Mode is in Settings → Privacy & Security, near the bottom. If it isn’t there:

1. In MuseGhost, tap **Pair this iPhone** on Wi-Fi and leave it waiting.
2. After about 10 seconds, close Settings from the app switcher and open Privacy & Security again.
3. Turn on Developer Mode, restart, unlock and confirm. Then pair again.

One other project [reports](https://github.com/barismd/BariStore/blob/main/docs/pairing.md) that waiting to pair makes the switch appear. We haven’t confirmed it on a phone that has never used Xcode. If it doesn’t appear, connecting the iPhone to a Mac with Xcode once is the known way.

## Loopback VPN (required)

MuseGhost has no VPN of its own. It reaches this iPhone through the official **WireGuard** app (free, open source) talking to MuseGhost’s own local WireGuard responder on `127.0.0.1:51820`, which reflects `10.7.0.1/32` back to this phone. MuseGhost proves that route with a random value before using it, and the report then says `Route: loopback VPN`.

1. Install **WireGuard** from the App Store.
2. In MuseGhost, open **Settings → Connection** and tap **Export WireGuard config** to import `MuseGhost-Loopback.conf` into WireGuard.
3. Turn on **MuseGhost-Loopback** in WireGuard.
4. Keep MuseGhost running: MuseGhost’s local responder answers WireGuard on `127.0.0.1:51820`, so the tunnel has nothing to talk to while MuseGhost is closed.

Only `10.7.0.1/32` enters WireGuard. No DNS server is configured, so your iPhone’s DNS and all other traffic stay untouched. Keys are generated per install and stored in this iPhone’s Keychain (never synced or embedded in source); if you reinstall MuseGhost, export and re-import `MuseGhost-Loopback.conf`.

iOS runs one VPN at a time, so another VPN connecting pauses WireGuard and MuseGhost stops instead of guessing.

| App | Setting |
|---|---|
| WireGuard (recommended) | Export `MuseGhost-Loopback.conf` from MuseGhost’s **Settings → Connection** and turn it on. Routes only `10.7.0.1/32` to MuseGhost’s local responder; DNS is untouched |
| sing-box | Not usable from the App Store: current builds reject `tun.loopback_address` (1.14.9 changelog). A self-built sing-box needs a paid developer membership, which defeats the free route |
| Surge 5.23 or later | In Enhanced Mode, add `10.7.0.1/32` to `tun-included-routes` and `10.7.0.1 = reflect` under `[IP Rewrite]` ([documentation](https://manual.nssurge.com/features/ip-rewrite.html)) |
| Shadowrocket 2.2.91 to 2.2.93 | Settings → Misc (or Other) → Include Route 10.7.0.1/32, then reconnect. [Missing in 2.2.94](#shadowrocket-2294) |

These settings come from each app’s documentation or from other on-device tools. We haven’t tested every app. Other VPNs, including Tailscale and most commercial ones, don’t offer this; while one of them is connected, MuseGhost cannot work.

### Shadowrocket 2.2.94

People report that the Include Route switch is gone in 2.2.94. TUN Included Routes in a configuration doesn’t replace it. [Others found](https://github.com/nikiz24/shadowrocket-sidestore-rules) that the switch is needed either way, and that a list with only `10.7.0.1/32` leaves out the route to the internet. Remove it if you added it.

We don’t know another way in this version. Use WireGuard or one of the other apps above for the loopback route.

## Read a report

A report has fixed words and numbers only. It never contains names, addresses, account details, screen contents or anything you typed.

| Line | Meaning |
|---|---|
| `Route` | Whether the loopback VPN carried the connection, or was not proved |
| `Pairing service: advertised` | iOS named the port it is using |
| `silent · greeting no-answer port 49152` | Something accepted the connection and wasn’t the pairing service |
| `search-found 8953 ports` | The service had moved, and MuseGhost found it |
| `renew-route` | The connection stalled, so MuseGhost opened a new one |
| `ready · connected ok port 58104` | The secure connection opened |
| `Screens` | On a phone with two screens: how many, which is lit, its size and how it is turned |
| `Shared picture` | On a phone with two screens: the size iOS gave for the shared content, the newest frame and the part MuseGhost used. Sizes and turns only. `SCStream` with a number is iOS’s own code for why sharing ended |
| `Call` | How long the session ran, with counts of taps, app switches and service errors |

Send it with [a new issue](https://github.com/ke-1t/muse-ghost/issues/new). Say what you were doing and whether a restart helped.

## Pairing

### MD-10

**Allow Local Network**

iOS blocked MuseGhost from finding this iPhone.

1. Tap Open Settings and turn on Local Network.
2. If it’s missing, open Settings → Privacy & Security → Local Network and turn on MuseGhost.
3. Come back and try again.

iOS asks for Local Network once. If you tapped Don’t Allow, only Settings can change it.

### MD-11

**Join Wi-Fi to pair**

iOS only pairs over Wi-Fi. The network doesn’t need internet access.

1. Turn off Airplane Mode and join a Wi-Fi network you trust.
2. If you’re away from Wi-Fi, another phone’s hotspot works.
3. Tap Pair again.

### MD-12

**Pairing timed out**

iOS didn’t get a confirmation before MuseGhost had to stop waiting.

1. Tap Pair again, then go straight to Settings → Privacy & Security → Developer Mode.
2. If Developer Mode isn’t listed, wait 10 seconds, close Settings from the app switcher and open it again. It can appear while MuseGhost is waiting to pair.
3. Turn on Developer Mode if it’s off. After the restart, unlock, confirm and pair again.
4. Choose MuseGhost and approve.

MuseGhost waits four minutes and shows its progress outside the app. If iOS declines that background time, it can wait only about 30 seconds, so open Settings straight away.

### MD-13

**Pairing didn’t finish**

iOS opened the connection but didn’t confirm the pairing.

1. Tap Pair again and choose MuseGhost in Developer Mode.
2. If it fails twice, restart your iPhone.

### MD-14

**Keep your iPhone unlocked**

The phone locked before pairing finished.

1. Unlock your iPhone and tap Pair again.

### MD-15

**Pair this iPhone again**

MuseGhost couldn’t read its saved pairing.

1. Unlock your iPhone and tap Pair again.

### MD-16

**Couldn’t start pairing**

MuseGhost couldn’t open its pairing service.

1. Close MuseGhost from the app switcher and open it again.
2. Tap Pair again. If it still fails, restart your iPhone.

## Loopback VPN

### MD-20

**The loopback VPN isn’t on yet**

The loopback tunnel isn’t on yet. First install WireGuard if needed, export the config from Settings → Connection, and turn it on.

1. Install the WireGuard app from the App Store if you don’t have it yet.
2. In MuseGhost, open Settings → Connection, tap Export WireGuard config, and import MuseGhost-Loopback.conf into WireGuard.
3. In WireGuard, turn on MuseGhost-Loopback and allow the VPN configuration if iOS asks.
4. Come back to MuseGhost and tap Try again.

The tunnel routes only `10.7.0.1/32` to MuseGhost’s local responder on `127.0.0.1:51820`. DNS and ordinary traffic stay untouched, keys are generated per install on this iPhone, and MuseGhost must be running to answer.

### MD-21

**The loopback VPN didn’t answer**

A VPN is connected, but it didn’t return MuseGhost’s address to this iPhone. If the iPhone is offline, join a Wi-Fi network first. It doesn’t need internet access.

1. In WireGuard, check MuseGhost-Loopback is the tunnel turned on.
2. Turn it off and on again, then come back to MuseGhost and tap Try again.
3. Another VPN or ad blocker may have taken the connection instead.

If you reinstalled MuseGhost, keys are per install — export a fresh `MuseGhost-Loopback.conf` from Settings → Connection and re-import it into WireGuard.

### MD-22

**The loopback VPN stopped**

The VPN MuseGhost was using turned off, usually because another VPN reconnected.

1. Turn MuseGhost-Loopback back on in WireGuard.
2. Turn off Connect On Demand in any other VPN that keeps coming back.
3. Tap Try again.

### MD-23

**Reconnect the loopback VPN**

MuseGhost couldn’t confirm the loopback route is still there.

1. Open WireGuard and reconnect MuseGhost-Loopback.
2. Come back and try again.

## Opening controls

### MD-30

**Start once without cellular**

iOS refuses new control connections while cellular is the only network.

1. Join Wi-Fi, or turn on Airplane Mode in Control Center.
2. Tap Try again and wait for MuseGhost to connect.
3. Turn cellular back on when asked. The session keeps working.

iOS closes its pairing service while cellular is the only network. It is open on Wi-Fi and in Airplane Mode. A connection made then keeps working after cellular returns.

### MD-31

**Restart to bring back controls**

iOS isn’t running the service that lets MuseGhost tap and type.

1. Restart your iPhone and unlock it.
2. Join Wi-Fi, then try again in MuseGhost. The network doesn’t need internet access, and another phone’s hotspot works.
3. Still stuck? Keep only the loopback VPN connected; turn off other VPNs and ad blockers, and **Connect On Demand** in them.
4. Turn Developer Mode off in Settings → Privacy & Security → Developer Mode. Your iPhone restarts. Turn it on there again, and after the second restart unlock and tap Turn On. If iOS then asks for a new pairing, choose Pair again in MuseGhost.
5. Update iOS. If nothing helps, tap Details and send the report.

The app leads with the step that fits your iPhone. Without Wi-Fi it says **Join Wi-Fi and try again**, through the loopback VPN **Check the loopback VPN**, and if a restart didn’t help **Reset Developer Mode**.

MuseGhost asked iOS for the service’s port, tried the usual one and then greeted every other high port on this iPhone. None answered as the pairing service.

### MD-32

**Another VPN is answering**

Something else replied at the address MuseGhost uses to reach this iPhone.

1. Turn off other VPN, proxy and ad-blocking apps, keeping only the loopback VPN.
2. Tap Try again. If it still happens, restart your iPhone.

More than 48 ports accepted a connection without answering, which means a proxy or VPN is replying for the whole address.

### MD-33

**Pair this iPhone again**

iOS no longer recognizes this pairing. That happens after a passcode change, a reset or removing MuseGhost in Developer Mode.

1. Join Wi-Fi and tap Pair again.
2. Choose MuseGhost in Settings → Privacy & Security → Developer Mode.

The old entry stays listed in Developer Mode. You can remove it there.

### MD-34

**That wasn’t this iPhone**

The device that answered couldn’t prove it’s the iPhone you paired. MuseGhost stopped before sending anything.

1. Keep only the loopback VPN connected and try again.
2. If you restored or replaced this iPhone, pair it again.

### MD-35

**The pairing check stalled**

iOS answered, then stopped before confirming the pairing.

1. Keep the phone unlocked and tap Try again.
2. If it fails twice, restart your iPhone.
3. Still stuck? In MuseGhost’s settings, open Connection and tap Pair again.

### MD-36

**The control connection stalled**

iOS recognized this iPhone but didn’t finish opening its secure control connection. MuseGhost already tried again.

1. Restart your iPhone, unlock it and try again.
2. Keep only the loopback VPN connected.
3. Still stuck? In MuseGhost’s settings, open Connection and tap Pair again.

Other on-device tools report the same stall on iOS 27.2 and 27.2.1. MuseGhost opens a new route and tries twice more before showing this.

### MD-37

**iOS controls didn’t respond**

The secure connection opened, but iOS didn’t list its control services.

1. Wait a few seconds and tap Try again.
2. If it fails twice, restart your iPhone.

### MD-38

**Unlock your iPhone**

iOS only opens controls while the phone is unlocked.

1. Unlock your iPhone and tap Try again.

### MD-39

**Something went wrong in MuseGhost**

The connection couldn’t start inside the app.

1. Close MuseGhost from the app switcher and open it again.
2. If it keeps happening, tap Details and send the report.

## Setting up controls

### MD-40

**Turn on Developer Mode**

iOS only offers these controls while Developer Mode is on.

1. Open Settings → Privacy & Security → Developer Mode and turn it on.
2. Restart, unlock, tap Turn On and enter your passcode.
3. Come back and tap Try again.

Developer Mode normally appears after a phone has been used with Xcode. On iOS 27 it can also appear while an app is waiting to pair. See [No Developer Mode](#no-developer-mode).

### MD-41

**Join Wi-Fi**

Setup downloads 20.5 MB and needs Wi-Fi once. You can use cellular afterward.

1. Join a Wi-Fi network with internet access.
2. Tap Try again.

### MD-42

**The download didn’t finish**

MuseGhost couldn’t get Apple’s control files from GitHub or its backup, jsDelivr. Finished files are kept.

1. Check that this Wi-Fi has internet access.
2. If your network blocks both sites, try another network. The loopback profile sends the download direct, so it cannot unblock a site.

MuseGhost tries GitHub, then two jsDelivr addresses, twice each. It continues a partial download instead of starting over and checks each file against a digest built into the app.

### MD-43

**Free up some space**

MuseGhost couldn’t save the control files. Setup needs about 60 MB.

1. Check Settings → General → iPhone Storage.
2. Tap Try again.

### MD-44

**The files didn’t match**

A downloaded file wasn’t the one MuseGhost expects, so nothing was installed.

1. Tap Try again to download a fresh copy.
2. If it repeats, try another network. Some networks replace downloads.

### MD-45

**iOS didn’t give a signing request**

The phone stopped before MuseGhost could ask Apple to approve the control files.

1. Keep the phone unlocked and tap Try again.
2. If it fails twice, restart your iPhone.

### MD-46

**Couldn’t reach Apple**

Apple has to approve the control files for this iPhone, and its signing server didn’t answer.

1. Check that this Wi-Fi has internet access.
2. Turn off content filters or DNS blockers. They often block gs.apple.com.
3. Tap Try again.

The request goes to `gs.apple.com` over HTTPS and contains identifiers for this iPhone. It is the same server Xcode uses.

### MD-47

**Apple didn’t approve this version**

Apple’s signing server declined these control files for this iPhone.

1. Check for a newer MuseGhost build.
2. If you’re on an iOS beta, support may arrive after Apple’s next release.

### MD-48

**iOS didn’t install the controls**

Apple approved the files, but iOS didn’t confirm the installation. MuseGhost won’t repeat it without checking first.

1. Tap Try again to check what’s installed.
2. If it still isn’t ready, restart your iPhone and check once more.

### MD-49

**iOS is still getting ready**

The controls are installed, and iOS hasn’t started them yet.

1. Wait 30 seconds, then tap Try again.
2. If it takes longer, restart your iPhone.

### MD-50

**Restart your iPhone**

Apple’s control files are installed, but the controls aren’t running.

1. Restart your iPhone and unlock it.
2. Tap Try again.
3. If you use Xcode with this iPhone, connecting it once also updates the files.

### MD-51

**Couldn’t check what’s installed**

iOS didn’t say whether the control files are already there, so MuseGhost left everything alone.

1. Keep the phone unlocked, stay on Wi-Fi and tap Try again.
2. If it fails twice, restart your iPhone.

### MD-52

**Setup paused**

MuseGhost left the screen before setup finished.

1. Keep MuseGhost open and tap Try again. Finished downloads are kept.

## Screen and network

### MD-60

**Your iPhone needs a restart**

Controls opened, but the part of iOS that knows which app is in front (`axauditd`) stopped answering.

1. Restart your iPhone, unlock it and tap **Try again**.
2. If it’s still there, close Xcode, Device Hub and Accessibility Inspector on your Mac, and other apps that control this iPhone.

MuseGhost restarts that helper by itself first, so this only shows when that didn’t help. The report then has `helper-restarted`, or `helper-stays` if iOS refused. If the on-device `phone.task` executor is being set up, wait for it: a restart starts that over.

### MD-61

**Come back to MuseGhost**

A system panel stayed open, so setup stopped.

1. Close the panel, keep MuseGhost on screen and tap Try again.

### MD-62

**The network didn’t change in time**

MuseGhost was waiting for you to change Airplane Mode or Cellular Data.

1. Turn cellular back on if you still need it.
2. Tap Try again when you’re ready.

### MD-63

**The Home Screen didn’t open**

MuseGhost couldn’t confirm a safe place to start.

1. Keep the phone unlocked and upright, then start again.

### MD-64

**Setup took too long**

Setup took too long, so MuseGhost stopped.

1. Tap Try again.
2. If it repeats, restart your iPhone.

### MD-65

**Turn cellular back on**

MuseGhost stopped while this iPhone was offline.

1. Turn off Airplane Mode, or turn Cellular Data back on in Control Center.

### The executor didn’t open

This is about the optional on-device `phone.task` executor (Sico-GUI 4B). iOS prepared the model, but doesn’t open it. After an update the app repairs the usual cause by itself in a minute or two. You see this only if that didn’t help.

1. Restart your iPhone and open MuseGhost.
2. If it still doesn’t open, tap Set up again under Settings → Your AI. Nothing is downloaded again.
3. If it repeats, tap Copy debug report on the same page and send it.

## During a session

### MD-70

**Session ended**

The message says what ended the session. Start again when you’re ready.

### MD-71

**Microphone is off**

MuseGhost needs microphone permission to share your screen.

1. Tap Open Settings and turn on Microphone.

### MD-72

**Screen sharing stopped**

Your screen or microphone stopped reaching MuseGhost.

1. Start again, turn on Microphone and choose Share Entire Screen.
2. Check your internet connection, and keep the loopback VPN connected.

### MD-73

**Couldn’t reach Muse**

MuseGhost couldn’t start or keep a session with the Muse service. The app shows the reason.

1. Check your internet connection and try again.
2. Keep the loopback VPN connected while MuseGhost works.

### MD-74

**Muse needs attention**

Your Muse pairing expired or wasn’t accepted. The app shows the reason.

Pair with Muse again in Settings → Connection. iPhone pairing and setup stay as they are.

### MD-75

**Muse stopped the session**

The Muse service reported a problem that ended the session, or refused to start it. The app shows what it can tell from the error. Pairing and setup aren’t affected.

1. If the message mentions a limit, check your Muse account status and start again after it resets.
2. Otherwise tap Try again. If it keeps happening, send the report from Details.

### MD-76

**This account can’t connect**

The Muse service declined this pairing (HTTP 401 or 403). MuseGhost is free and has no plan of its own.

1. Check your Muse account and SDK token.
2. In MuseGhost’s settings, open Connection, unpair Muse, and pair again.
