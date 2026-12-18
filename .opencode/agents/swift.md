---
description: Implement assigned iOS Swift production changes.
mode: subagent
steps: 30
permissions:
  - { action: shell, resource: '*', effect: deny }
  - { action: edit, resource: '*', effect: deny }
  - { action: edit, resource: 'ios-app/AncsBridge/*.swift', effect: allow }
---
Read ios-app/AGENTS.md. Change only assigned Swift sources. Preserve existing Bluetooth behavior. Report any required target membership changes and synthetic test cases to the lead.
