# WearBridge on Apple silicon

Work from feature/galaxy-health. Read HANDOFF.md before editing. Start with python3 scripts/check.py and run bash scripts/test-mac.sh on the M1. Fix actual compiler errors first. Preserve notification, call, reconnect and AMS paths when changing Bluetooth. The Kotlin and Swift codecs must agree on tag, length, byte order, units and timestamps. Change both test suites together. Use synthetic data. Never include personal identifiers, notification contents, health logs or signing secrets in commits or model prompts.

Report native builds, simulator tests and physical-device results separately. A successful Bluetooth write is not proof of a HealthKit save. Keep the project on stock Wear OS. Do not publish, install to devices or change signing accounts as part of routine test runs.
