# WearBridge v2.0 implementation handoff

**Goal:** one coordinated, local-first release for iOS 26+ and stock Wear OS 4+. Keep the core experience usable without a subscription or cloud account. Version 2.0.0, build 3 is proposed; check distribution history before assigning the build number.

**Starting point:** v1.1 (build 2), commit `e9a8176`. Both installations were verified. End-to-end hardware behavior remains open. See [verified results](../../HANDOFF.md#validation-status), [design decisions](ui-ux.md) and [acceptance checks](validation.md). All work below is planned.

## First session

1. Read [development rules](../../AGENTS.md) and the platform guides linked from the [index](README.md). Check branch, remote divergence and local changes. Preserve local commits, agent edits and signing overrides. Run `python3 scripts/check.py` before editing.
2. Confirm the fork's updated `main` contains v1.1 before starting `feature/wearbridge-2.0`. Keep publication and signing decisions separate from routine implementation. Check local provisioning before authorized device work.
3. Establish a single-watch hardware baseline first. Measure pairing, reconnect, sync, shutter and battery consumption on v1.1. Record gaps and agree on acceptance criteria before changing sampling or connection behavior.
4. Define version negotiation, per-peer ownership and matching Kotlin/Swift fixtures before parallel protocol changes. Older pairs currently lack health negotiation for tags 9 and 10. B7 tool support does not establish health compatibility.

## Delivery order within one milestone

| Work | Deliverable and dependencies |
| --- | --- |
| Connectivity | Manual reconnect and repair, connection history, redacted diagnostics, disconnect and low-battery alerts, phone and watch battery status, secure device removal and measured power improvements. Isolate grants, queues, sync IDs and caches by peer before adding watch switching. |
| Native redesign | Guided pairing, four phone tabs, dashboard, widgets, task-based Live Activities, watch controls, dedicated Tiles and complications. Use [UI and accessibility](ui-ux.md) for interaction details and failure states. |
| Health | Add manual sync, retry visibility, supported backfill, goals, trends, measured sleep, workout and route views. Verify Health Connect provider access on hardware. Check per-metric consent, active energy, distance attribution and overlapping workouts before presenting totals. |
| Notifications and calls | Add licensed full-color icons, grouping, favorites, quiet hours, timed mute and per-app haptics. Improve session search, quick reply customization, call screens and selected contact management. Keep swipes local, actions explicit and contacts transient. Caller matching requires a reliable source. |
| Camera and controls | Extend the visible iPhone camera session with countdown feedback, video, flash, zoom and an optional thumbnail. Preserve cancellation, duplicate suppression and save confirmation. Improve media controls and artwork where available. Evaluate Apple Shortcuts and App Intents. |
| Release preparation | Review third-party notices, accessibility, store SDK and permission rules, privacy and support pages, App Privacy, Data Safety and health declarations. Prepare signing for app and extension, signed AAB, CI versioning, release notes, store assets, reviewer demo and TestFlight/Play testing. Obtain authorization before uploading, tagging or publishing. |

## Decisions that need evidence

For each candidate, record the supported public API, device and regional requirements, permission flow, privacy impact, power cost, test evidence and a decision to ship or defer. Keep unavailable controls hidden or explain the limitation. Research completion counts as a decision, not feature delivery.

- **Data and utilities:** calendar, reminders, weather, file and photo exchange, optional location sharing, presentation controls and voice recording.
- **Platform integration:** live watch preview, watch call audio, direct messaging replies and standalone watch activation.
- **Health sources:** resting heart rate, HRV, SpO₂, ECG, blood pressure, body composition, skin temperature and stress. Show only supported source records. Do not infer sleep stages or fabricate sensor values.

## Ownership and review

The lead owns shared contracts, fixtures, project files, integration, acceptance and release boundaries. Use analyst for feasibility and explore for source discovery. Assign exclusive production paths under `wearos-app/app/src/main/` and `ios-app/AncsBridge/` to kotlin and swift. Tester owns synthetic coverage in `wearos-app/app/src/test/` and `ios-app/AncsBridgeTests/`. Docs maintains approved guides. Reviewer checks the integrated diff and new files against the acceptance criteria.

Run independent work concurrently after contracts are agreed. Limit active workers to four, including three writers; workers never delegate. Lead resolves review findings, validates both apps from the same revision and updates the [public handoff](../../HANDOFF.md) with evidence. Re-estimate the initial 44–79 developer-day core range after the device baseline; external reviews and uncertain integrations remain separate.
