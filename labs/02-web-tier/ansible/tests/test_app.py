"""Smoke tests for the Lab 2 web app. Standard library only.

Run from the repository root:
  python3 -I -m unittest discover -s labs/02-web-tier/ansible/tests -v

Each test starts app.py as a real process on a free port, the way systemd will,
then makes HTTP requests to it.
"""
import os
import socket
import subprocess
import sys
import threading
import time
import unittest
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

APP = os.path.join(os.path.dirname(__file__), "..", "roles", "webapp", "files", "app.py")


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


# A closed local port: the metadata lookup fails at once, as off EC2. Without this
# the app would ask the real 169.254.169.254, and some CI runners are EC2
# instances (Lab 6 found one answering), so results depended on the machine.
NO_IMDS = f"http://127.0.0.1:{free_port()}/latest"


class FakeImds:
    """Minimal IMDSv2: PUT /latest/api/token first, then GETs with that token."""
    TOKEN = "fake-token"
    DATA = {"/latest/meta-data/instance-id": "i-0fake1234abcd",
            "/latest/meta-data/placement/availability-zone": "us-east-2z"}

    def __init__(self):
        self.requests = []   # (method, path, token header) in order
        fake = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def _reply(self, code, body=""):
                self.send_response(code)
                self.end_headers()
                self.wfile.write(body.encode())

            def do_PUT(self):
                fake.requests.append(("PUT", self.path, None))
                if self.path == "/latest/api/token" and self.headers.get("X-aws-ec2-metadata-token-ttl-seconds"):
                    self._reply(200, fake.TOKEN)
                else:
                    self._reply(400)

            def do_GET(self):
                token = self.headers.get("X-aws-ec2-metadata-token")
                fake.requests.append(("GET", self.path, token))
                if token != fake.TOKEN:
                    self._reply(401)   # IMDSv2 refuses reads without a valid token
                elif self.path in fake.DATA:
                    self._reply(200, fake.DATA[self.path])
                else:
                    self._reply(404)

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.server.server_address[1]}/latest"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def close(self):
        self.server.shutdown()
        self.server.server_close()


class AppProcess:
    def __init__(self, **env):
        self.port = free_port()
        full_env = dict(os.environ, APP_PORT=str(self.port), APP_VERSION="test", APP_IMDS_URL=NO_IMDS)
        full_env.update(env)
        self.proc = subprocess.Popen([sys.executable, "-I", APP], env=full_env,
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        deadline = time.time() + 5
        while time.time() < deadline:
            try:
                socket.create_connection(("127.0.0.1", self.port), timeout=0.2).close()
                return
            except OSError:
                time.sleep(0.05)
        self.stop()
        raise RuntimeError("app did not start")

    def get(self, path):
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{self.port}{path}", timeout=5) as r:
                return r.status, r.headers, r.read().decode()
        except urllib.error.HTTPError as e:
            return e.code, e.headers, e.read().decode()

    def stop(self):
        self.proc.terminate()   # SIGTERM, like systemctl stop
        self.output, _ = self.proc.communicate(timeout=5)   # also closes the pipe
        return self.proc.returncode


class TestApp(unittest.TestCase):
    def test_health_ok(self):
        app = AppProcess()
        try:
            status, headers, body = app.get("/health")
            self.assertEqual(status, 200)
            self.assertEqual(body, "ok\n")
            self.assertEqual(headers["Cache-Control"], "no-store")
        finally:
            app.stop()

    def test_health_fault_switch(self):
        app = AppProcess(APP_HEALTH_FAULT="1")
        try:
            status, _, _ = app.get("/health")
            self.assertEqual(status, 500)
        finally:
            app.stop()

    def test_index_on_ec2_imdsv2(self):
        imds = FakeImds()
        app = AppProcess(APP_IMDS_URL=imds.url)
        try:
            status, _, body = app.get("/")
            self.assertEqual(status, 200)
            self.assertIn("i-0fake1234abcd", body)
            self.assertIn("us-east-2z", body)
            self.assertEqual(imds.requests[0][:2], ("PUT", "/latest/api/token"), "token first (IMDSv2)")
            gets = [r for r in imds.requests if r[0] == "GET"]
            self.assertEqual(len(gets), 2)
            self.assertTrue(all(t == FakeImds.TOKEN for _, _, t in gets), "every read sends the token")
        finally:
            app.stop()
            imds.close()

    def test_index_off_ec2(self):
        app = AppProcess()
        try:
            status, headers, body = app.get("/")
            self.assertEqual(status, 200)
            self.assertIn("not on EC2", body)
            self.assertIn("App version test", body)
            self.assertEqual(headers["Server"], "webapp")   # no Python version leaked
        finally:
            app.stop()

    def test_server_name_skips_imds(self):
        # Lab 3: the pod name is shown and the metadata service is never asked,
        # even when one answers (fake IMDS running and reachable).
        imds = FakeImds()
        app = AppProcess(APP_IMDS_URL=imds.url, APP_SERVER_NAME="web-7d9f<b>x")
        try:
            status, _, body = app.get("/")
            self.assertEqual(status, 200)
            self.assertIn("Served by <b>web-7d9f&lt;b&gt;x</b>", body, "name shown, HTML-escaped")
            self.assertNotIn("i-0fake1234abcd", body)
            self.assertEqual(imds.requests, [], "no metadata request at all")
        finally:
            app.stop()
            imds.close()

    def test_unknown_path_404(self):
        app = AppProcess()
        try:
            status, _, _ = app.get("/admin")
            self.assertEqual(status, 404)
        finally:
            app.stop()

    def test_clean_shutdown_on_sigterm(self):
        app = AppProcess()
        self.assertEqual(app.stop(), 0)
        self.assertIn('"event": "stop"', app.output)


if __name__ == "__main__":
    unittest.main()
