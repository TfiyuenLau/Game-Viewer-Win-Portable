"""Offline integration tests: python tests/test_installer_download.py (pwsh + curl)."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "resolve-latest-uuyc.ps1"
VERSION = "4.51.0.7252"
PAYLOAD = b"not an executable: fixture for transport tests\n" * 2048


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        fixture = self.server
        if self.path == "/feed":
            fixture.feeds += 1
            version = "4.51.0.9999" if fixture.rollover and fixture.feeds > 1 else VERSION
            self.send_response(302)
            self.send_header("Location", f"{fixture.url}/UURemote_Setup_{version}_{fixture.feeds}.exe")
            self.end_headers()
            return
        fixture.paths.append(self.path)
        if fixture.http_error:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Length", str(len(PAYLOAD)))
        self.end_headers()
        if len(fixture.paths) <= fixture.truncations:
            self.wfile.write(PAYLOAD[:4096])
            self.close_connection = True
        else:
            self.wfile.write(PAYLOAD)


class InstallerDownload(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.dest = self.root / "测试 file.exe"
        self.dest.write_bytes(b"previous")
        self.outputs = self.root / "outputs"
        self.env = dict(os.environ, GITHUB_OUTPUT=str(self.outputs), NO_PROXY="127.0.0.1",
                        no_proxy="127.0.0.1", NO_COLOR="1", POWERSHELL_TELEMETRY_OPTOUT="1",
                        POWERSHELL_UPDATECHECK="Off", DOTNET_CLI_TELEMETRY_OPTOUT="1")
        if os.name != "nt":
            (self.root / "curl.exe").symlink_to(shutil.which("curl"))
            self.env["PATH"] = str(self.root) + os.pathsep + self.env["PATH"]
        srv = self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        srv.url = f"http://127.0.0.1:{srv.server_port}"
        srv.feeds = srv.truncations = 0
        srv.paths = []
        srv.rollover = srv.http_error = False
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        self.addCleanup(srv.server_close)
        self.addCleanup(srv.shutdown)

    def download(self, *extra, ok=True, verify=False):
        # Unsigned loopback fixtures are never executed. Only the signature
        # rejection test uses the verifier. Production CI always verifies.
        cmd = ["pwsh", "-NoProfile", "-NonInteractive", "-File", str(SCRIPT),
               "-FeedUrl", self.server.url + "/feed", "-DownloadTo", str(self.dest),
               "-GitHubOutput", *extra]
        if not verify:
            cmd.append("-SkipSignatureCheck")
        result = subprocess.run(cmd, env=self.env, capture_output=True, timeout=40)
        log = (result.stdout + result.stderr).decode("utf-8", "replace")
        self.assertEqual(result.returncode == 0, ok, log)
        self.assertFalse(list(self.root.glob("*.part.exe")), log)
        if not ok:
            self.assertEqual(self.dest.read_bytes(), b"previous")
            self.assertFalse(self.outputs.exists())
            return log
        self.assertEqual(self.dest.read_bytes(), PAYLOAD)
        obj = json.loads(result.stdout.decode("utf-8").splitlines()[-1])
        self.assertEqual(obj["installer_sha256"], hashlib.sha256(PAYLOAD).hexdigest().upper())
        self.assertEqual(obj["tag"], "v" + VERSION)
        self.assertIn("download_url=" + obj["download_url"], self.outputs.read_text())
        return obj

    def test_refresh_after_two_incomplete_responses(self):
        self.server.truncations = 2
        result = self.download("-ExpectedVersion", VERSION)
        self.assertEqual(self.server.feeds, 3)
        self.assertEqual(len(set(self.server.paths)), 3)
        self.assertEqual(result["filename"], f"UURemote_Setup_{VERSION}_3.exe")

    def test_manual_url_stays_pinned(self):
        self.server.truncations = 1
        url = self.server.url + f"/UURemote_Setup_{VERSION}_manual.exe"
        self.assertEqual(self.download("-OverrideUrl", url)["download_url"], url)
        self.assertEqual(self.server.feeds, 0)
        self.assertEqual(len(self.server.paths), 2)
        self.assertEqual(*self.server.paths)

    def test_exhaustion_preserves_previous_file(self):
        self.server.truncations = 10
        self.assertIn("exit code 18", self.download(ok=False))
        self.assertEqual(len(self.server.paths), 3)

    def test_http_404_not_retried(self):
        self.server.http_error = True
        self.assertIn("exit code 22", self.download(ok=False))
        self.assertEqual(len(self.server.paths), 1)

    def test_rollover_between_jobs(self):
        self.assertIn("version changed", self.download("-ExpectedVersion", "4.50.2.7007", ok=False))
        self.assertEqual(self.server.paths, [])

    def resolve(self):
        result = subprocess.run(
            ["pwsh", "-NoProfile", "-NonInteractive", "-File", str(SCRIPT),
             "-FeedUrl", self.server.url + "/feed"],
            env=self.env, capture_output=True, timeout=20, check=True)
        return json.loads(result.stdout.decode("utf-8").splitlines()[-1])

    def test_selected_url_does_not_resolve_again(self):
        selected = self.resolve()
        self.server.rollover = True
        result = self.download("-ResolvedUrl", selected["download_url"],
                               "-ExpectedVersion", selected["version"])
        self.assertEqual(self.server.feeds, 1)
        self.assertEqual(result["download_url"], selected["download_url"])

    def test_selected_url_refreshes_same_version(self):
        selected = self.resolve()
        self.server.truncations = 1
        self.download("-ResolvedUrl", selected["download_url"], "-ExpectedVersion", VERSION)
        self.assertEqual(self.server.feeds, 2)
        self.assertEqual(len(set(self.server.paths)), 2)

    def test_rollover_during_retry_keeps_selected_url(self):
        selected = self.resolve()
        self.server.rollover = True
        self.server.truncations = 1
        result = self.download("-ResolvedUrl", selected["download_url"], "-ExpectedVersion", VERSION)
        self.assertEqual(self.server.feeds, 2)
        self.assertEqual(len(self.server.paths), 2)
        self.assertEqual(*self.server.paths)
        self.assertEqual(result["download_url"], selected["download_url"])

    def test_rollover_with_persistent_truncation_fails_closed(self):
        selected = self.resolve()
        self.server.rollover = True
        self.server.truncations = 10
        self.assertIn("exit code 18", self.download(
            "-ResolvedUrl", selected["download_url"], "-ExpectedVersion", VERSION, ok=False))
        self.assertEqual(len(self.server.paths), 3)
        self.assertEqual(len(set(self.server.paths)), 1)

    def test_resolved_url_wrong_version_rejected(self):
        selected = self.resolve()
        self.assertIn("version changed", self.download(
            "-ResolvedUrl", selected["download_url"], "-ExpectedVersion", "4.53.0.8416", ok=False))
        self.assertEqual(self.server.paths, [])
        self.assertEqual(self.server.feeds, 1)

    def test_manual_and_resolved_url_mutually_exclusive(self):
        selected = self.resolve()
        self.assertIn("mutually exclusive", self.download(
            "-ResolvedUrl", selected["download_url"], "-OverrideUrl", selected["download_url"], ok=False))
        self.assertEqual(self.server.paths, [])

    @unittest.skipUnless(os.name == "nt", "Authenticode is Windows-only")
    def test_unsigned_payload_rejected(self):
        self.assertIn("Authenticode check", self.download(ok=False, verify=True))
        self.assertEqual(len(self.server.paths), 1)


if __name__ == "__main__":
    unittest.main(verbosity=2)
