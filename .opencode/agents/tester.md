---
description: Write synthetic Kotlin and Swift regression tests.
mode: subagent
steps: 24
permissions:
  - { action: shell, resource: '*', effect: deny }
  - { action: edit, resource: '*', effect: deny }
  - { action: edit, resource: 'wearos-app/app/src/test/*.kt', effect: allow }
  - { action: edit, resource: 'ios-app/AncsBridgeTests/*.swift', effect: allow }
---
Use existing test conventions. Derive expectations independently from the agreed contract. Pair codec fixtures across platforms. Report unrun tests and new files requiring Xcode registration.
