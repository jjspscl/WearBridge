<p align="center">
  <img src="master-docs/AppleToWearOS/icon-light.png" width="120" alt="WearBridge icon" />
</p>

# WearBridge

WearBridge mirrors iPhone notifications to a stock Wear OS watch over Bluetooth Low Energy. Notifications and music controls can work without the companion app. **Apple Health sync requires the iPhone companion and watch APK built from the same revision.**

## Galaxy Watch4 and Apple Health

WearBridge runs on a watch that has already completed Samsung setup. Initial Galaxy Watch4 setup requires a compatible Android phone. Keep the stock firmware; no root or factory reset is needed for WearBridge.

| Data | Source and limits |
|---|---|
| Steps, flights climbed, distance | Wear OS Health Services, subject to watch capabilities and activity permission. Passive distance maps to walking/running. |
| Heart rate | Passive samples require foreground and background sensor permission. The watch accepts at most one sample per five minutes during a run. |
| Sleep and workouts | Experimental. Requires a Health Connect provider and accessible records on the watch. Availability of Samsung Health history is unverified. Only measured sleep stages, active energy and already accessible routes are imported. |
| Battery | Displayed in the companion app only. |

The watch buffers records in Room. The iPhone acknowledges saved IDs individually; the watch prunes records older than 14 days on startup. Daily counters establish a new baseline after restart or midnight, so activity during downtime can be missed. See the [BLE protocol](docs/health/health-ble-protocol.md) and [verification status](HANDOFF.md#validation-status).

**Device testing:** The debug app launched and its service ran on a Galaxy Watch4 with Android API 36. End-to-end iPhone pairing and HealthKit saves still need physical testing. A connected status alone does not confirm a save.

```
iPhone (iOS 26)                       Wear OS Watch
┌─────────────────────┐               ┌──────────────────────────┐
│                     │               │                          │
│  System ANCS        │◄──BLE bond──►│  BLE Central / GATT      │
│  (built-in)         │               │  ANCS Protocol Parser    │
│                     │               │  Notification Manager    │
│                     │               │  Foreground Service      │
│                     │               │                          │
└─────────────────────┘               └──────────────────────────┘
```

## Companion tools

The iPhone companion and watch app include optional companion tools. The wire contract is in [docs/companion-protocol.md](docs/companion-protocol.md). Status below reflects code in the repository; these features are not yet verified on physical devices.

**Requirements and setup**

- Wear OS 4+ (API 33+) watch with WearBridge installed from the same revision as the iPhone companion.
- Open **Camera & tools** on the watch and **Tools** on the iPhone. Compare the decimal trust code shown on both devices. Confirm on the iPhone only if the codes match, then enable individual tools there.

**Tools and limits**

- **Camera:** open the preview on the iPhone and allow camera and add-only Photos access. Keep that screen open while shooting from the watch. A successful result means Photos saved the requested shots.
- **Timer shortcuts:** 0, 3 and 10 second delays, plus a burst mode of 1 or 3 shots, triggered from the watch.
- **Watch Tile and complication shortcuts:** one-tap access to the camera and ring tools from the watch face or Tile.
- **Find either device:** start or stop a nearby alert from either device. Alerts stop after 30 seconds. A backgrounded iPhone uses a notification; Silent, Focus or notification settings may prevent sound.
- **Session-only contacts:** up to 5 contacts can be selected for the current session only and are not matched against incoming notifications.
- **Live Activity:** shown through the System tab, with links into Tools.
- **Per-app alerts:** each app can be set to Allow, Silent or Block.
- **Session history:** opt in to search up to 50 recent alerts in memory. Disconnecting clears history. Hide preview replaces the message body while keeping the sender visible.
- **Dismissal:** clearing on iPhone removes the watch copy. Swiping on the watch is local. Use the labelled actions supplied by iOS to act on the phone when available.

Health sync is unchanged by these tools. Apple Health compatibility remains as described in [Galaxy Watch4 and Apple Health](#galaxy-watch4-and-apple-health).

## Features

- **Real-time notification mirroring** — messages, emails, calls, calendar alerts, and more
- **75+ app icon mappings** — WhatsApp, Slack, Gmail, Instagram, Telegram, Discord, and many more show their own icons (Material Design, 25% padded for Wear OS)
- **Incoming call overlay** — integrated with Android Telecom framework (ConnectionService) for system-level call UI that shows over charging screen and lock screen, with Answer, Decline, and Quick Reply
- **WhatsApp/FaceTime call detection** — detects VoIP calls via message content heuristics
- **Smart notification filtering** — skips pre-existing notifications on reconnect, 60-second grace period to avoid vibration storms
- **Heads-up overlays** — PRIORITY_HIGH + IMPORTANCE_HIGH channels for reliable notification popups
- **Music control** — the iPhone's playback is mirrored over Apple Media Service (AMS) as a Media3 session, so the watch's system media controls show the track and drive play/pause, next/previous and volume. No companion app needed
- **Auto-reconnection** — exponential backoff with `autoConnect` for bonded devices
- **Boot persistence** — service auto-starts on watch reboot
- **Haptic feedback** — category-aware vibration patterns via direct Vibrator API (50ms for messages, double-tap for calls)
- **No cloud dependency** — everything runs over local BLE
- **iOS companion app** — System, Tools and Settings tabs with watch discovery and optional Live Activity

## Upstream notification testing

| Device | Role |
|--------|------|
| iPhone 17 Pro Max (iOS 26) | Notification source |
| Google Pixel Watch 2 (Wear OS 5) | Primary watch |
| Samsung Galaxy Watch (Wear OS) | Secondary — same APK |
| OnePlus Watch 2 (Wear OS 5) | Community-tested ([#1](https://github.com/k97/WearBridge/issues/1)). No Telecom on this watch, so calls use the app's own call screen |

## How It Works

ANCS is a system-level BLE service built into iOS. Any bonded BLE accessory can subscribe to iPhone notifications without needing an iOS app. The watch acts as a BLE central device and GATT client:

1. Watch scans and bonds with iPhone
2. Subscribes to ANCS characteristics (Data Source, then Notification Source)
3. Receives 8-byte notification events in real-time
4. Fetches notification attributes (title, message, app ID) via Control Point
5. Reassembles fragmented responses and posts native Android notifications

## Project Structure

```
├── wearos-app/          # Wear OS app (Kotlin, Jetpack Compose)
│   └── app/src/main/java/com/wearos/ancsbridge/
│       ├── ble/         # BLE scanning, connection, GATT callbacks
│       ├── ancs/        # ANCS protocol, service, Telecom ConnectionService
│       ├── health/      # Health Services, Health Connect, Room and BLE transfer
│       ├── model/       # Data classes
│       ├── ui/          # Compose UI + Material Icons (main, call screen)
│       └── viewmodel/   # ViewModel
│
├── ios-app/             # iOS companion app (Swift, required for health sync)
│   └── AncsBridge/
│       ├── BLE/         # Peripheral + Central manager, watch detection
│       ├── Health/      # Decoder, HealthKit writes and saved-ID tracking
│       ├── Views/       # Status, settings and watch triggers
│       └── ViewModels/  # BLE view model
│
└── master-docs/         # Research notes and ANCS spec references
```

## Build

### Local validation

From the repository root, run `python3 scripts/check.py` for offline checks. On macOS with JDK 17, Android SDK platform 36, full Xcode and an iOS 26+ iPhone simulator, run `bash scripts/test-mac.sh` for both native suites and the debug APK. This does not install to physical devices.

### Prebuilt from CI

If GitHub Actions is enabled on your fork, open a successful [CI workflow](.github/workflows/ci.yml) run for the desired revision and download from **Artifacts**:

- `WearBridge-wearos-debug-apk`: install with `adb install -r app-debug.apk`
- `WearBridge-ios-unsigned-ipa`: requires signing and provisioning with the HealthKit entitlement for health sync

Artifacts are kept for 14 days.

### Wear OS App

Needs JDK 17 and Android SDK platform 36. The app targets API 35 and requires Wear OS 4+ (API 33+).

```bash
cd wearos-app
./gradlew testDebugUnitTest assembleDebug
```

### Install over Wi-Fi on Galaxy Watch4

1. Connect the watch and computer to the same trusted Wi-Fi network. Install Android SDK Platform-Tools on the computer.
2. On the watch, go to **Settings → About watch → Software information** and tap **Software version** repeatedly until Developer options appear.
3. Enable **ADB debugging** and **Wireless debugging** under **Settings → Developer options**. Select **Pair new device** and use its address and pairing port. Enter the pairing code at the terminal prompt.
4. Return to the main **Wireless debugging** screen for the **connection port**, which usually differs from the pairing port. Substitute the displayed values below. Run the install from `wearos-app/`.

```bash
adb pair WATCH_IP:PAIRING_PORT
adb connect WATCH_IP:CONNECTION_PORT
adb devices
adb -s WATCH_IP:CONNECTION_PORT install -r app/build/outputs/apk/debug/app-debug.apk
```

Use the watch's exact `adb devices` entry after `-s` if it differs. Disable wireless debugging when finished. [Samsung's illustrated setup guide](https://developer.samsung.com/health/sensor/guide/connect-watch.html) covers variations across One UI versions.

### iPhone companion

For physical iPhone builds, create a local signing file from the checked-in example:

```bash
cp -n ios-app/Config/Local.xcconfig.example ios-app/Config/Local.xcconfig
```

Edit the ignored `ios-app/Config/Local.xcconfig` and replace the placeholders for device builds only:

```
DEVELOPMENT_TEAM[sdk=iphoneos*] = YOUR_TEAM_ID
WEARBRIDGE_BUNDLE_ID[sdk=iphoneos*] = your.unique.bundle.id
```

- Use your own team ID and a unique bundle ID. WatchStatus uses the same team and automatically appends `.status` to the bundle ID.
- Open `ios-app/AncsBridge.xcodeproj` in Xcode, select a physical iPhone running iOS 26+, verify that provisioning includes HealthKit, then build and run.
- Simulator and CI builds need no `Local.xcconfig`; they use the unsigned defaults.
- Keep `Local.xcconfig` and other local signing settings out of commits.

## Setup

1. Open WearBridge on the watch and grant **Nearby devices** and **Notifications**. Choose optional activity and sensor permissions for the metrics you want.
2. On iPhone, open the companion's add-watch screen and wait for **iPhone is discoverable**. Choose HealthKit write permissions per metric.
3. On the watch, tap **Pair New Device → Start Scanning**. The app attempts to connect automatically. Pair one watch at a time.
4. Accept the Bluetooth pairing prompt on iPhone. Enable **Share System Notifications** for the watch in Bluetooth settings if offered.
5. To verify health sync, check the sample's source, units and time in Apple Health.

### Pairing without the companion app

On the watch's **Pair New Device** screen, tap **Pair Without App**. For 2 minutes the watch advertises as an ANCS accessory:

1. On the iPhone, open **Settings → Bluetooth** and tap the watch's Bluetooth name. **On iOS 26 the watch isn't listed there**: instead, open any BLE app on the iPhone (for example nRF Connect), find the watch in its scan (it solicits Apple Notification Center Service) and tap **Connect**. You only need the app this once.
2. Accept the pairing request, and allow notifications if asked (**ⓘ → Share System Notifications** must be on)

If the watch is already paired with the iPhone as a regular Bluetooth device (listed under its full watch name), forget it on the iPhone first: while that link is up, the iPhone hides the watch's advertisement.

A watch paired this way doesn't reconnect with `autoConnect`, which some iPhones never accept. Instead it advertises while disconnected, and the iPhone reconnects to it by itself. Pairing through the companion app again switches back to `autoConnect`. Tested on a OnePlus Watch 2 (Wear OS 5).

## Supported Apps

75+ iOS apps are mapped with custom icons, including:

WhatsApp, iMessage, Gmail, Outlook, Slack, Discord, Telegram, Signal, Instagram, Threads, Facebook Messenger, Google Maps, Apple Music, YouTube, Uber, Uber Eats, Notion, GitHub, LinkedIn, Twitter/X, Apple Calendar, Apple Reminders, Apple Wallet, and many more.

Unknown apps fall back to category-based icons (phone for calls, envelope for email, etc.).

## Roadmap

- [x] **Incoming Call Overlay** — Telecom ConnectionService integration for system-level call UI
- [x] **Quick Reply UI** — 3 preset messages on decline
- [x] **Vibration Tuning** — Category-aware haptics via direct Vibrator API (50ms messages, double-tap calls)
- [x] **Notification Icons** — 37 padded Material Design icons + Lucide call icons
- [x] **WhatsApp Call Detection** — Heuristic detection of VoIP calls from WhatsApp/FaceTime
- [x] **Quick Reply BLE Transport** — Decline-with-message text sent to the iOS companion over a custom BLE characteristic
- [ ] **App Icon Support** — Expand to full-color Play Store PNGs as `largeIcon`
- [ ] **Multi-Device Pairing** — Support switching between multiple Wear OS watches
- [x] **Companion Tools (implemented)** — Opt-in camera preview, timer and burst shortcuts, Tile and complication entry points, ring fallback, session-only contacts, Live Activity, per-app alerts, session history and local swipe actions. Code is in the repository; not yet verified on physical devices
- [ ] **Companion Tools (device testing)** — Verify trust-code pairing, camera preview, timers, Tile/complications, ring behaviour under Silent and Focus, Live Activity and alert rules on Wear OS 4+ and iPhone hardware
- [x] **Health Data Bridge (implemented)** — HealthKit writes, ACK tracking, retries and per-metric permissions are in code
- [ ] **Health Data Bridge (device testing)** — Validate real HealthKit saves, duplicate prevention, reconnects and battery usage on paired hardware

## Contributing

Contributions are welcome! Feel free to open issues or submit pull requests. CI runs the Wear OS unit tests and both builds on every pull request. If you have built something in a fork, please open a PR: fork branches aren't visible here unless you do.

## License

This project is licensed under the MIT License — see the [LICENSE](LICENSE) file for details.
