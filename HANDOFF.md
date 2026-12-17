# WearBridge • Galaxy Watch4 to Apple Health

The local branch feature/galaxy-health starts at the exact upstream commit below. Its Git history is shallow. No account, certificate or device is configured. Both apps must come from this branch because the new record types extend the protocol.

## First run on an M1

1. Open this directory in your harness. Check git status and run python3 scripts/check.py. Use full Xcode with an iOS 26+ simulator, Python 3, JDK 17 and Android SDK platform 36. Set JAVA_HOME and ANDROID_HOME if installed elsewhere. Gradle needs network access on first run.
2. Run bash scripts/test-mac.sh. It runs the watch JVM tests, builds a debug APK, and runs XCTest on a simulator. The two stages can be run separately using the commands in that script. The Xcode project is checked in.
3. For device testing, use your own signing team and unique bundle ID in ios-app/AncsBridge.xcodeproj. Verify HealthKit entitlement and provisioning. Keep personal changes local. Use Android Studio or wireless ADB to install the debug APK on an already set up, stable watch running Wear OS 4+. A watch that still bootloops cannot run this app. Pair through the iOS companion, grant the desired permissions and confirm the data source in Health.
4. Optional publication from a clean branch with an authenticated GitHub CLI uses bash scripts/publish-fork.sh. This creates or reuses a public fork of k97/WearBridge, verifies its parent, downloads missing history and pushes feature/galaxy-health without force. It leaves the default branch unchanged. The archive works offline for editing. Do not publish device logs.

## Implementation map

- wearos-app/app/src/main/java/com/wearos/ancsbridge/health holds HealthServicesCollector, StepsBucket, DailyCounter, Room storage, HealthRecordMapper and HealthTlv. Prefer interval steps. Only fall back to daily steps when interval steps are unsupported. Use daily distance and floors when advertised.
- ios-app/AncsBridge/Health holds the decoder, ACK state and HealthKitWriter. The iPhone acts as the BLE peripheral. The watch writes batches to B6 and subscribes to B5 for acknowledgements. The paired apps use the watch-bridge protocol, not Galaxy Health Bridge's separate GATT server. Health transport now requests link encryption.
- docs/health/health-ble-protocol.md preserves the donor protocol. This branch adds tags 9 (whole flights) and 10 (centimetres converted to metres on iOS). Both use the steps layout, 28 little-endian payload bytes comprising u64 ID, u32 count, u64 start and u64 end in Unix milliseconds. The original 8-bit capability bitmap cannot advertise these extensions. Add explicit version negotiation before supporting mixed versions.
- The first daily value after restart or local midnight establishes a baseline. Equal, stale and decreasing totals do not create new records. This avoids replaying the day but can omit activity during downtime or after counter resets. Persist the high-water mark atomically with record insertion in a future revision.
- Daily total calories are excluded because they may contain resting energy. Do not label them as active calories. Heart rate is sampled periodically. Sleep and workouts depend on records being available on the watch. No sleep inference, ECG or SpO2 implementation is claimed.

## Next session

Run native suites and fix integration failures. Test BLE subscriptions with media active, incoming notifications, screen lock, airplane mode and reconnect. Check a synthetic 12345 cm payload saves 123.45 m and a repeated batch creates no duplicate. Verify denied permissions cannot stall later allowed metrics, and that reinstalling the watch app cannot cause ID collisions. Test one watch at a time. Review peer binding and per-metric consent before wider use. Validate walking/running distance attribution against non-walking exercise and avoid overlap with imported workouts. Measure battery use on a stable watch before changing sampling cadence.

## Provenance and verification

- https://github.com/k97/WearBridge at 9bd413bf4c938d69e5e65e0dcc2968c4a6ef4a78. Original source tree and commit hashes verified.
- https://github.com/DamianDzi/watch-bridge at bb6f932c6ef3322aa07d17c1d97742a96db6cff5. Integrated the app changes against its vendored upstream baseline, including HealthKit transfer, buffering, retries and triggers.
- https://github.com/piyush140104/galaxy-health-bridge at a63dc28d7e6567992c27a353b07d47067c816770. Adapted its daily Health Services approach into the shared protocol. Separate UI and transport omitted. MIT notices in docs/health and LICENSE.

Offline checks cover source membership and mappings only. The Linux preparation host could not download Gradle 8.13 and has no Xcode. Neither native suite nor hardware validation has run. No hosted fork was created here.
