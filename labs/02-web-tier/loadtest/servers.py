"""Count which server (instance ID and AZ) answered, per 10-second window, from a k6 JSON output file.

Usage: python3 -I servers.py run.json
Shows traffic moving between servers during a drill (a server terminated, an AZ removed).
"""
import json
import sys
from collections import Counter, defaultdict
from datetime import datetime, timezone

windows = defaultdict(Counter)
failed = Counter()
for line in open(sys.argv[1], encoding="utf-8"):
    point = json.loads(line)
    if point.get("type") != "Point":
        continue
    data = point["data"]
    # k6 writes local time with an offset; convert to UTC for comparing with AWS times
    t = datetime.fromisoformat(data["time"]).astimezone(timezone.utc)
    window = t.strftime("%H:%M:") + str(t.second // 10) + "0"   # HH:MM:S0, UTC
    if point["metric"] == "served_by":
        windows[window][data["tags"].get("server", "?")] += int(data["value"])
    elif point["metric"] == "http_req_failed" and data["value"]:
        failed[window] += 1

servers = sorted({s for c in windows.values() for s in c})
print("window(UTC) | failed | " + " | ".join(servers))
for window in sorted(set(windows) | set(failed)):
    print(f"{window}   | {failed[window]:6d} | " + " | ".join(f"{windows[window][s]:5d}" for s in servers))
