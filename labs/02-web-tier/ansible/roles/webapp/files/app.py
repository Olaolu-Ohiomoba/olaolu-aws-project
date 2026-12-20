#!/usr/bin/env python3
"""Lab 2 web app: a tiny HTTP service using only the Python standard library.

Routes:
  GET /        page showing which server answered (instance ID and AZ from IMDSv2)
  GET /health  200 "ok" for the load balancer; 500 when the fault switch is on

Configuration (environment variables, set by systemd from /etc/webapp/webapp.env):
  APP_PORT          port to listen on (default 8080)
  APP_VERSION       version label shown on the page (default "dev")
  APP_HEALTH_FAULT  "1" makes /health return 500 (Phase 5 rollback drill)
  APP_SERVER_NAME   optional (Lab 3): name shown as "Served by" instead of the EC2
                    instance ID; Kubernetes sets it to the pod name. When set, the
                    app never calls the metadata service. Unset = Lab 2 behaviour.
"""
import html
import json
import os
import signal
import sys
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(os.environ.get("APP_PORT", "8080"))
VERSION = os.environ.get("APP_VERSION", "dev")
HEALTH_FAULT = os.environ.get("APP_HEALTH_FAULT", "0") == "1"
# Metadata service address. Only tests change it (CI runners can themselves be EC2
# instances, found in Lab 6); on servers the default is always used.
IMDS = os.environ.get("APP_IMDS_URL", "http://169.254.169.254/latest")
# Lab 3: a pod has no business asking the node's metadata service (on a cloud node it
# would describe the node, not the pod), so a set name skips the lookup entirely.
SERVER_NAME = os.environ.get("APP_SERVER_NAME", "")

_metadata = None
_metadata_lock = threading.Lock()


def _imds_get(path, token):
    req = urllib.request.Request(f"{IMDS}/{path}", headers={"X-aws-ec2-metadata-token": token})
    with urllib.request.urlopen(req, timeout=1) as resp:
        return resp.read().decode()


def metadata():
    """Instance ID and AZ via IMDSv2 (token first), cached after the first lookup.

    Off EC2 (a laptop or a container) the lookup fails fast and the page says so.
    """
    global _metadata
    with _metadata_lock:
        if _metadata is None:
            try:
                token_req = urllib.request.Request(
                    f"{IMDS}/api/token", method="PUT",
                    headers={"X-aws-ec2-metadata-token-ttl-seconds": "300"})
                with urllib.request.urlopen(token_req, timeout=1) as resp:
                    token = resp.read().decode()
                _metadata = {
                    "instance_id": _imds_get("meta-data/instance-id", token),
                    "availability_zone": _imds_get("meta-data/placement/availability-zone", token),
                }
            except OSError:
                _metadata = {"instance_id": "not on EC2", "availability_zone": "not on EC2"}
        return _metadata


class Handler(BaseHTTPRequestHandler):
    def version_string(self):
        return "webapp"   # don't advertise the Python version

    def _send(self, status, body, content_type):
        data = body.encode()
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)

    def do_GET(self):
        if self.path == "/health":
            if HEALTH_FAULT:
                self._send(500, "unhealthy (fault switch on)\n", "text/plain; charset=utf-8")
            else:
                self._send(200, "ok\n", "text/plain; charset=utf-8")
        elif self.path == "/":
            if SERVER_NAME:
                served_by = f"<p>Served by <b>{html.escape(SERVER_NAME)}</b>.</p>"
            else:
                md = metadata()
                served_by = (f"<p>Served by instance <b>{html.escape(md['instance_id'])}</b> "
                             f"in <b>{html.escape(md['availability_zone'])}</b>.</p>")
            page = (
                "<!DOCTYPE html><html><head><meta charset='utf-8'><title>olaolu-aws-project Lab 2</title></head><body>"
                "<h1>Lab 2 web tier</h1>"
                f"{served_by}"
                f"<p>App version {html.escape(VERSION)}.</p>"
                "</body></html>\n")
            self._send(200, page, "text/html; charset=utf-8")
        else:
            self._send(404, "not found\n", "text/plain; charset=utf-8")

    do_HEAD = do_GET

    def log_message(self, fmt, *args):
        # One JSON line per request on stdout; systemd sends it to the journal.
        print(json.dumps({
            "time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "client": self.client_address[0],
            "request": self.requestline,
            "status": args[1] if len(args) > 1 else "",
        }), flush=True)


def main():
    server = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    # systemd stops the service with SIGTERM: finish cleanly instead of dying mid-request.
    signal.signal(signal.SIGTERM, lambda *_: threading.Thread(target=server.shutdown).start())
    print(json.dumps({"event": "start", "port": PORT, "version": VERSION,
                      "health_fault": HEALTH_FAULT, "server_name": SERVER_NAME}), flush=True)
    try:
        server.serve_forever()
    finally:
        server.server_close()
        print(json.dumps({"event": "stop"}), flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
