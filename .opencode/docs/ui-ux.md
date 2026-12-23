# WearBridge v2.0 UI/UX proposal

Design targets for the [v2.0 milestone](wearbridge-v2-handoff.md). Compare with [current behavior](../../HANDOFF.md) and use the [validation checklist](validation.md) to verify the redesign.

## Principles

- Show state honestly: connected, stale, pending, saved, error, offline.
- Show a health save only for an exact saved ID. A BLE write, a battery acknowledgement or a higher saved ID cannot establish that a sample was saved. See the [health protocol](../../docs/health/health-ble-protocol.md).
- Ask for permissions in context, one metric at a time, with a clear reason and a working denial path.
- Keep stock Wear OS behaviour and the notification, call, reconnect and AMS paths intact.
- Use synthetic data in screenshots, previews and docs.

## iPhone (iOS 26+, SwiftUI)

### Pairing and permissions

- Guide discovery, pairing, notification sharing and a test action. Compare decimal trust codes before granting camera, ringing or contact access. Skip repeat setup for paired users and offer repair from Home.
- Permissions requested in context (first use of the feature), not in a bulk onboarding wall. Denied state explains what stops working and links to Settings.
- Health metrics have separate consent. A denied metric must not block later allowed metrics.

### Navigation

- Four stable tabs: Home, Health, Tools, Settings. Keep destinations visible when a permission or connection is missing.
- Home: selected watch, both batteries, charging and freshness, connection state, last confirmed sync and pending count. Offer Camera, Find Watch, Sync Now and connection repair.
- Health: per-metric cards with explicit "Saved to Health" versus "Pending" counts, last saved time, and the data source. Failed IDs show "Will retry" with the 14-day cutoff.
- Tools: Camera (requires an active, visible iPhone preview), Find Watch, notification controls and session-only contact selection. Show the reason a tool is unavailable.
- Settings: permissions, consent revocation, privacy, diagnostics export without personal content.

### Visual system

- Native SwiftUI controls. Use system Liquid Glass surfaces for tab bars, toolbars and sheets; do not stack custom glass on glass.
- SF Symbols for all icons, with labels for VoiceOver.
- Accents: system blue for primary actions and links; teal for health/saved data. Never use colour alone to show state; pair with text and symbols.
- Use Swift Charts for daily through yearly trends where records exist. Show goals, workouts, routes and sleep (measured stages when supplied, otherwise "Detected by watch") with source and date. Offer a text summary and accessible values. Keep HealthKit read access optional and avoid treating missing data as proof of denied permission.

### Widgets and Live Activities

- Home and Lock Screen widgets: battery, connection state, last update time and deep links to the relevant screen. Avoid sensitive information by default. A shortcut opens the controls without triggering capture or ringing.
- Live Activity: started only for an active task (sync in progress or a ringing/camera session), ends when the task ends. Refresh is task-limited; no background polling.

## Galaxy Watch4 (Wear OS 4+, round)

### Layout and input

- Jetpack Compose with Material 3 Expressive components on a black background. Allow proportional margins on small and large round screens.
- Touch targets at least 48dp. Primary actions in the lower third, reachable one-handed.
- Rotary input for scrolling lists and adjusting values such as zoom. Every rotary control also works by touch.
- Samsung One UI Watch: follow system gestures and back behaviour; do not override the system swipe-to-dismiss.

### Screens

- Camera: large central shutter, visible countdown and cancel, flip, flash, zoom and explicit recording state and stop. Show “Open WearBridge Camera on iPhone” when unavailable. Confirm capture only after a successful Photos save result. A timeout means the outcome is unknown.
- Find Phone: large start/stop control, auto-stop at 30 seconds.
- Device Status: connection, battery, last sync, pending count.
- Daily Activity: steps, distance, floors with "saved" versus "pending" labels and freshness time.
- Notifications: Allow/Silent/Block, body hiding, optional session history (50 alerts). Swipes stay local; ANCS actions are explicit buttons.

### Tiles and complications

- Give each Tile one task: Camera, Find Phone, Device Status, Daily Activity or a user-selected shortcut. Show active tasks and link back to them without restarting them.
- Offer battery, connection, camera, find and sync complications where supported. Mark cached data as stale when appropriate.

## States (both platforms)

| State | Show | Action |
|---|---|---|
| Connecting | progress, elapsed time | Cancel |
| Stale | last update time, grey/dim value | Refresh |
| Pending | count, "not yet saved" | Wait or retry |
| Saved | count, saved time | None |
| Error | plain reason, no raw codes | Retry, or open Settings |
| Offline | "iPhone not reachable", last known state | Check Bluetooth |
| Permission denied | what stops working | Open Settings |

Freshness thresholds and retry copy must match the sync timings in `HANDOFF.md` (retry sweeps 30 s to 15 min; PING every 180 s).

## Accessibility

- Touch targets: 44pt minimum on iPhone; 48dp minimum on Wear OS.
- Dynamic Type / font scaling and Reduce Motion respected.
- VoiceOver and TalkBack labels for every control, chart and status.
- Contrast meets WCAG AA for text on glass and on dark watch backgrounds.
- No information carried only by colour, sound or haptics.

## Privacy

- No notification content, health logs or contact details in widgets, Tiles, complications, Live Activities or diagnostics.
- Stop camera access when the preview closes or the app backgrounds. Ringing can continue until Stop, disconnect, revocation or timeout; background notification delivery depends on system settings.
- Selected contacts stay in memory for the session; nothing is written to disk by the UI.
- No reliable incoming number is available; do not show caller matching UI.

## v2.2 Health guidance

Planned behaviour; verify on hardware before relying on it.

- **Cards:** on iPhone open Today, Last night, Heart, Workouts or Coach. The watch hub covers local activity, detected sleep and heart rate. Use a chart selection and a text alternative. Missing days stay empty.
- **Sleep copy:** measured stages when the provider supplies them; otherwise "Detected by watch" with no stages. Never infer stages, wake times or scores from missing data. Keep the two as separate rows.
- **Coach eligibility:** at least 3 completed nights in the last 14 days. Show progress until eligible. The offline plan runs 4–8 weeks.
- **Consent reminders:** optional iOS local notifications with generic wording by default. Keep controls and deletion available in Coach when eligibility drops.
- **No built-in key:** neither the offline coach nor the read-only connector needs an API key. Warn before sharing that Codex sends results to OpenAI.
- **Daily JSON preview:** private. Share only on explicit tap. Summaries only; no raw samples or device identifiers.
- **Optional read-only connector:** off by default. See [tools/health-mcp/README.md](../../tools/health-mcp/README.md).
- **Tiles and complications:** Health surfaces show by default when connected. Hide from the watch hub; request an immediate refresh when visibility changes.
- **Developer probe (optional, separate build):** count-only, enabled with `-PwithHealthProbe` and `:probe:assembleDebug`. Start counts, stop after an overnight run, then remove the build.
- **HRV (developer-only):** gated by the local SDK. Acceptance: within 3 percentage points of a matched overnight baseline. **SpO₂:** deferred; no UI.

## v2.1 planned cleanup

Acceptance targets. See HANDOFF.md for current verification.

### iPhone Watches screen

- One Watches screen groups saved watches with local nicknames and last connection dates, separately from Bluetooth sightings. Use synthetic names in docs and screenshots.
- Two distinct removal actions, with different copy and confirmation:
  - **Remove saved watch (confirmed):** for a watch previously paired with the app. Clears local app lists, Tools grants and cached readings for that watch. Previously saved Health records stay deduplicated. Does not unpair at system level; system unpairing is a separate Bluetooth settings step.
  - **Forget discovered device (offline):** removes only the sighting. Its Bluetooth identity cannot establish which saved watch it belongs to. A new sighting can restore the row.
- Re-adding a removed watch requires fresh Tools consent. No automatic re-adding.
- Show "iPhone not reachable" or "Not connected" as text plus symbol, never colour alone.

### Watch local swipe undo

- Swipe-to-dismiss on the watch notification list is local only. Offer a short Undo affordance after a swipe. Undo restores the local row; it sends nothing to the iPhone.
- ANCS actions stay explicit buttons; swipes never trigger a phone action.
- Undo window ends on its own timer; no background polling.

### Bluetooth settings only

- On Wear OS open Bluetooth settings when available. On iPhone explain manual unpairing in Settings → Bluetooth. Label app permission links separately.
- Copy explains the exact step ("Turn Bluetooth on or remove the pairing in Bluetooth settings").

### Live Activities: task-only

- Foreground starts only: **Find Watch** and **receiving transfer** (assembling a workout, before HealthKit persistence).
- Start only when the task starts. End on completion, Stop, timeout, disconnect or revocation.
- Content shows task name, elapsed time and state only. No contact names, notification text, health values or coordinates.
- Not used for camera, sync summaries or general status.

### Siri, Shortcuts and Controls navigation

- Siri, Shortcuts and Control Center controls open Find Watch and Camera controls. Opening never starts capture, ringing or transfer on its own; the user confirms on the target screen.
- Decline-reply and other message shortcuts keep explicit confirmation in the Shortcut.
- Deep links have no device identifiers and follow the current selection.

### Tiles and complications

- Wear OS Tiles keep one task each. Tile opens the matching screen; it does not restart a running task.
- Removed or unpaired watch: Tile and complication show a neutral "Not set up" state, not cached values.

### Accessibility and permission checks (planned)

- Watches list: VoiceOver reads nickname, state, dates and the removal action name; Dynamic Type up to largest accessibility sizes without truncating actions.
- Confirmation dialogs name the action and consequence in text; reduced motion respected for Undo animation.
- Denied Bluetooth or notification permission shows what stops working and the Bluetooth settings link; Watches screen stays usable.
- Round Wear OS screens: Undo and Tile actions meet 48dp targets and remain reachable in the lower third.

## Primary references

- Apple: [Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass), [tabs](https://developer.apple.com/design/human-interface-guidelines/tab-bars), [onboarding](https://developer.apple.com/design/human-interface-guidelines/onboarding), [HealthKit](https://developer.apple.com/design/human-interface-guidelines/healthkit), [charts](https://developer.apple.com/design/human-interface-guidelines/charting-data), [widgets](https://developer.apple.com/design/human-interface-guidelines/widgets), [Live Activities](https://developer.apple.com/design/human-interface-guidelines/live-activities), [accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility).
- Google: [Wear OS design](https://developer.android.com/design/ui/wear/guides/get-started), [Tile principles](https://developer.android.com/design/ui/wear/guides/surfaces/tiles-principles), [app quality](https://developer.android.com/docs/quality-guidelines/wear-app-quality). Samsung: [One UI Watch](https://developer.samsung.com/one-ui-watch).
