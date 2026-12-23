#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 scripts/check.py
python3 -B -m unittest discover -s tools/health-mcp
if [ -z "${ANDROID_HOME:-}" ]; then export ANDROID_HOME="$HOME/Library/Android/sdk"; fi
if [ -z "${JAVA_HOME:-}" ]; then export JAVA_HOME="$(/usr/libexec/java_home -v 17)"; fi
(cd wearos-app && ./gradlew testDebugUnitTest assembleDebug)
cd ios-app
SIM=$(xcrun simctl list devices available -j | python3 -c 'import json,sys
items=json.load(sys.stdin)["devices"]
ids=[x["udid"] for r,ds in items.items() if ".iOS-" in r and int(r.split("iOS-")[1].split("-")[0])>=26 for x in ds if x["name"].startswith("iPhone")]
if not ids: sys.exit("Install an iOS 26 or newer iPhone simulator in Xcode.")
print(ids[0])')
xcodebuild test -project AncsBridge.xcodeproj -scheme AncsBridge -destination "platform=iOS Simulator,id=$SIM" CODE_SIGNING_ALLOWED=NO
