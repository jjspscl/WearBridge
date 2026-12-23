<p align="center">
  <img src="master-docs/AppleToWearOS/icon-light.png" width="120" alt="WearBridge icon" />
</p>

# WearBridge

WearBridge mirrors iPhone notifications to a stock Wear OS watch over Bluetooth Low Energy. Notifications and music controls can work without the companion app. **For full Apple Health sync, use the iPhone companion and watch APK built from the same revision.**

## Galaxy Watch4 and Apple Health

WearBridge runs on a watch that has already completed Samsung setup. Initial Galaxy Watch4 setup requires a compatible Android phone. Keep the stock firmware; no root or factory reset is needed for WearBridge.

| Data | Source and limits |
|---|---|
| Steps, flights climbed, distance | Wear OS Health Services, subject to watch capabilities and activity permission. Passive distance maps to walking/running. |
| Heart rate | Passive samples require foreground and background sensor permission. The watch accepts at most one sample per five minutes during a run. |
| Sleep and workouts | Experimental. Supported watches can detect sleep through Health Services with Physical activity access. Measured stages, workouts, active energy and existing routes require an available Health Connect provider and accessible records on the watch. |
| Battery | Displayed in the companion app only. |

The watch buffers records in Room. The iPhone acknowledges saved IDs individually; the watch prunes records older than 14 days on startup. Daily counters establish a new baseline after restart or midnight, so activity during downtime can be missed. See the [BLE protocol](docs/health/health-ble-protocol.md) and [verification status](HANDOFF.md#validation-status).

If the phone does not answer the v2 capability request within five seconds, the watch continues syncing older record types and holds flights, distance and detected sleep. Detected sleep requires a 2.2 handshake. Update both apps and reconnect before those records expire. Mixed versions still need physical testing.

**Device testing:** 2.2 launched on iPhone and Galaxy Watch4. The watch registered for passive activity states and subscribed to ANCS and health control. Overnight event delivery and detected sleep saves in Apple Health remain unverified. See [verification status](HANDOFF.md#validation-status).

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

## Connection and sync

- **iPhone → Home:** Check the bridge handshake, latest battery readings and last confirmed Health save. A Bluetooth connection alone cannot confirm notification delivery. If the bridge is offline or stale, choose **Repair connection** and use **Reconnect** on the watch.
- **Watch → Device status:** Check charging, connection and buffered records. **Sync Now** retries eligible records after the current transfer. The count includes held and unacknowledged rows. Update both apps and reconnect to retry unsupported record types.
- **iPhone → Settings:** Enable optional disconnect and low-watch-battery alerts. Review the last 30 local connection events, clear them or share counts without device names or timestamps. Notification delivery depends on iOS permissions, background execution and Focus settings.
- **iPhone → Health:** Save counts cover the displayed watch installation during this app session. A battery update or replay acknowledgement does not advance the last Health save time.

### Health dashboard

Open **Health** after the selected watch completes its first handshake. The dashboard shows records WearBridge saved in Apple Health for that watch installation. It does not combine other apps, previous installations or unsynced watch records. No additional HealthKit read permission is requested. An empty result means no matching samples were returned; it cannot establish whether access was denied.

- **Today:** steps, flights, passive distance, workout active energy and the latest heart rate today. Passive distance excludes separate workout samples. The Heart card also shows the latest reading from the past 24 hours.
- **Edit goals:** choose daily steps, flights or meters. Clear a field to disable its goal. Targets stay on the iPhone with that watch slot and are removed with it.
- **History:** choose 7 days, 30 days or 12 months and open **Trends and daily values**. Drag across the chart or open a day or month in the list. Counts use each interval's start date. Sleep totals combine saved asleep periods, including naps, split at local midnight. Overlaps count once and gaps stay empty.
- **Workouts:** open an entry to see its dates, duration and available active energy and distance. Missing statistics remain unavailable. Workouts are listed individually to avoid adding overlapping sessions together.
- **View saved route:** open a workout and choose this option to load its GPS track from Apple Health. The north-up map shows the first and last fixes. Drag the slider to inspect recorded times and use 1×–16× zoom to follow the selected point. The map is drawn locally without street tiles, network requests or live location access. Invalid fixes and gaps over two minutes break the line. Scale is approximate; the map does not recalculate workout distance. Routes above 100,000 points cannot be displayed.

- **Last night:** open a wake day to explore the timeline and overnight heart rate. **Detected by watch** means the watch reported an asleep interval without stages. Only measured stages appear. The longest session ending today with at least three hours asleep qualifies. Gaps up to two hours can join periods but add no sleep time. Overnight heart rate includes only readings during asleep periods. Check sync and permissions from the toolbar.
- **Watch Health hub:** tap a card for the local chart. Tap a bar, turn the bezel or use **Prev** and **Next** to select a reading. Local history starts with this upgrade. Heart rate is retained for 48 hours; activity and detected sleep for 14 days. Acknowledging a transfer leaves these summaries intact.
- **Coach:** complete the local survey after three qualifying nights in 14 days. The offline plan has four weekly focuses and up to four repeat weeks. Each week has three daily habits. Morning energy is self-rated and separate from the sleep score. The coach offers wellness guidance only. See a clinician for persistent sleep problems.
- **Reminders:** opt in under **Health → Coach**. iPhone notifications are generic by default. Turn on **Show times in reminders** for schedule details. Forwarding to the watch depends on ANCS and notification settings. Deleting coach data removes its check-ins and reminders for that watch.
- **Export for analysis:** choose 7, 14 or 30 days and optionally include check-ins. Review the exact JSON before sharing. Daily summaries exclude identifiers, routes and raw samples. Anyone with the file can read it. WearBridge makes no AI requests and includes no AI key. The [optional read-only Codex connector](tools/health-mcp/README.md) is disabled by default. Data returned to Codex is sent to OpenAI.
- **HRV and SpO₂:** both are disabled. Future HRV testing requires the licensed Samsung SDK, developer mode, usable inter-beat intervals and no more than 3 percentage points of additional drain against a matched overnight baseline. SpO₂ is deferred.
- **Developer count probe (optional, separate):** an opt-in count-only probe is built with `-PwithHealthProbe` and `:probe:assembleDebug`. Tap **Start counts**, let it run overnight, then **stop** it. Remove the probe build when finished. It is not part of the release app.

### Switch or remove a watch

Open **Home → Watch 1** or **Settings → Manage watches**. WearBridge numbers watches by their companion connection. The Bluetooth device list on Home is separate; iOS may still show a device there after removal.

1. The first companion subscriber is selected automatically on a fresh installation. An existing trusted watch is preferred on upgrade. Additional watches stay on standby until you select them.
2. Open WearBridge on the other watch. Compare the code from **Camera & tools** when available. If no code appears, connect only one new watch at a time. Choose **Use this watch**, then disconnect and reconnect WearBridge on that watch. Check Home for a fresh handshake.
3. Confirm Tools trust separately for each watch. Live Call Status also requires a per-watch opt-in. Older unassigned app lists and triggers stay separate. Recreate triggers for the selected watch, then use **Clear unassigned data** to delete old lists if desired.
4. **Remove from WearBridge** deletes local trust, grants, app lists and triggers for that watch. Removing the selected watch leaves no watch selected. Another watch needs explicit selection. Previously saved Health data and duplicate protection remain.

**Removal does not unpair Bluetooth or erase the watch.** To end system notification sharing, also forget the watch in iPhone **Settings → Bluetooth**. Remote cleanup cannot be confirmed. Switching and removal still need paired-device testing.

### Widgets, Tiles and complications

- **iPhone:** Add WearBridge Watch status from the Home Screen or Lock Screen widget picker. Small and medium widgets show connection and watch battery. Medium also links to Camera and Find Watch. Lock Screen supports inline, circular and rectangular layouts. These links only open controls. The Live Activity remains available from Home.
- **Freshness:** The widget marks the connection stale after six minutes without a bridge signal or 15 minutes without an update. Battery readings 30 minutes or older are labelled **Last** or hidden on compact surfaces. WidgetKit schedules refreshes, so displayed changes may lag. Only status, battery level and timestamps are shared with the widget.
- **Health and Sleep:** add either Tile or the short-text Health complication. They show values by default while connected. On the watch, use **Health → Hide values on tiles** to hide values on both Tiles and the complication. The local Health hub stays available offline. Wear OS controls when updated surfaces appear.
- **Wear OS:** Add **Camera**, **Find Phone** or **Device Status** from the Tile picker. Short-text complications include Camera, Find Phone, Watch Battery, Connection and Sync. Sync opens Device Status for an explicit **Sync Now** tap. Battery and link values request five-minute refreshes and expire after ten minutes. The original combined Tools shortcuts remain available.

## Companion tools

The iPhone companion and watch app include optional companion tools. The wire contract is in [docs/companion-protocol.md](docs/companion-protocol.md). Status below reflects code in the repository; these features are not yet verified on physical devices.

**Requirements and setup**

- Wear OS 4+ (API 33+) watch with WearBridge installed from the same revision as the iPhone companion.
- Open **Camera & tools** on the watch and **Tools** on the iPhone. Compare the decimal trust code shown on both devices. Confirm on the iPhone only if the codes match, then enable individual tools there.

**Tools and limits**

- **Camera:** open the preview on the iPhone and allow camera and add-only Photos access. Keep that screen open while shooting from the watch. A successful result means Photos saved the requested shots.
- **Photos:** choose a 0, 3 or 10 second delay and 1 or 3 shots on the watch. The iPhone and watch show the countdown. Use integer zoom up to 5× where supported, photo flash on compatible cameras, or flip the camera. Zoom resets when the camera is reconfigured.
- **Silent video:** enable **Allow video** in the visible iPhone preview each time you open it. Start from the watch and stop on either device. Recording ends automatically after 60 seconds. WearBridge does not use the microphone. Video mode can reduce still-photo resolution.
- **Saving:** keep the preview open until Photos confirms the save. Closing, locking, switching watches or leaving the app discards unsubmitted footage. A save already submitted can still finish. If the watch times out, check Photos before repeating the request.
- **Watch Tile and complication shortcuts:** one-tap access to the camera and ring tools from the watch face or Tile.
- **Find either device:** start or stop a nearby alert from either device. Alerts stop after 30 seconds. A backgrounded iPhone uses a notification; Silent, Focus or notification settings may prevent sound.
- **Session-only contacts:** up to 5 contacts can be selected for the current session only and are not matched against incoming notifications.
- **Live Activity:** shown through Home, with links into Tools.
- **Watch → Notifications → Apps and alerts:** choose Allow, Silent or Block, mark favorites, mute an app for 15 minutes, 1 hour or 8 hours, and choose a haptic profile. Muted notifications remain visible. Block removes matching non-call cards and history entries.
- **Quiet hours:** set a local start and end time in 15-minute increments. Overnight schedules are supported. Equal times disable the schedule. Favorites appear first and bypass quiet hours only. Explicit mutes, Silent, Block and iPhone silence still apply. Call handling stays separate.
- **Group by app:** optional grouping for new watch alerts and session history. Summaries are silent. Swipe dismissal stays local; use explicit action buttons to act on the iPhone.
- **Session history:** opt in to search up to 50 recent alerts in memory. Disconnecting clears history. Hide preview clears prior non-call cards and history, then replaces message bodies while keeping the sender visible.
- **Watch → Call replies:** edit, delete, move to top or reset local decline messages. Keep 1–8 replies of up to 80 UTF-8 bytes each. The iPhone editor has a separate list. Sending requires an explicit tap during a call, the companion connection and the configured WearBridge Reply Shortcut. Verify the recipient in Shortcuts before sending.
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
- **Haptic feedback** — Default, Short, Double and Off use Wear OS notification channels. Off disables vibration only. Choose Silent to suppress sound too. System channel settings and device support affect the result.
- **No cloud dependency** — everything runs over local BLE
- **iOS companion app** — Home, Health, Tools and Settings tabs with watch discovery and optional Live Activity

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

From the repository root, run `python3 scripts/check.py` for offline checks. On macOS with Python 3.9+, JDK 17, Android SDK platform 36, full Xcode and an iOS 26+ iPhone simulator, run `bash scripts/test-mac.sh` for the synthetic connector tests, both native suites and the debug APK. This does not install to physical devices.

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
- Open `ios-app/AncsBridge.xcodeproj` in Xcode. For a signed device build, enable HealthKit for the app and register the same App Group on the app and WatchStatus extension: `group.<your app bundle ID>`. Both provisioning profiles must include it. The checked-in entitlements derive the group from `WEARBRIDGE_BUNDLE_ID`. The extension bundle ID uses the `.status` suffix.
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
- [x] **Quick Reply UI** — Editable decline messages on the watch
- [x] **Vibration Tuning** — Per-app haptic choices using Wear OS notification channels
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
