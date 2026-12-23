import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

import server


HERE = Path(__file__).resolve().parent
FIXTURE = HERE.parents[1] / "docs/health/fixtures/export-v1.json"


def message(method, rpc_id=None, **params):
    request = {"jsonrpc": "2.0", "method": method, "params": params}
    if rpc_id is not None:
        request["id"] = rpc_id
    return request


INIT = message("initialize", 1, protocolVersion="2025-06-18")
READY = message("notifications/initialized")
READ = message("tools/call", 3, name="read_wearbridge_days", arguments={})


class ExportTests(unittest.TestCase):
    def test_stdio_and_shared_ios_fixture(self):
        requests = [INIT, READY, message("tools/list", 2), READ, message("ping", 4)]
        wire = "".join(json.dumps(item) + "\n" for item in requests)
        run = subprocess.run([sys.executable, "-B", HERE / "server.py", "--file", FIXTURE],
                             input=wire, text=True, capture_output=True, check=True, timeout=5)
        self.assertEqual(run.stderr, "")
        init, listing, response, ping = map(json.loads, run.stdout.splitlines())
        self.assertEqual(init["result"]["protocolVersion"], "2025-06-18")
        self.assertEqual(listing["result"]["tools"], [server.TOOL])
        self.assertTrue(server.TOOL["annotations"]["readOnlyHint"])
        self.assertEqual(json.loads(response["result"]["content"][0]["text"]), json.loads(FIXTURE.read_bytes()))
        self.assertEqual(ping["result"], {})

    def test_no_reads_without_explicit_initialized_tool_call(self):
        app = server.Server(FIXTURE)
        self.assertIn("error", app.handle(READ))
        app.handle(INIT)
        self.assertIn("error", app.handle(READ))
        app.handle(READY)
        self.assertIsNone(app.handle(message("tools/call", name=server.TOOL["name"])))
        for request in [message("resources/read", 2), message("tools/call", 2, name="write"),
                        message("tools/call", 2, name=server.TOOL["name"], arguments={"file": "other"})]:
            self.assertIn("error", app.handle(request))

    def test_reject_extra_fields_identifiers_text_and_bad_ranges(self):
        for path, value in [
            ("nonce", 42), ("name", "synthetic"), ("heart.samples", []), ("heart.count", True),
            ("heart.minimumBpm", 400), ("sleep.startLocal", "2026-05-01T23:00Z"),
            ("sleep.detected", 1), ("sleep.asleepMinutes", 0), ("date", "2026-02-31"),
            ("workouts", [{"minutes": 20, "route": []}]), ("steps", -1), ("meters", float("inf")),
            ("checkIn.notes", "synthetic"), ("checkIn.energy", 0), ("flights", 0.5),
        ]:
            with self.subTest(path=path), self.assertRaises(ValueError):
                document = json.loads(FIXTURE.read_bytes())
                row = document["days"][0]
                keys = path.split(".")
                for key in keys[:-1]:
                    row = row[key]
                row[keys[-1]] = value
                server.validate(document)

    def test_strict_envelope_and_bounds(self):
        row = {"date": "2026-05-01"}
        for bad in [dict(version=2, days=[row]), dict(version=1, days=[]), dict(version=1, days=[row] * 31),
                    dict(version=1, days=[row, row]), dict(version=1, days=[row], source="synthetic")]:
            with self.assertRaises(ValueError):
                server.validate(bad)
        for bad in (b'{"x":1,"x":2}', b'{"x":NaN}', b" " * (server.MAX_BYTES + 1)):
            with self.assertRaises(ValueError):
                server.decode(bad)

    def test_rejects_symlink_missing_oversize_and_malformed_without_disclosure(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "synthetic-private.json"
            app = server.Server(path)
            app.handle(INIT)
            app.handle(READY)
            for mode in ("missing", "link", "invalid", "oversize"):
                if mode == "link":
                    path.symlink_to(FIXTURE)
                if mode == "invalid":
                    path.unlink()
                    path.write_text("synthetic content")
                if mode == "oversize":
                    path.write_bytes(b" " * server.MAX_BYTES + FIXTURE.read_bytes())
                result = app.handle(READ)["result"]
                self.assertTrue(result["isError"])
                self.assertNotIn("synthetic", str(result))
                self.assertNotIn(folder, str(result))


if __name__ == "__main__":
    unittest.main()
