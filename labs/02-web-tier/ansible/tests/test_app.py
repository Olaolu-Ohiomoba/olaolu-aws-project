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
import time
import unittest
import urllib.error
import urllib.request

APP = os.path.join(os.path.dirname(__file__), "..", "roles", "webapp", "files", "app.py")


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class AppProcess:
    def __init__(self, **env):
        self.port = free_port()
        full_env = dict(os.environ, APP_PORT=str(self.port), APP_VERSION="test", **env)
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
