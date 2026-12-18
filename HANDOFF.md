# WearBridge • Galaxy Watch4 to Apple Health

Use the fork's `main` as the integration baseline for new topic branches. Build both apps from the same revision because the health protocol extends the original record types. Keep signing credentials and device configuration local.

## First run on macOS

1. Open this directory in your harness. Check `git status` and run `python3 scripts/check.py`. Use full Xcode with an iOS 26+ simulator, Python 3, JDK 17 and Android SDK platform 36. Set `JAVA_HOME` and `ANDROID_HOME` if installed elsewhere. Gradle needs network access on first run.
2. Run `bash scripts/test-mac.sh`. It runs the watch JVM tests, builds a debug APK, and runs XCTest on a simulator. The two stages can be run separately using the commands in that script. The Xcode project is checked in.
3. For device testing, follow the [local signing setup](README.md#iphone-companion) in `ios-app/Config/Local.xcconfig`. Verify HealthKit entitlement and provisioning for the app and provisioning for WatchStatus. Use Android Studio or wireless ADB to install the debug APK on an already set up, stable watch running Wear OS 4+. A watch that still bootloops cannot run this app. Pair through the iOS companion, grant the desired permissions and confirm the data source in Health.
4. Before publishing, check the push destination and review the staged diff for local Xcode changes, signing settings and device data. The original `scripts/publish-fork.sh` helper only publishes `feature/galaxy-health`; it does not update `main`.

## Implementation map

- `wearos-app/app/src/main/java/com/wearos/ancsbridge/health` holds HealthServicesCollector, StepsBucket, DailyCounter, Room storage, HealthRecordMapper and HealthTlv. Prefer interval steps. Only fall back to daily steps when interval steps are unsupported. Use daily distance and floors when advertised.
- `ios-app/AncsBridge/Health` holds the decoder, ACK state and HealthKitWriter. The iPhone acts as the BLE peripheral. The watch writes batches to B6 and subscribes to B5 for acknowledgements. The paired apps use the watch-bridge protocol, not Galaxy Health Bridge's separate GATT server. Health transport requests link encryption.
- `docs/health/health-ble-protocol.md` preserves the donor protocol and documents the current paired-app contract. Wire is unchanged; tags 9 (whole flights) and 10 (centimetres converted to metres on iOS) are part of it. The 8-bit capability bitmap cannot advertise these, so mixed-version pairs are unsupported until version negotiation exists.
- Current contract: per-install exact saved-ID ACK after persistence (battery IDs included); failed IDs stay queued until a successful retry or the 14-day retention cutoff. Assemble complete workouts before saving and resume failed routes by sync identifier. ACK segments contain at most 20 IDs. The shared characteristic write queue prioritizes interactive actions. Retry sweeps back off from 30 seconds to 15 minutes. A lone collector signal starts a 120-second timer. PING runs every 180 seconds.
- Imports: active energy only (no total calories); walking/running/hiking workout distance suppressed in favour of passive motion; actual sleep stages only; routes already available only. Health Connect provider availability is uncertain and checked at runtime.
- Passive HR requires foreground and background body-sensor grants on target SDK 35. Room v2 stores unfinished step buckets and the daily high-water marks. Daily totals rebaseline after restart and local midnight; equal, stale and decreasing totals create no records. Activity during downtime or counter resets may be omitted.
- No sleep inference, ECG or SpO2 implementation is claimed.

## Companion tools

- See `docs/companion-protocol.md` for the optional encrypted B7 channel and hardware acceptance checks. Watch `tools/` and iOS `AncsBridge/Tools/` share 6–20 byte frames. Compare the decimal code before granting camera, ringing or selected-contact access. B7 has independent peer binding and session recovery; existing health compatibility rules still apply.
- Watch Tile and short-text complication open Camera & tools. Capture requires an active, visible iPhone preview. A successful capture RESULT follows Photos persistence. Ring alerts expire after 30 seconds; background iPhone alerts depend on notification settings. Selected contacts stay in memory for the session. No reliable incoming number is available for caller matching.
- Watch Notifications offers Allow/Silent/Block, body hiding and optional searchable session history (50 alerts). Swipes remain local; use explicit ANCS actions. The System tab starts a Live Activity with a Tools shortcut. The embedded WatchStatus target needs its own provisioning and a bundle ID prefixed by the device app's ID. Unsigned simulator builds use the repository's default ID.

## Next session

See the [v2.0 handoff](.opencode/docs/wearbridge-v2-handoff.md) for proposed work and the [validation checklist](.opencode/docs/validation.md) for device checks. Record verified results under [Validation status](#validation-status).

Test BLE subscriptions with media active, incoming notifications, screen lock, airplane mode and reconnect. Check a synthetic 12345 cm payload saves 123.45 m and a repeated batch creates no duplicate. Verify denied permissions cannot stall later allowed metrics, and that reinstalling the watch app cannot cause ID collisions. Test one watch at a time. Review peer binding and per-metric consent before wider use. Validate walking/running distance attribution against non-walking exercise and avoid overlap with imported workouts. Measure battery use on a stable watch before changing sampling cadence.

## Provenance and verification

- https://github.com/k97/WearBridge at 9bd413bf4c938d69e5e65e0dcc2968c4a6ef4a78. Original source tree and commit hashes verified.
- https://github.com/DamianDzi/watch-bridge at bb6f932c6ef3322aa07d17c1d97742a96db6cff5. Integrated the app changes against its vendored upstream baseline, including HealthKit transfer, buffering, retries and triggers.
- https://github.com/piyush140104/galaxy-health-bridge at a63dc28d7e6567992c27a353b07d47067c816770. Adapted its daily Health Services approach into the shared protocol. Separate UI and transport omitted. MIT notices in `docs/health` and `LICENSE`.

## Validation status

Application and test sources: companion tools 1.1 (build 2), 2026-12-18. Re-run checks after changes to either app.

- Offline integrity checks passed. A synthetic SQLite check matched migration 1→2 against the Room-generated checkpoint DDL and retained existing queue and source rows. On-device migration remains unverified.
- `bash scripts/test-mac.sh` passed: 140 watch JVM tests, debug APK assembly, unsigned iOS simulator build with embedded WatchStatus extension and 129 XCTest cases. The unsigned host reported a missing HealthKit entitlement. Tests used synthetic records and mocked saves; physical HealthKit persistence remains unverified.
- Version 1.1 (build 2) validation: Gradle reused the 140 passing JVM tests and assembled the debug APK; 129 simulator tests passed. Installed on Galaxy Watch4 and iPhone and read back both versions. Watch upgrade retained app data and the installed APK checksum matched. Signed iPhone build included the HealthKit entitlement and WatchStatus extension. Extension signing used the existing app team and a matching bundle prefix in a temporary project copy.
- Installation only. Verify B7 restoration, queued-command expiry, consent revocation, shutter and Photos saves, ringing under Silent/Focus, contact transfer, notification sound and privacy, Tile/complication launch and Live Activity refresh on paired hardware. Release builds and store distribution were not tested.
- Galaxy Watch4 (API 36): first launch exposed a Bluetooth bond lookup before permission approval, causing a crash. After gating the UI and service, the corrected debug APK was installed and its checksum verified. MainActivity and the connection service were running. Pairing with an iPhone, reconnects, notifications and health transfer remain unverified.
- See `docs/health/health-ble-protocol.md` for remaining device checks. Upgrade both companions together. Pre-upgrade watermarks cannot establish individual saves. A replay of previously saved records using legacy metadata may duplicate them. Legacy sleep summaries remain unsaved and expire under the watch retention policy.
