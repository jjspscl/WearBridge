# WearBridge project planning

Start with [AGENTS.md](../../AGENTS.md) and [HANDOFF.md](../../HANDOFF.md). The first defines how to work in the repository. The second records verified behavior, provenance and remaining hardware checks. Read these planning guides as needed:

| Question | Guide |
| --- | --- |
| What comes next, and who owns each change? | [v2.0 handoff](wearbridge-v2-handoff.md) |
| How should the phone and watch behave? | [UI and accessibility](ui-ux.md) |
| What evidence is needed for acceptance? | [Validation checklist](validation.md) |
| What bytes can the apps exchange? | [Health B5/B6](../../docs/health/health-ble-protocol.md) · [Companion tools B7](../../docs/companion-protocol.md) |

## OpenCode setup

Open the repository root. Project [agents](../agents/), [commands](../commands/) and [skills](../skills/) are shared through Git. This docs directory is an on-demand reference. Keep broad instructions in the root guide and platform-specific rules in [iOS](../../ios-app/AGENTS.md) and [Wear OS](../../wearos-app/AGENTS.md).

Local model preferences, agent overrides and permission rules live in `.opencode/opencode.jsonc`. This file is ignored and must be configured locally on a fresh checkout. If migrating an existing root `opencode.jsonc`, check the destination first, reconcile any differences and keep only one active file. OpenCode merges both locations, with the hidden project config taking precedence. Never commit provider credentials, signing information or machine-specific paths.

After changing settings, use `/reload` if needed. Verify the project location when checking discovery: a server's default location can show different definitions. Check the six repository roles (analyst, docs, kotlin, reviewer, swift, tester), the commands below and the `ble-protocol`, `healthkit` and `native-validation` skills.

The [docs agent](../agents/docs.md) can edit this index, the three planning guides above, the root `README.md` and `HANDOFF.md`, and Markdown throughout the public `docs/` tree, including subdirectories. Adding another planning file requires an explicit permission rule. The docs agent cannot run shell commands or delegate work.

| Command | Use |
| --- | --- |
| `/diagnose <issue>` | Plan agent coordinates read-only exploration and analysis. |
| `/swarm <task>` | Build agent assigns independent work, integrates changes and requests review. |
| `/verify` | Lead runs offline and available native checks with the native-validation skill. |
| `/handoff` | Refresh root `HANDOFF.md` from sanitized evidence. Maintain future plans here separately. |

OpenCode V2: [config locations](https://opencode.ai/docs/config#locations) · [instructions](https://opencode.ai/docs/instructions) · [agents](https://opencode.ai/docs/agents) · [commands](https://opencode.ai/docs/commands) · [skills](https://opencode.ai/docs/skills).
