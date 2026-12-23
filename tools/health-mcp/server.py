"""Read one explicitly configured WearBridge export over MCP stdio. No network or logging."""

import datetime as dt
import json
import math
import os
import re
import stat
import sys


VERSIONS = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")
MAX_BYTES = 512 * 1024
TOOL = {
    "name": "read_wearbridge_days",
    "description": "Read sensitive daily health summaries from the configured WearBridge export.",
    "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
    "annotations": {"readOnlyHint": True, "openWorldHint": False},
}


def require(condition):
    if not condition:
        raise ValueError("Invalid input")


def unique_object(pairs):
    obj = dict(pairs)
    require(len(obj) == len(pairs))
    return obj


def decode(data):
    require(len(data) <= MAX_BYTES)
    return json.loads(data.decode("utf-8"), object_pairs_hook=unique_object,
                      parse_constant=lambda _: require(False))


def fields(obj, required, optional=()):
    require(type(obj) is dict and set(required) <= obj.keys() <= set(required).union(optional))


def number(value, low=0, high=10**12, *, integer=False):
    require(type(value) is int or (not integer and type(value) is float))
    require(low <= value <= high and math.isfinite(value))


def local_time(value):
    require(type(value) is str and re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}", value))
    return dt.datetime.strptime(value, "%Y-%m-%dT%H:%M")


def validate(document):
    """Allow only fields produced by HealthExport. No raw samples or arbitrary text."""
    fields(document, {"version", "days"})
    number(document["version"], 1, 1, integer=True)
    days = document["days"]
    require(type(days) is list and 1 <= len(days) <= 30)
    previous = None
    for day in days:
        fields(day, {"date"}, {"steps", "flights", "meters", "sleep", "heart",
                               "overnightHeart", "workouts", "checkIn"})
        require(type(day["date"]) is str)
        date = dt.date.fromisoformat(day["date"])
        require(date.isoformat() == day["date"] and (previous is None or date > previous))
        previous = date
        for key in ("steps", "flights", "meters"):
            if key in day:
                number(day[key], integer=key != "meters")
        if "sleep" in day:
            sleep = day["sleep"]
            fields(sleep, {"startLocal", "endLocal", "asleepMinutes", "detected"})
            start, end = local_time(sleep["startLocal"]), local_time(sleep["endLocal"])
            require(start < end and end.date() == date and type(sleep["detected"]) is bool)
            number(sleep["asleepMinutes"], 180, 31 * 1440, integer=True)
        for key in ("heart", "overnightHeart"):
            if key in day:
                require(key != "overnightHeart" or "sleep" in day)
                heart = day[key]
                fields(heart, {"minimumBpm", "averageBpm", "maximumBpm", "count"})
                for field in ("minimumBpm", "averageBpm", "maximumBpm"):
                    number(heart[field], 1, 65535)
                require(heart["minimumBpm"] <= heart["averageBpm"] <= heart["maximumBpm"])
                number(heart["count"], 1, integer=True)
        if "workouts" in day:
            require(type(day["workouts"]) is list)
            for workout in day["workouts"]:
                fields(workout, {"minutes"}, {"activeKcal", "meters"})
                number(workout["minutes"], 0, 7 * 1440, integer=True)
                for key in ("activeKcal", "meters"):
                    if key in workout:
                        number(workout[key])
        if "checkIn" in day:
            check = day["checkIn"]
            limits = {"energy": (1, 5), "satisfaction": (1, 5), "habitsDone": (0, 3), "score": (0, 100)}
            fields(check, {"habitsDone"}, limits)
            for key, value in check.items():
                number(value, *limits[key], integer=True)
    return document


def read_export(path):
    # The client cannot choose a path. Bound the read even if the file grows.
    require(os.path.isabs(path))
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as stream:
        info = os.fstat(stream.fileno())
        require(stat.S_ISREG(info.st_mode) and info.st_size <= MAX_BYTES)
        return validate(decode(stream.read(MAX_BYTES + 1)))


def error(request_id, code, text):
    return {"jsonrpc": "2.0", "id": request_id, "error": {"code": code, "message": text}}


class Server:
    def __init__(self, path):
        self.path = path
        self.version = None
        self.ready = False

    def handle(self, message):
        if (not isinstance(message, dict) or message.get("jsonrpc") != "2.0"
                or type(message.get("method")) is not str):
            return error(None, -32600, "Invalid request")
        method = message["method"]
        if "id" not in message:
            if method == "notifications/initialized" and self.version:
                self.ready = True
            return None
        request_id = message["id"]
        if type(request_id) not in (str, int):
            return error(None, -32600, "Invalid request")
        params = message.get("params", {})
        if type(params) is not dict:
            return error(request_id, -32602, "Invalid parameters")
        if method == "initialize":
            preferred = params.get("protocolVersion")
            self.version = preferred if preferred in VERSIONS else VERSIONS[0]
            self.ready = False
            result = {"protocolVersion": self.version, "capabilities": {"tools": {}},
                      "serverInfo": {"name": "wearbridge-health", "version": "1.0.0"}}
        elif method == "ping":
            result = {}
        elif not self.ready:
            return error(request_id, -32002, "Initialize first")
        elif method == "tools/list":
            result = {"tools": [TOOL]}
        elif method == "tools/call":
            if (params.get("name") != TOOL["name"] or params.get("arguments", {}) != {}
                    or not params.keys() <= {"name", "arguments", "_meta"}):
                return error(request_id, -32602, "Unknown tool or unexpected arguments")
            try:
                text = json.dumps(read_export(self.path), allow_nan=False, separators=(",", ":"))
            except (ValueError, TypeError, OverflowError, OSError, RecursionError):
                result = {"isError": True, "content": [{"type": "text", "text": "Export unavailable or invalid."}]}
            else:
                result = {"content": [{"type": "text", "text": text}]}
        else:
            return error(request_id, -32601, "Method not found")
        return {"jsonrpc": "2.0", "id": request_id, "result": result}


def main():
    if len(sys.argv) != 3 or sys.argv[1] != "--file" or not os.path.isabs(sys.argv[2]):
        sys.exit("Usage: python3 server.py --file /absolute/path/to/export.json")
    server = Server(sys.argv[2])
    while True:
        line = sys.stdin.buffer.readline(MAX_BYTES + 1)
        if not line:
            return
        if len(line) > MAX_BYTES:
            while line and not line.endswith(b"\n"):
                line = sys.stdin.buffer.readline(MAX_BYTES + 1)
            reply = error(None, -32700, "Request too large")
        else:
            try:
                reply = server.handle(decode(line))
            except (ValueError, RecursionError):
                reply = error(None, -32700, "Parse error")
        if reply is not None:
            print(json.dumps(reply, allow_nan=False), flush=True)


if __name__ == "__main__":
    main()
