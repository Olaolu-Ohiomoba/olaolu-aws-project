#!/usr/bin/env python3
"""Lab 3 leaking job: holds more memory in steps, on purpose, for the OOMKilled drill.

Every LEAK_INTERVAL_S seconds it keeps another LEAK_STEP_MB of memory (pages are
written, so the memory is really used, not just reserved) and prints one JSON line.
With LEAK_MAX_MB > 0 it stops there and exits 0 (used by the tests); with 0 it grows
until Kubernetes kills it at the container memory limit (exit 137, OOMKilled).

Configuration (environment variables):
  LEAK_STEP_MB     memory added per step (default 10)
  LEAK_INTERVAL_S  seconds between steps (default 1)
  LEAK_MAX_MB      stop after this much (default 0 = never stop)
"""
import json
import os
import sys
import time

PAGE = 4096


def main():
    step_mb = int(os.environ.get("LEAK_STEP_MB", "10"))
    interval = float(os.environ.get("LEAK_INTERVAL_S", "1"))
    max_mb = int(os.environ.get("LEAK_MAX_MB", "0"))
    if step_mb <= 0 or interval < 0 or max_mb < 0:
        print("LEAK_STEP_MB must be > 0, LEAK_INTERVAL_S and LEAK_MAX_MB >= 0", file=sys.stderr)
        return 2
    held = []
    while max_mb == 0 or len(held) * step_mb < max_mb:
        block = bytearray(step_mb * 1024 * 1024)
        for i in range(0, len(block), PAGE):   # touch every page so it counts as used
            block[i] = 1
        held.append(block)
        print(json.dumps({"event": "leak", "held_mb": len(held) * step_mb}), flush=True)
        time.sleep(interval)
    print(json.dumps({"event": "stop", "held_mb": len(held) * step_mb}), flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
