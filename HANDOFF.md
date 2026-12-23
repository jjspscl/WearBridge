# WearBridge • Galaxy Watch4 to Apple Health

Use the fork's `main` as the integration baseline for new topic branches. Build both apps from the same revision because the health protocol extends the original record types. Keep signing credentials and device configuration local.

## First run on macOS

1. Open this directory in your harness. Check `git status` and run `python3 scripts/check.py`. Use full Xcode with an iOS 26+ simulator, Python 3, JDK 17 and Android SDK platform 36. Set `JAVA_HOME` and `ANDROID_HOME` if installed elsewhere. Gradle needs network access on first run.
2. Run `bash scripts/test-mac.sh`. It tests the optional connector with synthetic data, runs the watch JVM suite, builds a debug APK and runs XCTest on a simulator. Stages can be run separately using the commands in that script. The Xcode project is checked in.
3. For device testing, follow the [local signing setup](README.md#iphone-companion) in `ios-app/Config/Local.xcconfig`. Verify HealthKit entitlement and provisioning for the app and provisioning for WatchStatus. Use Android Studio or wireless ADB to install the debug APK on an already set up, stable watch running Wear OS 4+. A watch that still bootloops cannot run this app. Pair through the iOS companion, grant the desired permissions and confirm the data source in Health.
4. Before publishing, check the push destination and review the staged diff for local Xcode changes, signing settings and device data. The original `scripts/publish-fork.sh` helper only publishes `feature/galaxy-health`; it does not update `main`.

## Implementation map

- `wearos-app/app/src/main/java/com/wearos/ancsbridge/health` holds HealthServicesCollector, StepsBucket, DailyCounter, Room storage, HealthRecordMapper and HealthTlv. Prefer interval steps. Only fall back to daily steps when interval steps are unsupported. Use daily distance and floors when advertised.
- `ios-app/AncsBridge/Health` holds the decoder, ACK state and HealthKitWriter. The iPhone acts as the BLE peripheral. The watch writes batches to B6 and subscribes to B5 for acknowledgements. The paired apps use the watch-bridge protocol, not Galaxy Health Bridge's separate GATT server. Health transport requests link encryption.
- [Health protocol](docs/health/health-ble-protocol.md#health-capability-negotiation): v2 follows HELLO with CAPS on B5. Without a reply within five seconds the watch holds tags 9 (whole flights), 10 (centimetres) and 11 (detected sleep) until a compatible handshake or expiry. The phone accepts v1.1 watch records after HELLO. Tag 11 requires explicit agreement on bit `0x400`. Both test suites use the control and record vectors in `docs/health/fixtures/`.
- Current contract: per-install exact saved-ID ACK after persistence (battery IDs included); failed IDs stay queued until a successful retry or the 14-day retention cutoff. Assemble complete workouts before saving and resume failed routes by sync identifier. ACK segments contain at most 20 IDs. The shared characteristic write queue prioritizes interactive actions. Retry sweeps back off from 30 seconds to 15 minutes. A lone collector signal starts a 120-second timer. PING runs every 180 seconds.
- B5 uses one active subscriber at a time. A replacement subscriber needs its own HELLO. After a missed CAPS reply the watch retains fallback until resubscription. The phone stores triggers and app lists by install nonce. Existing unowned lists remain unassigned: reconnect, refresh the picker and recreate triggers after upgrading. HealthKit permissions remain app-wide. B7 grants still use independent session confirmation.
- Imports: active energy only; walking/running/hiking workout distance suppressed in favour of passive motion; routes already available only. The watch checks Health Connect at runtime for workouts and measured sleep stages. Separately, Health Services ASLEEP followed by PASSIVE or EXERCISE can produce an interval saved as `asleepUnspecified` with no inferred stages. Activity permission and advertised sleep support are required.
- Passive HR requires foreground and background body-sensor grants on target SDK 35. Room v3 preserves the queue and checkpoints and adds private on-watch summaries. HR retention is 48 hours; activity and sleep retention is 14 days. ACK does not delete summaries. Daily totals rebaseline after restart and local midnight; equal, stale and decreasing totals create no records. Activity during downtime or counter resets may be omitted.
- The iPhone coach uses only the selected install's WearBridge samples and protected local answers. Eligibility is three completed nights in 14 days. The plan runs four to eight weeks. Reminders are opt-in. The preview and share sheet use one immutable JSON buffer. The [optional read-only connector](tools/health-mcp/README.md) has no network client; Codex sends its results to OpenAI. Use synthetic fixtures only during development.

## Companion tools

- See `docs/companion-protocol.md` for the optional encrypted B7 channel and hardware acceptance checks. Watch `tools/` and iOS `AncsBridge/Tools/` share 6–20 byte frames. Compare the decimal code before granting camera, ringing or selected-contact access. B7 shares the active companion selection with health and retains separate consent and session recovery.
- Dedicated Camera, Find Phone and Device Status Tiles and five short-text complications supplement the original Tools shortcuts. Taps navigate only. Capture requires an active, visible iPhone preview. A successful capture RESULT follows Photos persistence. Ring alerts expire after 30 seconds; background iPhone alerts depend on notification settings. Selected contacts stay in memory for the session. No reliable incoming number is available for caller matching.
- Watch Notifications offers Allow/Silent/Block, body hiding and optional searchable session history (50 alerts). Swipes remain local; use explicit ANCS actions. Live Activities start in the foreground for Find Watch or incoming workout assembly. Assembly ends before HealthKit persistence. The embedded WatchStatus target needs its own provisioning and a bundle ID prefixed by the device app's ID. Unsigned simulator builds use the repository's default ID.

## Next session

See the [v2.0 handoff](.opencode/docs/wearbridge-v2-handoff.md) for proposed work and the [validation checklist](.opencode/docs/validation.md) for device checks. Record verified results under [Validation status](#validation-status).

Test BLE subscriptions with media active, incoming notifications, screen lock, airplane mode and reconnect. Check a synthetic 12345 cm payload saves 123.45 m and a repeated batch creates no duplicate. Verify denied permissions cannot stall later allowed metrics, and that reinstalling the watch app cannot cause ID collisions. Test one watch at a time. Review peer binding and per-metric consent before wider use. Validate walking/running distance attribution against non-walking exercise and avoid overlap with imported workouts. Measure battery use on a stable watch before changing sampling cadence.

## Provenance and verification

### 2.1.0 (4) · December 23, 2026

- Watches keeps saved companions separate from Bluetooth sightings. Confirm each saved removal individually. Bulk cleanup covers only offline sightings at least 30 days old. System pairing and saved Health data remain intact.
- Wear Compose 1.6.2 with Navigation3 1.2.2 builds on SDK 36. Wear Compose 1.7.2 requires SDK 37 and Android Gradle Plugin 9.1.0.
- `bash scripts/test-mac.sh` passed static checks, 250 JVM tests, debug APK assembly, unsigned app and WatchStatus builds, and 303 iOS simulator tests.
- Installed `af0078b` over 2.0.0 (3) on iPhone and Galaxy Watch4. Device queries confirmed 2.1.0 (4) on both. No Wear emulator run. Verify round-screen layouts, rotary focus, BLE reconnection, watch removal, calls, notifications, HealthKit saves, Tiles, Siri, Control Center and Live Activities on paired hardware. See [acceptance checks](.opencode/docs/validation.md).

- https://github.com/k97/WearBridge at 9bd413bf4c938d69e5e65e0dcc2968c4a6ef4a78. Original source tree and commit hashes verified.
- https://github.com/DamianDzi/watch-bridge at bb6f932c6ef3322aa07d17c1d97742a96db6cff5. Integrated the app changes against its vendored upstream baseline, including HealthKit transfer, buffering, retries and triggers.
- https://github.com/piyush140104/galaxy-health-bridge at a63dc28d7e6567992c27a353b07d47067c816770. Adapted its daily Health Services approach into the shared protocol. Separate UI and transport omitted. MIT notices in `docs/health` and `LICENSE`.

## Validation status

### 2.2.0 (5) · December 23, 2026

- **Offline:** `python3 scripts/check.py` and Xcode project lint passed. Five Python connector tests passed, including stdio, invalid files and schema checks against the same synthetic export fixture as XCTest.
- **Wear OS:** `bash scripts/test-mac.sh` passed 333 JVM tests with no failures or skips and assembled the debug APK. In-memory SQLite ran the production migration and checked the Room v3 schema, pending and sent rows, record sequence, imported IDs, checkpoints, summary retention and ACK independence. The separate opt-in probe build was up to date.
- **iOS:** unsigned app and WatchStatus builds passed; 347 simulator tests passed. Synthetic coverage includes tag 11 negotiation, denial, retry, replay, exact ACKs, HealthKit sample construction, gaps, DST, coach progression and preview bytes. Mocked saves and sample construction do not establish a physical HealthKit save.
- **Devices:** verified APK signer continuity, signed iOS app and extension, provisioning, App Groups and HealthKit entitlement. Upgraded iPhone and Galaxy Watch4 in place from 2.1.0 (4). Both reported 2.2.0 (5) and launched. Installed APK checksum matched. Observed foreground bridge service, MTU negotiation, ANCS and B5 subscriptions, plus successful passive registration with activity states requested. The separate count-only probe reported sleep-state support and no available Health Connect provider.
- **Pending:** leave the separate probe counting for the overnight test, then stop it and remove only the probe. Record capability and count-only results privately. Overnight events, matched battery drain, physical sleep saves, reminder forwarding, interactive chart accessibility, Tiles, complication refresh timing and live Codex use remain unverified. No Wear emulator, call, AMS or disconnect/reconnect exercise this run. See [acceptance checks](.opencode/docs/validation.md#v22-health-acceptance-planned).
- **HRV:** licensed Samsung Sensor SDK absent. No HRV collection or transfer. Before enabling, confirm tracker support, valid inter-beat interval quality and five-minute sleep-only windows. With the probe off, compare against a matched overnight baseline; reject more than three additional percentage points of drain. SpO₂ deferred.

### v2.0.0 build 3 — device debugging

- After the watch reinstall and successful reconnect, the user confirmed both apps worked on their devices. This covers basic operation; individual features were not specified.
- Both app targets, WatchStatus and Wear OS use 2.0.0 (3). Static checks passed. Gradle assembled the debug APK and reused 239 passing JVM tests. Unsigned iOS simulator build and 290 XCTest cases passed. The unsigned host still reported HealthKit authorization error 4.
- Device builds: APK signature verified. Development-signed iOS app and embedded WatchStatus signatures, device provisioning, matching App Groups and app HealthKit entitlement verified. The connected iPhone upgraded from 1.1 (2) to 2.0.0 (3) and launched. The watch first upgraded from 1.1 (2); on the later requested reinstall Android reported no existing package. The fresh installation read back 2.0.0 (3) and matched the APK checksum. Required Bluetooth and notification grants were present and the foreground service was running.
- Physical transport: observed MTU 517, ANCS subscription, a disconnect and automatic reconnect, and B5 subscription. Initial B5 writes returned ATT error 8 (insufficient authorization). A subsequent retry succeeded. The active phone selection matched the reinstalled watch's HELLO. Observed an 11-byte control notification consistent with CAPS_REPLY, a successful B6 write, an 18-byte response consistent with a two-ID ACK, successful B7 writes and a later watchdog exchange. No fatal error in the running watch process. The two earlier crash entries predated build 3.
- Transport evidence does not confirm individual HealthKit saves. The App Group snapshot was not found through device tooling. Check on-device widget rendering, HealthKit attribution and an explicit tool action separately. No store publication or battery comparison performed.

### v2 background work and efficiency (local changes on `6e60ea5`)

- The foreground Home list now uses one CoreBluetooth lookup for all service UUIDs per refresh. Only new or renamed watches trigger persistence. Leaving Home stops the list refresh while companion subscriptions continue independently. Health history coalesces saves, reuses daily chart totals and selects the latest heart rate in one pass.
- Watch Device Status observes local battery and Room invalidations while started. The queue count reads immediately on entry and at most once per second during sustained writes. Collector transactions include only changed checkpoints and retry failed baseline-only writes on the existing tick. Health Connect looks up only current import candidates in batches of 500. Sampling, poll interval, reconnect, BLE timing, retention and exact-ID ACK rules are unchanged.
- `bash scripts/test-mac.sh` passed static checks, 239 JVM tests, debug APK assembly, unsigned iOS and WatchStatus compilation, and 290 simulator tests. A synthetic SQLite sweep reset 1,000 marked rows in a 10,000-row queue, updated zero rows on repeat and retained every record. The unsigned simulator still reported HealthKit authorization error 4.
- No physical battery, background reliability or real HealthKit results yet. Run the [paired comparison](.opencode/docs/validation.md#battery-and-background-comparison) on v1.1 and the candidate before claiming improved endurance or changing radio timing.

### v2 widgets, Tiles and complications (local changes on `6e60ea5`)

- The WatchStatus bundle includes a Live Activity plus Home and Lock Screen status widgets. The app and extension need matching App Group provisioning for `group.$(WEARBRIDGE_BUNDLE_ID)`. The shared file contains only connection state, battery and timestamps. No signing account or profile was changed.
- `bash scripts/test-mac.sh` passed static checks, 224 JVM tests, debug APK assembly, unsigned iOS and WatchStatus compilation and 288 simulator tests. Built app and embedded extension plists had matching expanded group and bundle prefixes. Entitlement and project lint passed. The simulator still reported HealthKit authorization error 4.
- No device checks ran. Verify signed App Group access, actual widget and Tile rendering, warm and cold shortcut launches, watch switching, expiry, accessibility and power use. WidgetKit and Wear OS can defer refreshes. See the [device checklist](.opencode/docs/validation.md).

### v2 workout routes (local changes on `6e60ea5`)

- **Health → Workouts → View saved route** loads the exact WearBridge workout and associated route on demand. Checks include app source, selected installation, workout sync ID and matching `-route` ID. The local north-up plot uses an approximate scale without street tiles or a live location request. It splits at invalid fixes and gaps over 120 seconds. The display limit is 100,000 points. No collection, BLE or HealthKit save behavior changed.
- `bash scripts/test-mac.sh` passed static checks, unsigned iOS and WatchStatus builds and 267 simulator tests, including 26 synthetic route tests. Gradle reused the 217 passing JVM tests and debug APK. Project and plist lint passed. The unsigned host still reported HealthKit authorization error 4.
- No physical-device checks ran. Verify HealthKit route visibility and association on a signed iPhone, app-switcher privacy, offline rendering, accessibility and large-route performance. Reader tests inject synthetic points and do not exercise a real HealthKit store.

### v2 camera controls (local changes on `6e60ea5`)

- Optional B7 commands 16–21 add camera capabilities, per-request countdown, integer zoom up to 5×, supported photo flash and silent video. The original STATE mask stays unchanged. Video requires a visible, active preview and explicit opt-in on each open. Stop on either device or at 60 seconds. Success waits for Photos; timeouts leave the outcome unknown.
- `bash scripts/test-mac.sh` passed static checks, 217 JVM tests, debug APK assembly, unsigned iOS and WatchStatus compilation and 241 simulator tests. The unsigned host still reported HealthKit authorization error 4. Protocol tests use synthetic frames; AVFoundation recording and Photos saves were not exercised on hardware.
- Verify preview and interruption handling, rapid stop/reopen, delayed Photos completion, flash support, lens orientation and still quality in video mode. No microphone permission, installation or release action was added.

### v2 watch notifications and decline replies (local changes on `6e60ea5`)

- Watch Notifications offers opt-in grouping, favorites, timed mute, local quiet hours and per-app channel haptics. Calls keep the existing path. Favorite apps bypass the schedule only. Hide preview clears previously posted non-call alerts and session history. Group summaries share the 20-card budget. Swipe and tap cleanup stay local.
- Watch Call replies stores up to eight presets locally, independent of the iPhone list. Reply and alert preferences are excluded from Android backup and transfer. The existing Shortcut transport remains unchanged; a watch tap cannot confirm delivery.
- `bash scripts/test-mac.sh` executed 202 JVM tests, assembled the debug APK and passed unsigned iOS and WatchStatus compilation and 223 simulator tests. The unsigned host still reported HealthKit authorization error 4. Verify channel behavior, group dismissal, DND, alarms, call actions and reply delivery on hardware. No physical-device checks ran.

### v2 Health dashboard (local changes on `6e60ea5`)

- Health history uses paged HealthKit queries scoped to the app source, then checks the selected installation's sync IDs. Daily and monthly summaries include passive activity and the union of measured sleep intervals. The latest heart rate covers 24 hours. Workout details use available statistics only. Goal preferences belong to the saved watch slot. No additional HealthKit read permission or local sample database was added.
- `bash scripts/test-mac.sh` passed static checks, unsigned iOS and WatchStatus compilation and 223 simulator tests. Gradle reused the 167 passing JVM tests and debug APK. Tests inject synthetic HealthKit pages; a test-only workout initializer emits an iOS 17 deprecation warning. The production writer uses `HKWorkoutBuilder`.
- The unsigned simulator reported HealthKit authorization error 4. Verify actual own-source visibility, saves, app-switcher privacy, chart accessibility and year-range performance on a signed iPhone.

### v2 watch selection (local changes on `6e60ea5`)

- **Settings → Manage watches** selects one companion central across health, tools, quick replies and optional live call state. Numbered watch slots are independent of system discovery names. Reconnect on the selected watch to complete the switch. Older global Live Call Status must be enabled again per watch.
- Removal clears the local slot, per-watch trust, permissions and owned trigger/app caches. Unassigned legacy caches can be cleared separately. Saved IDs and nonce ownership digests remain for deduplication. Remote cleanup is unconfirmed; system Bluetooth unpairing remains manual. A changed central identity with an existing nonce pauses health sync.
- `bash scripts/test-mac.sh` passed offline checks, unsigned iOS and WatchStatus compilation and 198 simulator tests. Gradle reused the 167 passing JVM tests and debug APK. The unsigned simulator reported HealthKit authorization error 4. No hardware installations or real saves ran. After the single-watch baseline, verify two-watch standby, switching under backpressure, app restoration and removal using the [checklist](.opencode/docs/validation.md).

### v2 connectivity and status (local changes on `6e60ea5`)

- `bash scripts/test-mac.sh` passed static checks, 167 JVM tests, debug APK assembly, unsigned simulator build with WatchStatus and 155 XCTest cases. Gradle executed the watch stages and reused them on the final Swift-only rerun. The unsigned simulator reported HealthKit authorization error 4; save tests use mocks.
- Home distinguishes system Bluetooth discovery from the bridge handshake and marks a signal overdue after six minutes. Battery readings older than 30 minutes are stale. Watch Device Status shows the queue count while open. Sync Now requests a new sweep without changing negotiation or sampling.
- Opt-in local alerts depend on iOS observing a disconnect and delivering notifications. A reconnect within 60 seconds cancels the disconnect notice. Fresh watch readings at or below 20% alert once per install until at least 25% within the current app run. History is local and capped at 30 entries. Shared diagnostics contain event counts only.
- Still open: physical repair and notification checks, battery baseline and device verification of switching and removal. No new device builds were installed.

### v2 protocol work (local changes on `6e60ea5`)

- Offline integrity checks and independent little-endian validation of all nine shared vectors passed. Gradle executed 161 JVM tests with no failures or skips and assembled the debug APK.
- Unsigned iOS and WatchStatus simulator build passed. The default simulator runner exited or hung before connecting on two attempts. Running the same iOS stage on another iOS 26.5 iPhone simulator passed all 144 XCTest cases. Mixed-version tests use synthetic messages and mocked persistence.
- Physical pairing, mixed-version BLE transfer, subscription handoff, HealthKit persistence and the v1.1 power baseline remain unverified. Keep hardware checks to one watch until the single-watch baseline passes.

### Companion tools 1.1 (build 2), 2026-12-18

- Offline integrity checks passed. A synthetic SQLite check matched migration 1→2 against the Room-generated checkpoint DDL and retained existing queue and source rows. On-device migration remains unverified.
- `bash scripts/test-mac.sh` passed: 140 watch JVM tests, debug APK assembly, unsigned iOS simulator build with embedded WatchStatus extension and 129 XCTest cases. The unsigned host reported a missing HealthKit entitlement. Tests used synthetic records and mocked saves; physical HealthKit persistence remains unverified.
- Version 1.1 (build 2) validation: Gradle reused the 140 passing JVM tests and assembled the debug APK; 129 simulator tests passed. Installed on Galaxy Watch4 and iPhone and read back both versions. Watch upgrade retained app data and the installed APK checksum matched. Signed iPhone build included the HealthKit entitlement and WatchStatus extension. Extension signing used the existing app team and a matching bundle prefix in a temporary project copy.
- Installation only. Verify B7 restoration, queued-command expiry, consent revocation, shutter and Photos saves, ringing under Silent/Focus, contact transfer, notification sound and privacy, Tile/complication launch and Live Activity refresh on paired hardware. Release builds and store distribution were not tested.
- Galaxy Watch4 (API 36): first launch exposed a Bluetooth bond lookup before permission approval, causing a crash. After gating the UI and service, the corrected debug APK was installed and its checksum verified. MainActivity and the connection service were running. Pairing with an iPhone, reconnects, notifications and health transfer remain unverified.
- See `docs/health/health-ble-protocol.md` for remaining device checks. Upgrade both companions together. Pre-upgrade watermarks cannot establish individual saves. A replay of previously saved records using legacy metadata may duplicate them. Legacy sleep summaries remain unsaved and expire under the watch retention policy.
