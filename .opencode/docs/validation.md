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
| Health records | Use `12345 cm`, truncated frames, a failed ID between two successes, repeated batches and denied metrics | Confirm `123.45 m` at the correct source in Health. Exact saved IDs persist before ACK; display-only battery IDs are the sole exception. Failed rows remain retryable and later successes proceed. No duplicate writes. |
| Health lifecycle | Offline queue, Room migration, restart, reinstall, midnight, stale and decreasing counters, completed workout chunks and route retry | Preserve pending rows and per-install identity. No ID collisions or overlapping distance. Confirm accessible provider data and measured sleep stages only. |
| Camera | Preview closed, foreground, locked, inactive and background; delays 0/3/10 s, burst 1/3, flip, cancel, retry, lost result | Confirm successful shots in Photos. No duplicate captures. Never replay expired commands. Report unknown outcomes honestly. Verify each new control only on supported hardware. |
| Find and contacts | Ring and stop both ways, Silent/Focus, blocked sound, lost contact chunk, picker open during peer change, revoke mid-transfer | Stop within 30 s. Distinguish scheduled notification from audible alert. Only confirmed contact transfers count. No data crosses sessions. |
| Notifications | Allow/Silent/Block, hidden previews, explicit actions, watch swipe, phone removal, search, reconnect | Preserve calls, local swipe and explicit action semantics. No blocked content in history or diagnostics. Session data clears on disconnect. |
| UI and accessibility | [Design flows](ui-ux.md), small and large round screens, rotary/touch, VoiceOver, TalkBack, font scaling, reduced motion, light/dark modes, stale widgets and Live Activity expiry | Controls remain reachable and labelled without clipping. No sensitive details on shared surfaces by default. Stale values show their age. |
| Multi-watch | After single-watch checks, switch peers with outstanding transfers and different grants | No shared commands, permissions, caches, contact data or health acknowledgements across peers. |

**Proposed measurement targets:** frequent actions within two taps from the relevant entry point, shutter dispatch under one second excluding timer and save, and reconnect within 30 seconds under normal supported conditions. Compare battery usage over 24–48 hours against v1.1 under equivalent settings and workload. Record deviations and test conditions.

Before release, review the [health contract](../../docs/health/health-ble-protocol.md), [tool recovery cases](../../docs/companion-protocol.md) and outstanding findings. Record unsupported features and skipped tests explicitly. Keep signing material, raw logs, device identifiers, notification text and health data out of reports.
