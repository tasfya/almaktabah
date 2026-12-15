"""local.py against a fake site and a fake worker: uv run --no-project --with requests python -m unittest test_local"""

import argparse
import json
import os
import pathlib
import signal
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest import mock
from urllib.parse import parse_qs, urlparse

import local
import site_api

# Answers each job after what its URL says: ok, empty, broken, offline or hang.
FAKE_WORKER = """
import json, sys, time
for line in sys.stdin:
    job = json.loads(line)
    what = job["url"].rsplit("/", 1)[1]
    if what == "hang":
        time.sleep(60)
    print(json.dumps({"id": job["id"], **{
        "ok": {"status": "ok", "duration": 60, "transcription": {"text": "الى", "segments": [{"start": 0, "end": 1, "text": "الى"}]}},
        "empty": {"status": "empty", "duration": 60},
        "broken": {"status": "error", "error": "ffmpeg"},
        "offline": {"status": "error", "error": "timeout", "retry": True},
    }[what]}), flush=True)
"""


class Site(BaseHTTPRequestHandler):
    def do_GET(self):
        query = parse_qs(urlparse(self.path).query)
        start = int(query.get("cursor", ["0"])[0])
        left = [r for r in self.server.records if r["id"] > start and r["id"] not in self.server.uploads]
        page = left[:2]
        self.answer(200, {"pending": page, "next_cursor": str(page[-1]["id"]) if len(left) > 2 else None})

    def do_POST(self):
        body = parse_qs(self.rfile.read(int(self.headers["Content-Length"])).decode())
        record_id = int(self.path.split("/")[4])
        self.server.bodies.append(body)
        if record_id in self.server.taken:
            return self.answer(409, {})
        self.server.uploads[record_id] = json.loads(body["transcription_json"][0])
        self.answer(200, {})

    def answer(self, code, body):
        self.send_response(code)
        self.end_headers()
        self.wfile.write(json.dumps(body).encode())

    def log_message(self, *_):
        pass


class LocalTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.state = pathlib.Path(folder.name)
        self.site = ThreadingHTTPServer(("127.0.0.1", 0), Site)
        self.site.uploads, self.site.taken, self.site.bodies = {}, set(), []
        threading.Thread(target=self.site.serve_forever, daemon=True).start()
        self.addCleanup(self.site.server_close)
        self.addCleanup(self.site.shutdown)
        for patch in (mock.patch.object(local, "worker_command", lambda: [sys.executable, "-c", FAKE_WORKER]),
                      mock.patch.object(local, "LEDGER", self.state / "ledger.jsonl"),
                      mock.patch.object(local, "AUDIO", self.state / "audio"),
                      mock.patch.object(site_api.time, "sleep", lambda _: None)):
            patch.start()
            self.addCleanup(patch.stop)
        self.addCleanup(signal.signal, signal.SIGINT, signal.getsignal(signal.SIGINT))

    def run_with(self, *kinds, **options):
        self.site.records = [{"id": i, "type": "Lecture", "audio_url": f"https://x/{kind}"} for i, kind in enumerate(kinds, 1)]
        args = argparse.Namespace(**{"limit": 0, "type": None, "vram_gb": None, "dry_run": False, "jobs": None, **options})
        self.api = site_api.SiteApi(f"http://127.0.0.1:{self.site.server_port}", "t", self.state / "failed")
        run = local.LocalRun(args, self.api)
        return run, run.main()

    def test_uploads_every_page_repaired_and_never_replaces(self):
        run, code = self.run_with("ok", "ok", "ok", "ok", "ok")
        self.assertEqual(code, 0)
        self.assertEqual(sorted(self.site.uploads), [1, 2, 3, 4, 5])
        self.assertEqual(self.site.uploads[1]["text"], "إلى")
        self.assertFalse(any("replace" in body for body in self.site.bodies))

    def test_a_record_someone_else_transcribed_counts_as_exists(self):
        self.site.taken = {1}
        run, code = self.run_with("ok", "ok")
        self.assertEqual((code, dict(run.counts)), (0, {"exists": 1, "uploaded": 1}))

    def test_next_run_skips_empty_and_broken_files_but_retries_network_failures(self):
        self.run_with("empty", "broken", "offline")
        run, _ = self.run_with("empty", "broken", "ok")
        self.assertEqual(dict(run.counts), {"uploaded": 1})

    def test_gives_up_on_a_record_after_three_runs_where_others_worked(self):
        for _ in range(3):
            self.run_with("offline", "ok")
            self.site.uploads.clear()
        run, _ = self.run_with("offline", "ok")
        self.assertEqual(dict(run.counts), {"uploaded": 1})

    def test_an_outage_never_counts_against_the_recordings(self):
        for _ in range(4):
            self.run_with("offline")
        run, _ = self.run_with("ok")
        self.assertEqual(dict(run.counts), {"uploaded": 1})

    def test_a_worker_that_crashes_ends_the_run_with_its_code(self):
        with mock.patch.object(local, "worker_command", lambda: [sys.executable, "-c", "raise SystemExit(3)"]):
            self.assertEqual(self.run_with("ok")[1], 3)

    def test_stops_when_everything_fails(self):
        with self.assertRaises(SystemExit):
            self.run_with(*["offline"] * 15)

    def test_limit(self):
        run, _ = self.run_with("ok", "ok", "ok", limit=2)
        self.assertEqual(sorted(self.site.uploads), [1, 2])

    def test_ctrl_c_keeps_finished_work_and_the_next_run_resumes(self):
        threading.Timer(2, os.kill, (os.getpid(), signal.SIGINT)).start()
        started = time.time()
        run, code = self.run_with("ok", "ok", "hang", "ok")
        self.assertEqual((code, sorted(self.site.uploads)), (0, [1, 2]))
        self.assertLess(time.time() - started, 10)
        self.assertFalse((self.state / "audio").exists())
        self.run_with("ok", "ok", "ok", "ok")
        self.assertEqual(sorted(self.site.uploads), [1, 2, 3, 4])

    def test_failed_uploads_are_sent_again_by_the_next_run(self):
        with mock.patch.object(site_api.requests.Session, "post", side_effect=site_api.requests.ConnectionError):
            run, _ = self.run_with("ok")
        self.assertEqual(dict(run.counts), {"upload_failed": 1})
        local.retry_uploads(self.api)
        self.assertEqual(self.site.uploads[1]["text"], "إلى")
        self.assertEqual(list((self.state / "failed").iterdir()), [])


if __name__ == "__main__":
    unittest.main()
