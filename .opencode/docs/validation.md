# WearBridge acceptance checklist

Use this checklist for the [v2.0 milestone](wearbridge-v2-handoff.md). The [public handoff](../../HANDOFF.md#validation-status) records prior results. All rows below require fresh evidence on the candidate revision.

## Verification sequence

1. Check `git status --short --branch`, then `python3 scripts/check.py`. Resolve compiler failures before other issues. Use synthetic fixtures and redact diagnostic output.
2. On macOS the lead runs `bash scripts/test-mac.sh` once at a time. Use JDK 17, Android SDK 36, full Xcode and an iOS 26+ simulator. Elsewhere run available stages in the [README](../../README.md#local-validation). Run independent stages if one fails.
3. Preserve the v1.1 regression coverage. Report offline checks, JVM tests, APK assembly, unsigned iOS and widget build, XCTest and physical runs separately. Distinguish cached, executed, blocked and skipped checks. Include revision and failure reason without personal details.
4. For authorized hardware checks, start with one stable watch and a provisioned iPhone on the same revision. Confirm the signed app has HealthKit and matching WatchStatus provisioning. Verify device versions separately from feature behavior.

## Hardware and regression matrix

| Area | Exercise | Pass condition |
| --- | --- | --- |
| Setup | Fresh start, upgrade, optional grants denied, mismatched trust codes, revoke and reconnect | No early bond lookup or service start without required permissions. Optional denials leave unrelated functions usable. No actions for untrusted peers. |
| Link | Screen lock, app restoration, airplane mode, Bluetooth off/on, reboot and range loss while media, calls, alerts and sync run | ANCS and AMS recover. Missing or stalled B7 leaves other paths usable. Fresh HELLO clears old actions and contacts. Record reconnect latency. |
| Alerts and history | Deny and enable notifications, disconnect for 30 and 90 seconds, reconnect, replay low battery readings, share diagnostics and clear history | No delayed alert after a quick reconnect. Fresh ≤20% triggers once until ≥25%. History retains 30 events; export contains counts only. Check background and Focus behaviour. |
| Device Status | Compare displayed battery with the watch, manually retry during a workout upload, disconnect and use Repair connection | Sync Now stays unavailable offline. Eligible rows retry after the current sweep. Held IDs remain buffered. A battery ACK does not advance the Health save time. |
| Health records | Use `12345 cm`, truncated frames, a failed ID between two successes, repeated batches and denied metrics | Confirm `123.45 m` at the correct source in Health. Exact saved IDs persist before ACK; display-only battery IDs are the sole exception. Failed rows remain retryable and later successes proceed. No duplicate writes. |
| Health negotiation | After same-revision checks, pair v2 watch with v1.1 phone, reverse versions, then reconnect both on v2 | After five seconds without a reply the watch holds flights and distance while later HR transfers. The v2 phone accepts legacy watch records after HELLO. On v2 reconnect held rows transfer once and only saved IDs clear. |
| Health lifecycle | Offline queue, Room migration, restart, reinstall, midnight, stale and decreasing counters, completed workout chunks and route retry | Preserve pending rows and per-install identity. No ID collisions or overlapping distance. Confirm accessible provider data, measured sleep stages only, and "Detected by watch" intervals with no inferred stages. |
| Health dashboard | On a signed iPhone, compare saved WearBridge samples against another source and another watch. Check unlock, partial permissions, rapid range changes, watch switching, goal edits, VoiceOver and the app switcher with a workout open. | Show only the selected installation, with no additional read prompt. Missing data stays distinct from zero. Confirm measured sleep across midnight, no duplicate workout distance, correct 7/30-day and 12-month totals, private inactive snapshots and no stale detail views. |
| Workout route | Open a saved route on a signed iPhone in airplane mode. Try missing, single-point, fragmented and long tracks. Zoom, scrub, background the app, switch watches and reopen. | Only the selected installation's associated route appears. No street tiles, live location prompt or coordinates in diagnostics. Confirm marker positions, scale, VoiceOver, gaps, stale-view cleanup and responsiveness near the point limit. |
| Camera | Preview closed, foreground, locked, inactive and background; delays 0/3/10 s, burst 1/3, flip, cancel, retry, lost result | Confirm successful shots in Photos. No duplicate captures. Never replay expired commands. Report unknown outcomes honestly. Verify each new control only on supported hardware. |
| Camera extensions | Compare a legacy pair with both apps upgraded. Flip lenses, change zoom, toggle photo flash and cancel during a countdown or burst. | Legacy shutter still works. Current controls follow the active lens. Only the outstanding photo request updates its countdown. No extra shots after cancellation. |
| Silent video | Enable per-preview video, start and stop from watch, stop on phone, test 60-second limit, close during startup/recording/save, reopen quickly, revoke permission and disconnect. | Verify a visible recording indicator, no audio track or microphone prompt, one playable Photos asset per successful request. Unsubmitted footage is discarded. No stale callbacks, duplicate clips or recording before explicit opt-in. Check lens rotation, size and quality on hardware. |
| Find and contacts | Ring and stop both ways, Silent/Focus, blocked sound, lost contact chunk, picker open during peer change, revoke mid-transfer | Stop within 30 s. Distinguish scheduled notification from audible alert. Only confirmed contact transfers count. No data crosses sessions. |
| Notifications | Allow/Silent/Block, hidden previews, explicit actions, watch swipe, phone removal, search, reconnect | Preserve calls, local swipe and explicit action semantics. No blocked content in history or diagnostics. Session data clears on disconnect. |
| Alert preferences | Group several synthetic apps; tap, swipe and remove the last child. Check overnight quiet hours, favorite exceptions, timed mute expiry, iPhone silence, DND and channel overrides. Enable Hide preview after posting. | Group summaries stay silent and clear with the last child. No action on iPhone from swipe or tap. Old previews clear locally. Favorites bypass only quiet hours. No duplicate vibration or call changes. |
| Decline replies | On a small round watch edit, move and reset presets. Use synthetic recipients and explicit confirmation in the Shortcut. Test locked phone, connection loss and multibyte text. | No transmission from settings. Incoming calls use current watch presets. Check full message readability, payload size and delivery independently. |
| UI and accessibility | [Design flows](ui-ux.md), small and large round screens, rotary/touch, VoiceOver, TalkBack, font scaling, reduced motion, light/dark modes, stale widgets and Live Activity expiry | Controls remain reachable and labelled without clipping. No sensitive details on shared surfaces by default. Stale values show their age. |
| Widgets and watch shortcuts | Check signed App Group sharing, small/medium Home widgets, all Lock Screen families, legacy Tools, dedicated Tiles and short-text complications. Launch cold and warm, change watches, stop the service, and wait beyond expiration. | Only the selected watch's status appears. Old snapshots expire. Each tap opens the expected controls without starting a capture, ring or transfer. Confirm that removing a watch clears the cached reading and a missing group shows no shared status. |
| Multi-watch | After single-watch checks, switch peers with outstanding transfers and different grants. Reconnect the selected watch, leave the other subscribed for two watchdog intervals, then restart the phone app. | Only the selected watch receives companion calls, commands, app lists and health acknowledgements. Standby watchdog PONGs do not update the selected session. Verify independent Tools grants and no contacts or stale alerts cross sessions. |
| Removal | Remove an inactive and an active watch, including while offline or the BLE buffer is full. Relaunch, then explicitly add the removed watch again. | Local app lists and grants stay cleared. No automatic replacement after removal. Re-adding requires fresh Tools consent. Previously saved records stay deduplicated. Verify system unpairing separately. |

## v2.2 health acceptance (planned)

Planned rows only. No results recorded. Each needs fresh evidence on the candidate revision; mark cached, executed, blocked or skipped.

| Area | Exercise | Pass condition |
| --- | --- | --- |
| Hub cards and charts | Open each card and detail chart with synthetic data, including days with gaps | Check date ranges, sleep source, touch, rotary, VoiceOver, text alternatives and missing-data states. |
| Sleep copy | Compare a measured-stage night with an interval-only "Detected by watch" night | Stages appear only when supplied. No stages, wake times or scores inferred. |
| Coach eligibility | Test 2 and 3 completed nights in 14 days, DST changes, naps and low adherence | Show progress until eligible. Four successful weeks complete a plan. Repeat low-adherence weeks up to eight total weeks. |
| Consent reminders | Enable and disable reminders; check the lock-screen text | Generic ANCS text only by default. No health values or metric names. Off switch works. |
| Keys | Inspect the built app and config for keys | No built-in AI or cloud key. Coach and connector need no API key. |
| JSON preview and share | Open the daily preview, share, dismiss | Share needs an explicit tap. No raw samples or device identifiers in the file. |
| Read-only connector | Follow [tools/health-mcp/README.md](../../tools/health-mcp/README.md) with synthetic data | Off by default. Read-only. No write or save path. |
| Tiles and complications | Connected watch with defaults; hide from watch hub; disconnect | Shown by default when connected. Refreshed hidden or disconnected surfaces show no cached values. The local hub remains available. |
| Developer probe | Build with `-PwithHealthProbe` and `:probe:assembleDebug`; tap **Start counts**; stop after an overnight run; remove | Count-only. Stops on request. Removal leaves no probe build in the release app. |
| HRV (developer-only) | Record baseline with probe off. If licensed SDK and valid IBI status are available, compare matched nights with five-minute sleep-only windows. | At most 3 additional percentage points of overnight drain. No transfer until capability, signal quality and budget are verified. |
| SpO₂ | Confirm absence | Deferred; no UI or transfer. |

## v2.1 planned cleanup checks

Planned rows only. No results recorded. Each needs fresh evidence on the candidate revision; mark cached, executed, blocked or skipped.

| Area | Exercise | Pass condition |
| --- | --- | --- |
| Watches screen | Add two synthetic watches, set nicknames, view dates, remove one saved watch with confirmation, forget one offline discovered device | Saved removal clears local lists, grants and cached readings; Health records stay deduplicated; system unpairing is not claimed. Offline forget only removes the discovery entry. Copy differs between the two actions. Re-add requires fresh Tools consent. |
| Removal edge cases | Remove while offline, with a full BLE buffer, and mid-transfer; relaunch | No automatic replacement. No stale alerts or contacts cross sessions. |
| Watch swipe undo | Swipe a notification on the watch, tap Undo, let the window expire, reconnect | Undo restores the row locally with no phone command. After expiry the dismissal stands. ANCS actions unchanged. No timer keeps running after the screen closes. |
| Bluetooth settings links | Try Bluetooth on, off and denied | The watch opens Bluetooth settings or offers manual steps. The iPhone explains manual unpairing separately from app permissions. |
| Live Activity: Find Watch | Start, stop from watch, stop from phone, timeout, disconnect | Activity starts with the task and ends with it. Content has no sensitive data. No activity for camera or status. |
| Live Activity: transfer | Start workout assembly in the foreground, interrupt, complete, disconnect | Activity ends with assembly, timeout or disconnect. No HealthKit save inferred. |
| Siri and Controls | Invoke each Siri phrase, Shortcut and Control from locked and unlocked states, including after removing the watch | Opens the target screen only; no capture, ring or transfer starts without confirmation. |
| Wear OS Tiles and complications | Add, open and remove each Tile and complication; unpair the watch | One task per Tile. Opening does not restart a running task. Unpaired state shows "Not set up", not cached values. |
| Accessibility | VoiceOver, TalkBack, largest Dynamic Type, reduced motion, light/dark, small and large round screens, 48dp/44pt targets | Watches rows, Undo and removal dialogs are labelled and reachable. No colour-only state. Nicknames and dates read in order. |
| Permission checks | Deny Bluetooth and notifications, then grant later | Denied state explains what stops and offers Bluetooth settings. Watches screen stays usable. Grant restores features without restart. |

**Proposed measurement targets:** frequent actions within two taps from the relevant entry point, shutter dispatch under one second excluding timer and save, and reconnect within 30 seconds under normal supported conditions. Compare battery usage over 24–48 hours against v1.1 under equivalent settings and workload. Record deviations and test conditions.

Before release, review the [health contract](../../docs/health/health-ble-protocol.md), [tool recovery cases](../../docs/companion-protocol.md) and outstanding findings. Record unsupported features and skipped tests explicitly. Keep signing material, raw logs, device identifiers, notification text and health data out of reports.

## Battery and background comparison

1. After device authorization, run v1.1 and the candidate on the same paired hardware for 24–48 hours each. Match starting charge, brightness, always-on display, grants, radios, watch face, background settings and workload. Exclude charging periods. Test optional widgets and Tiles separately from the matched baseline.
2. Record elapsed unplugged hours and percentage-point loss for each device separately. Report loss per hour, reconnect delays, unexpected disconnect count, missed synthetic alerts and outstanding queue counts. Repeat an inconsistent run before attributing a difference to the app.
3. On the candidate, compare Home visible, another tab visible and phone locked. Confirm display discovery stops when Home is hidden. Exercise notification, call, media, sync and restoration while locked. Verify no missed saves or duplicate imports after a backlog drains.
4. Enter and leave Device Status on the watch. Verify prompt reads on resume, no idle polling and a bounded queue-count refresh rate during a transfer. Check a failed baseline save retries without a new measurement. Capture only aggregate findings in the handoff.
