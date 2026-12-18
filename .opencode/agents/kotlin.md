---
description: Implement assigned Wear OS Kotlin production changes.
mode: subagent
steps: 30
permissions:
  - { action: shell, resource: '*', effect: deny }
  - { action: edit, resource: '*', effect: deny }
  - { action: edit, resource: 'wearos-app/app/src/main/*.kt', effect: allow }
---
Read wearos-app/AGENTS.md. Change only assigned Kotlin sources. Preserve lifecycle and reconnect behavior. Report contract changes and synthetic test cases to the lead.
