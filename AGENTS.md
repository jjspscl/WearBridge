# WearBridge development

Use the fork's `main` as the integration baseline. Start new topic branches from updated `main`; respect the current working branch and preserve unrelated changes. Read `HANDOFF.md` before editing. Keep this public handoff sanitized and update it when verification changes.

For roadmap, design, acceptance or OpenCode setup tasks, use the [project planning index](.opencode/docs/README.md) and read only the relevant guide.

## Coordination

- Lead checks Git status and starts with `python3 scripts/check.py`. Fix compiler errors first.
- For independent development tasks, launch background subagents concurrently. Handle trivial changes directly. Plan mode uses read-only agents only.
- Lead owns architecture, shared contracts, project files, integration and acceptance. Agree on protocol and fixtures before parallel edits.
- Use analyst for diagnosis, explore for searches, kotlin and swift for production, tester for both suites, docs for documentation, reviewer for integrated review. Give reviewer a sanitized change summary and paths.
- Limit active workers to four, including at most three writers. Assign each an objective, exclusive files, constraints and acceptance criteria. Workers never delegate. Continue independent work until reports arrive. Reuse sessions for corrections; lead takes over after two failed attempts.
- Workers return status, changed paths, verification evidence and blockers in under 150 words where practical.
- Lead alone runs `bash scripts/test-mac.sh` on macOS, one build pipeline at a time. On other hosts, run the available stages from the README. Report offline checks, native builds, simulator tests and physical-device results separately. Identify skipped checks.

## Invariants

- Keep stock Wear OS. Preserve notification, call, reconnect and AMS paths.
- Kotlin and Swift codecs must agree on tags, lengths, byte order, units and timestamps. Change both test suites together. Bluetooth write success does not prove a HealthKit save.
- Use `docs/health/health-ble-protocol.md` for the shared wire contract. Validate both apps from the same revision. Only exact saved IDs and display-only battery IDs can be acknowledged; never infer a save from a higher ID.
- Use synthetic data. Never include personal identifiers, notification contents, health logs or signing secrets in commits or model prompts.
- No destructive Git operations. Do not publish, install to devices or change signing accounts during routine tests.
