---
name: Native validation
description: Use when running the WearBridge macOS build and test pipeline.
---
Lead only: check branch and status, run `python3 scripts/check.py`, then `bash scripts/test-mac.sh`. Inspect scripts/test-mac.sh for exact commands. Run one pipeline at a time. If the script stops early, run the independent remaining stage when available. Keep simulator signing disabled.

Use JDK 17 and Android SDK platform 36 for the watch. The iOS stage needs full Xcode and an iOS 26+ iPhone simulator. Run available stages independently when a host lacks either toolchain.

Summarize static checks, JVM tests, APK assembly, iOS compilation and XCTest separately. Distinguish cached tasks, failures and missing prerequisites. Report hardware checks as unrun unless explicitly verified. Omit device identifiers and private logs.
