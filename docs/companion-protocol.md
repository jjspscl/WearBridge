# Companion tools v1

Optional B7 (`A0E3D5B7-4C6F-4E8A-9B2D-7F1E3A5C8D0B`) on companion service B1. Encrypted write with response from watch, encrypted notifications from iPhone to that subscriber only. Independent of B5/B6 and their compatibility rules. One watch at a time. No subscription, different version or missing capabilities disables tools only.

Each frame is 6–20 bytes: version 1, opcode, request ID (nonzero unsigned 32-bit little-endian), payload. Decimal codes below. Watch starts with HELLO using a random ID shown on both devices for trust confirmation. Each subsequent watch command increments the ID. No replay across connections. Phone responds with capabilities on HELLO and on changes. ATT completion is transport only. No automatic retry of a timed-out command. Reject old/duplicate command IDs within the session, including while capture is pending.

| Code | Direction | Payload |
|---|---|---|
| 1 HELLO | watch → phone | empty |
| 2 STATE | phone → watch | one mask byte: 1 trusted, 2 camera allowed, 4 camera ready, 8 ring allowed, 16 contacts allowed. ID = HELLO ID. Untrusted mask = 0. |
| 3 RESULT | either | original request ID, one byte: 0 completed, 1 denied, 2 unavailable, 3 failed, 4 cancelled |
| 4 CAPTURE | watch → phone | delay seconds (0,3,10), count (1,3). Success only after Photos save. |
| 5 FLIP, 6 CANCEL | watch → phone | empty |
| 7 RING, 8 STOP | either | empty. Stop both local and remote alerts; 30 s maximum. |
| 9 CONTACT | phone → watch | index byte starting at 0, total chunk count (1–16), 1–12 bytes of UTF-8 `name` + NUL + `number`, same ID throughout. Append one selected contact after full validated reassembly. |
| 10 CLEAR | phone → watch | empty. Clear all shared contacts. |
| 16 CAMERA_STATE | phone → watch | HELLO ID. Three bytes: flags (1 video enabled for this preview, 2 recording, 4 photo flash supported, 8 flash on, 16 busy), maximum zoom (1–5), current zoom (1–maximum). |
| 17 COUNTDOWN | phone → watch | Outstanding CAPTURE ID. Remaining seconds (one byte, 0–10). Zero ends the countdown. |
| 18 ZOOM | watch → phone | One byte: integer factor 1–5, bounded by the current lens. |
| 19 FLASH | watch → phone | One byte: 0 off, 1 on for still photos. |
| 20 VIDEO_START | watch → phone | Empty. Requires visible preview, camera grant and separate opt-in on the phone. Silent recording, up to 60 seconds. |
| 21 VIDEO_STOP | watch → phone | Empty. Finalize recording and save to Photos. |
| 126 RESYNC | phone → watch | empty, ID 1. A restored iPhone peripheral requests a fresh HELLO. Drop old grants, commands and contacts before starting over. |

Clear transfers and contacts on disconnect, revoke or new session. Only selected contacts, in memory; no inferred caller identity. No health grants required. Synthetic fixture: capture after 3 seconds, burst of 3, ID 0x12345678 = `01 04 78 56 34 12 03 03`; success = `01 03 78 56 34 12 00`.

### Optional camera controls

The original STATE mask remains unchanged. A trusted, camera-ready session enables additional controls only after CAMERA_STATE with the matching HELLO ID. Legacy watches can ignore the new frames. Example: a video-enabled rear camera with flash available, 5× maximum and 2× selected, HELLO ID 1: `01 10 01 00 00 00 05 05 02`. Countdown ticks and camera state are replaceable during backpressure.

Recording status comes from the iPhone. The VIDEO_START result is deferred until the clip finishes. A watch VIDEO_STOP has its own result for the same save. Neither command may report completed before Photos confirms the save. The watch allows 90 seconds for START and the usual 20 seconds for STOP. A timeout leaves the outcome unknown. No audio is captured. Losing the visible session cancels unsubmitted work. A save already submitted to Photos can finish after closing.

### Selecting a watch

The iPhone routes B5/B6, B7, quick replies and optional live call state through one selected `CBCentral.identifier`. Scanned peripheral names and discovery IDs do not establish this identity. Selection survives link loss and restoration. A standby B7 HELLO can supply a temporary match code only. Selecting its watch does not confirm trust. Confirmed trust and grants persist independently for each central, and live call state defaults to off for each watch.

Switching clears pending notifications on the BLE channels, contact transfers, camera and ring sessions and display state. A new Tools HELLO is requested with RESYNC. Reconnect from the selected watch for a fresh health HELLO. Removing a watch clears local permissions and its installation caches. Remote CLEAR, STATE and trigger replacement are best effort; no remote wipe is implied. System Bluetooth pairing and ANCS remain under OS control.

## Failure handling and device acceptance

- Compare the decimal HELLO ID on the watch and iPhone before trusting the current subscriber. A second subscriber cannot issue commands on that session. Revoking contact permission must discard queued chunks and the watch list. The phone lists contacts only after a matching successful RESULT. Test a denied grant, lost last chunk and disconnect during transfer using synthetic contacts.
- Watch drops unsent B7 writes after five seconds or a session change. After 20 seconds without a result the watch reports an unknown outcome. Check Photos before initiating a new capture. A stalled B7 write or subscription disables tools until reconnect; late B7 callbacks must leave other operations alone. An underlying Bluetooth stack stall can still trigger the existing link watchdog.
- With music, notifications and health active, verify B7 absent, subscription rejected, delayed writes and restored peripheral state. RESYNC (`01 7e 01 00 00 00`) clears transient watch state and generates a new HELLO without replay. Check that an old or duplicated shutter request never creates a second burst.
- Verify no capture when preview is closed, permission denied, iPhone locked, or during backgrounding. Confirm 0/3/10-second single and three-photo captures in Photos; check that cancellation stops future shots. An already submitted save may finish.
- Test ring and stop in both directions, disconnect and 30-second limit. A background iPhone uses a local notification. A successful schedule cannot guarantee an audible alert under Focus or Silent mode.
- Verify watch Tile, complication, per-app filtering and session history cleanup. Watch swipe is local. Confirm only explicitly selected ANCS actions affect the phone. Check Live Activity start/stop, five-minute stale indication and navigation to Tools on supported iPhones.
