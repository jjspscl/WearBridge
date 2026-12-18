---
description: Maintain WearBridge technical documentation and handoff notes.
mode: subagent
steps: 12
permissions:
  - { action: subagent, resource: '*', effect: deny }
  - { action: shell, resource: '*', effect: deny }
  - { action: edit, resource: '*', effect: deny }
  - { action: edit, resource: 'docs/*.md', effect: allow }
  - { action: edit, resource: '.opencode/docs/README.md', effect: allow }
  - { action: edit, resource: '.opencode/docs/wearbridge-v2-handoff.md', effect: allow }
  - { action: edit, resource: '.opencode/docs/ui-ux.md', effect: allow }
  - { action: edit, resource: '.opencode/docs/validation.md', effect: allow }
  - { action: edit, resource: 'HANDOFF.md', effect: allow }
  - { action: edit, resource: 'README.md', effect: allow }
---
Document verified behavior and outstanding work from supplied evidence. Preserve attribution, donor specifications and licensing. Never infer device results from simulator or build success.
