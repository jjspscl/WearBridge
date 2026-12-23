# Health bridge BLE protocol (contract)

Paired builds use `HealthTlv.kt` and `ios-app/AncsBridge/Health/HealthTLV.swift`. `HealthTlvTest.kt` and `HealthTLVTests.swift` pin the wire layout.

All integers **little-endian**. All timestamps are **epoch milliseconds (u64)**.

## GATT

Service `A0E3D5B1-4C6F-4E8A-9B2D-7F1E3A5C8D0B` (companion service, iOS = GATT server, watch = client):

| Characteristic | UUID tail | Properties | Direction |
|---|---|---|---|
| health-control | `A0E3D5B5-…` | read, notify, write, write-without-response | watch writes HELLO/CAPS/PING; iOS notifies CAPS_REPLY/ACK/TIME_SYNC/PONG |
| health-data | `A0E3D5B6-…` | write, write-without-response | watch writes batches (one complete batch per write) |

Batch size cap: negotiated ATT MTU − 3 (typically 509 bytes with MTU 512).

## Data characteristic framing

```
batch  = [u8 record_count] record+
record = [u8 type][u16 payload_len] payload
payload = [u64 record_id] type_specific_fields
```

`record_id` = Room autoincrement PK on the watch, **monotonic per app install**. Every record carries it — ACKs and iOS-side dedupe depend on it.

**`payload_len` = byte length of the full payload INCLUDING the `u64 record_id`** (e.g. an HR record: `payload_len` = 18). The byte counts in the table below describe the fields *after* `record_id` only.

### Record types

| Type | Value | Fields after record_id |
|---|---|---|
| HR | 1 | `bpm u16`, `start_ms u64` (10 B) |
| STEPS | 2 | `count u32`, `start_ms u64`, `end_ms u64` (20 B) — interval bucket, not whole day |
| SLEEP | 3 | `stage u8`, `start_ms u64`, `end_ms u64` (17 B) |
| SLEEP_SUMMARY | 4 | `start_ms u64`, `end_ms u64`, `stage_count u8`, then per stage: `stage u8`, `minutes u32` (legacy decode only; no new imports or ACK) |
| WORKOUT_HEADER | 5 | `activity u8`, `start_ms u64`, `end_ms u64`, `active_min u32`, `calories_tenths u16` (kcal × 10), `distance_m u32`, `avg_hr u16`, `max_hr u16`, `hr_record_count u16`, `gps_record_count u16` — sent AFTER the workout ends; the two counts are the number of following WORKOUT_HR_STREAM / WORKOUT_GPS *records* the watch will send for it |
| WORKOUT_HR_STREAM | 6 | `sample_count u8` (≤ 255), then per sample: `ts_ms u64`, `bpm u16` |
| WORKOUT_GPS | 7 | `point_count u8` (≤ 255), then per point: `lat i32` (deg × 1e7), `lng i32` (deg × 1e7), `alt_m f32` (IEEE 754), `ts_ms u64` |
| BATTERY | 8 | `percent u8`, `ts_ms u64` (display only; HealthKit has no battery type — still ACKed) |
| FLOORS | 9 | `count u32` whole flights, `start_ms u64`, `end_ms u64` (20 B) |
| DISTANCE_CM | 10 | `count u32` centimetres, `start_ms u64`, `end_ms u64` (20 B) |
| DETECTED_SLEEP | 11 | `start_ms u64`, `end_ms u64`, `source u8` (17 B; 25 B including ID). Source 1 = Wear OS Health Services. |

### Value tables

Sleep stage: `0` awake · `1` light (=asleepCore) · `2` deep (=asleepDeep) · `3` REM · `4` in bed.

Detected sleep requires `1 ≤ ID < Int64.max` (the ACK ledger reserves the upper bound), positive signed 64-bit timestamps with start before end, and duration at most 24 hours. Reject unknown sources and incorrect payload lengths. Save as HealthKit `asleepUnspecified` with the existing per-install sync identifier. WearBridge displays “Detected by watch” and no stages. Apple's Health app controls its own source display. Tag 12 (experimental HRV SDNN) is reserved and disabled pending capability, quality and battery checks. There is no SpO₂ transfer.

Workout activity: `0` running · `1` walking · `2` cycling · `3` swimming · `4` strength · `5` yoga · `6` hiking · `7` elliptical · `8` rowing · `9` HIIT · `10` dance · `11` boxing · `12` pilates · `13` gymnastics · `14` golf · `15` tennis · `16` basketball · `17` soccer · `18` rugby · `19` cricket · `20` skiing · `21` snowboarding · `22` skating · `23` climbing · other = `255` (watch maps unknown ExerciseTypes to 255, iOS maps 255+anything-unknown to `.other`).

## Control characteristic messages

```
HELLO         = 0x01, install_nonce u32, type_bitmap u8, cursor_record_id u64   (watch → iOS)
ACK           = 0x02, count u8, record_id u64 × count                           (iOS → watch)
TIME_SYNC     = 0x03, epoch_ms u64                                              (iOS → watch; also the B5 read value)
PING          = 0x04                                                            (watch → iOS)
PONG          = 0x05                                                            (iOS → watch)
TRIGGER_LIST  = 0x06, count u8, then per trigger: index u8, kind u8, len u16, payload utf8   (iOS → watch)
TRIGGER_FIRE  = 0x07, index u8                                                  (iOS → watch)
TRIGGER_RESULT= 0x08, index u8, result u8                                       (watch → iOS)
APP_LIST_REQ  = 0x09                                                            (iOS → watch; empty body)
APP_LIST      = 0x0A, chunk_index u8, is_final u8, then entries until the chunk's byte cap   (watch → iOS)
CAPS          = 0x0B, proto_ver u16, record_caps u32, feature_caps u32            (watch → iOS)
CAPS_REPLY    = 0x0C, proto_ver u16, record_caps u32, feature_caps u32            (iOS → watch)
```

### Health capability negotiation

1. The watch subscribes to B5, writes the unchanged 14-byte HELLO, then writes CAPS before sending B6. The phone accepts health data only from the active subscribed peer after HELLO. Each new HELLO starts fresh negotiation. The install nonce scopes saved IDs; it does not establish trust. B7 permissions remain independent.
2. Both CAPS messages are exactly 11 bytes. Version 2 uses bit `tag − 1` in `record_caps`. The 2.2 offer is `0x000007F7` (tags 1–3 and 5–11). Version 2.1 supports `0x000003F7`; tag 11 requires explicit agreement on bit `0x400`. `feature_caps` is zero. The phone replies with the intersection. Each side masks unknown bits and treats workout tags 5–7 as a group: clear all three unless all three are supported. Capabilities describe wire support only. HealthKit consent and successful persistence still govern ACKs.
3. The watch accepts a matching version 2 reply during the CAPS write or within five seconds of write completion. Ignore unknown commands, malformed frames, unsupported versions and late replies. On write failure or timeout use `0x000000F7` (tags 1–3 and 5–8). A valid zero intersection permits no records. Skip unsupported rows without ACK or deletion so later supported rows can progress. Retry held rows on a new handshake, subject to normal retention.
4. A v1.1 watch sends HELLO alone and may already send tags 9/10. The phone continues accepting those records on that path, with tag 11 excluded. A v2 watch with a v1.1 phone conservatively holds tags 9–11 because HELLO cannot advertise them. Upgrade both apps for full transfer.

CAPS_REPLY has no attempt ID. After timeout or CAPS write failure, retries on that B5 subscription send HELLO alone and retain the fallback mask. Resubscribe to negotiate again.

Both suites consume [shared synthetic control vectors](fixtures/wire-v2.json) and [B6 batches](fixtures/records-v2.json). `valid` describes strict decoding before capability masking.

### Watch selection and ownership

The selected companion central must subscribe and send a fresh HELLO before B6. Standby watches can receive watchdog PONGs without establishing a health session. Outstanding PONGs are coalesced per subscriber and retried when CoreBluetooth has room. Changing selection invalidates prior outbound queues and session callbacks. Only a successful writer completion for the displayed install advances the Health save time.

The phone records a digest of the central identity and nonce alongside each owned nonce. A different central presenting that nonce cannot import or obtain ACKs for it, even after removal. A changed central identifier with the same watch installation therefore pauses sync and needs investigation. Known nonce ownership and saved-ID ranges survive removal to prevent duplicate saves and cross-watch acknowledgements. HealthKit permissions remain app-wide. Unassigned caches from earlier builds are isolated from active watches.

### Remote triggers

The iPhone stores triggers and the app picker cache separately for each HELLO install nonce. Offline edits use the last selected install. Older global lists have no recorded owner and stay unassigned. After upgrading, reconnect, refresh the app list and recreate triggers for the watch.

`TRIGGER_LIST` replaces the watch's whole stored trigger list (sent after every HELLO and whenever the user edits the list). Trigger kinds: `0` = launch Android package (payload = package name, e.g. `com.spotify.music`), `1` = deep link (payload = URI). **The watch executes only triggers from its stored list — `TRIGGER_FIRE` carries an index, never a raw payload off the wire.** The watch persists the list (SharedPreferences) across reboots. `TRIGGER_LIST` total size must stay ≤ one B5 notification (≤ 509 B; iOS caps the list accordingly).

`TRIGGER_RESULT.result`: `0` launched, `1` no such trigger, `2` launch failed (no activity for package / no handler for URI), `3` blocked by system (background-activity-launch restriction — watch posted a one-tap fallback notification instead).

### Watch app list (picker source)

`APP_LIST_REQ` (empty body) makes the watch reply with its launchable apps as one or more `APP_LIST` writes on …B5. Entry = `[u16 pkg_len][utf8 package][u16 label_len][utf8 label][u8 standalone]` — `standalone` = 1 when the app's manifest declares meta-data `com.google.android.wearable.standalone` = true (works without any phone; 0 otherwise). Both codecs treat the byte as REQUIRED: an entry without it is malformed. Watch sends apps with a MAIN/LAUNCHER intent (excluding itself), label falling back to the package name, sorted by label case-insensitively. A full list usually exceeds one write, so it is **paged**: each write = `[u8 0x0A][u8 chunk_index][u8 is_final]` + as many entries as fit in ≤ 480 B total. chunk_index starts at 0 and increments; the final chunk has `is_final = 1`. The watch enqueues all chunks in order through its serialized write queue so chunks can't reorder.

iOS reassembles: chunk 0 starts a fresh assembly; a chunk whose index ≠ expected+1 resets the partial list (the UI offers a retry); `is_final` flushes the assembled list; a ~5 s timeout aborts a stalled fetch. An empty final chunk is valid (watch has no other launchable apps).

`install_nonce` = random u32 persisted per watch installation. The phone keys saved IDs by nonce. Both the watch database and nonce preferences are excluded from backup and device transfer.

`type_bitmap` bits 0–7 = record types 1–8 the watch intends to send (informational).

`cursor_record_id` = the watch's oldest unsent record ID (informational for iOS).

## Link watchdog

A GATT link can die silently (no disconnect callback — observed on hardware).
While …B5 is subscribed, the watch sends PING every **180 s**. Two consecutive
unanswered PINGs ⇒ the watch treats the link as a zombie and forces a GATT
disconnect (roughly 360–540 s after the last response, subject to scheduling).
The normal reconnect machinery then takes over (iOS state restoration relaunches
the app when the central reconnects).

## Paired build compatibility

Validate both apps from the same revision. Test mixed versions separately in each direction.

- **Data framing unchanged.** Record tags and payloads are as tabled above.
  Tags **9** (whole flights, steps layout: `count u32`, `start_ms u64`, `end_ms u64`,
  28 B payload incl. record_id) and **10** (distance in centimetres,
  converted to metres on iOS; e.g. synthetic 12345 cm ⇒ 123.45 m) are part of the
  current wire. Kotlin and Swift codecs must agree on both.
- **Per-install exact ACK after persistence.** After successful saves, the iPhone
  persists exact IDs as ranges with gaps. It also records IDs for display-only battery
  updates. A replay gets another ACK without another save. The old high-water mark
  cannot prove individual saves and is ignored. HealthKit sync identifiers include
  the installation nonce, record ID and any subsample suffix.
- **Failed IDs stay queued.** Any record whose save fails is not ACKed and remains
  in the watch's Room queue. Other records in the same batch may still be ACKed.
- **Workouts.** Assemble all chunks before writing. A zero-count header is complete.
  A new header abandons an incomplete assembly. HealthKit saves the workout before
  its route. Retry looks up the committed workout and route by sync ID. All required
  permissions and saves must succeed before ACKing the group.
- **Strict chunk counts.** A WORKOUT_HEADER's `hr_record_count` and
  `gps_record_count` must exactly match the number of following records received.
  Duplicate IDs do not count. Extra orphan chunks are left unacknowledged.
- **ACK segments ≤ 20 IDs.** Each ACK write carries `count u8` ≤ 20 IDs
  (20 × 8 + 2 = 162 B). Smaller notification limits further reduce this count.
- **One characteristic write at a time.** ANCS, quick replies and AMS take priority
  over queued B5 and B6 writes. ATT completion frees the queue; only explicit ACKs
  delete records during transfer. The watch prunes rows older than 14 days at startup.
- **Retry sweep.** Un-ACKed records are retried on a sweep. Backoff starts at
  **30 s** and doubles up to a **15 min** cap; resets when outstanding work clears.
- **Manual sync.** The watch coalesces repeated requests during a sweep into one follow-up sweep. Reset the sent flags at its start. Keep the negotiated mask and exact-ID ACK rules. Pending count includes all buffered rows, even when held or awaiting ACK. A phone battery-display update or duplicate ACK cannot advance the Health save timestamp.
- **Flush cadence.** Send after negotiation or fallback, 20 collector signals, or a
  **120 s** timer from the first pending signal. TIME_SYNC is informational.
- **Ping cadence.** PING every **180 s** (see Link watchdog).

### New imports (Health Connect / Health Services sources)

- **Energy:** import **active energy only**. Total daily calories are never imported
  (they may include resting energy).
- **Distance attribution:** walking, running and hiking workout distances are
  **suppressed** in favour of passive motion records, to avoid double counting.
  Only cycling and swimming workouts carry distance. Passive distance is mapped
  to walking/running; attribution needs physical verification during other exercise.
- **Sleep:** measured stages use tag 3. Health Services ASLEEP intervals use tag 11. Never synthesize stages, wake times from missing data, or tag 4 summaries. On iPhone, measured awake periods exclude overlapping detected sleep before calculating asleep time and overnight heart rate. Combine overlapping spans by union. Group gaps up to two hours without counting the gaps as sleep. Use the longest session of at least three hours per local wake day for nights. Calendar totals split at midnight and include shorter periods. Heart samples belong to half-open asleep intervals `[start, end)`.
- **Routes:** only routes already available to the app are imported. No new route
  fetches are performed for import.
- **Health Connect availability:** provider availability on the watch is **uncertain**
  and must be checked at runtime; treat absence as "metric unavailable", not an error
  that stalls other metrics.
- **Passive heart rate** requires both `BODY_SENSORS` and `BODY_SENSORS_BACKGROUND`
  for target SDK 35. Accepted samples are at least five minutes apart within a run.

### Local counters (watch)

Room stores unfinished five-minute step buckets and daily checkpoints atomically with
outgoing rows. Interval steps are preferred. Daily steps, distance and floors rebaseline
on the first fresh point after restart or local midnight. A same-day restart retains
the prior high-water mark against downward corrections.

Room v3 adds a local summary table in the same database. Passive records, their
summaries and changed checkpoints commit together. The summary table has a unique
index on kind, start and end. Acknowledgements affect only the transport queue.
Summaries expire after 48 hours for heart rate and 14 days for activity and sleep.
The open sleep checkpoint survives a process restart. Permission loss or a change
in boot time discards an unfinished interval. Only explicit PASSIVE or EXERCISE
transitions close ASLEEP. Unknown, duplicate and stale transitions never create a wake.

The collector compares checkpoints with the last committed Room rows. Outgoing records always participate in the transaction, even when no checkpoint changed. Failed checkpoint-only writes remain dirty until retried on the next collector tick. Health Connect checks candidate session IDs in indexed batches of up to 500 and retains the full seen-ID ledger. Each transfer batch marks skipped and offered IDs together; only offered IDs can be deleted by an exact ACK. A sweep reset clears non-null sent marks only.

## Risks

- Mixed-version behavior needs hardware validation. A lost reply can defer tags 9–11 until the next handshake; held rows still expire after 14 days.
- Battery and recovery latency are unmeasured. A record larger than MTU minus 3 stays queued until a compatible connection or expiry. New HR/GPS chunks fit a 182-byte payload.
- Counter rebaseline on restart or midnight can omit activity during downtime or counter reset.
- Health Connect provider availability uncertain; sources may be missing on some watches.
- Walking/running distance suppression may under-report if passive motion lacks distance.
- Route import limited to pre-available routes; coverage unknown.
- Retry backoff to 15 min may delay saves while the phone is out of range.
- Exact per-record ACKs increase ACK traffic; throughput on hardware unmeasured.
- Notifications, call, reconnect and AMS paths must be retested alongside the health path.

## Validation matrix

This matrix records the Galaxy Health integration checks for app sources at `189bdde`. Swift tests ran on the iOS 26.5 simulator with synthetic inputs and mocked saves. Watch installation and startup were verified on a Galaxy Watch4; end-to-end checks still require an iPhone. See [the handoff](../../HANDOFF.md#validation-status) for the tested environment and limitations.

| # | Area | Check | Layer | Status |
|---|---|---|---|---|
| 1 | Wire | Record decoding, lengths, byte order | Offline + JVM/XCTest | Paired activity fixtures passed |
| 2 | Tag 10 | Synthetic 12345 cm ⇒ 123.45 m | XCTest | Passed |
| 3 | Tag 9 | Whole-flight payload round-trip (28 B incl record_id) | Offline + XCTest | Passed |
| 4 | ACK | Exact saved IDs only; failures stay queued; battery ACKed | XCTest | Mock passed |
| 5 | ACK | Segments ≤ 20 IDs; one ATT write at a time | Unit + BLE test | Segmentation passed; BLE not run |
| 6 | Dedupe | Repeated batch creates no duplicate HealthKit samples | XCTest + simulator | Mock passed; real store not run |
| 7 | Workouts | Wait for chunks; header-only workout; route retry | XCTest | Mock passed |
| 8 | Retry | Lost ACK and delayed flush | JVM unit | Passed |
| 9 | Timing | Flush ≤120 s; PING 180 s; zombie teardown after 2 misses | Device | not run |
| 10 | Imports | Active energy only; walking/running/hiking distance suppressed | JVM + device | Energy mapping passed; device not run |
| 11 | Sleep | Stage records only; no SLEEP_SUMMARY inference | JVM | Stage mapping passed |
| 12 | Counters | Restart and midnight rebaseline; decreasing totals ignored | JVM + device | JVM passed; device not run |
| 13 | Passive HR | Missing either grant ⇒ no sampling | JVM + device | not run |
| 14 | Routes | Only pre-available routes imported | Device | not run |
| 15 | HC | Provider absent ⇒ metric unavailable, others unaffected | Device | not run |
| 16 | Link | Media active, notifications, screen lock, airplane mode, reconnect | Device (one watch at a time) | not run |
| 17 | Reinstall | New install_nonce prevents ID collision | Device | not run |
