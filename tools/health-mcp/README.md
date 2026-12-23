# Optional WearBridge connector for Codex

The iPhone export works without this tool. Enabling the connector lets a client read **every day in one file**. Codex sends tool results to OpenAI. Any session with this server enabled may request that file. Only enable it when you intend to share those summaries. Keep it disabled during development and remove it after use.

1. On iPhone, open **Health → Export**. Choose 7, 14 or 30 days. Check-ins are off by default. Review the exact JSON, then use the share sheet to save it privately outside any repository. The file is readable by anyone with access to it.
2. Use Python 3.9+ on macOS or Linux. Test locally from the repository root with synthetic data:

   ```sh
   python3 -B -m unittest discover -s tools/health-mcp
   ```

3. To try the connector with the **synthetic fixture**, register it in a dedicated Codex configuration:

   ```sh
   codex mcp add wearbridge -- python3 -B "$PWD/tools/health-mcp/server.py" --file "$PWD/docs/health/fixtures/export-v1.json"
   ```

   For intentional analysis of a private export, replace only the final argument with its absolute local path. Keep approval prompts enabled. Never put an export or a private path into a project configuration or developer prompt.

4. Run `codex mcp remove wearbridge` when done. Remove any unwanted file copies separately.

The server reads its configured regular file only when `read_wearbridge_days` is called. It accepts no tool arguments. Each call checks the file again. A new file at that path will replace the previous input. The server has no network client, API key, write methods, file browser or health logging. It rejects symlinks at the final path component, files over 512 KiB, duplicate keys, unexpected fields and invalid values.

Version 1 includes local dates, optional activity totals, sleep periods by wake day, daily and overnight heart summaries, workout totals and optional numeric check-ins. `sleep.detected` means the night consists entirely of watch-detected sleep. Missing fields indicate missing measurements. No routes, raw samples, survey text, device identifiers or time zone names are included. Dates and measurements can still identify someone.
