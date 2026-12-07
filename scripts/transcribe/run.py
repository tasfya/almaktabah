#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["requests"]
# ///
"""Feeds untranscribed records to the GPU pod and uploads what comes back.

Runs on the dev box, against the pod recorded by pod.sh. The API token stays
here: the pod only ever sees public audio URLs.

  scripts/transcribe/run.py --type fatwa --limit 100
  scripts/transcribe/run.py --type fatwa --hours 8

Progress survives a restart: the cursor (last id fully handled) and a ledger
of every outcome live in the main checkout's tmp/transcribe/.
"""

import argparse
import json
import pathlib
import subprocess
import sys
import threading
import time
import urllib.parse

import requests

HERE = pathlib.Path(__file__).resolve().parent
ROOT = pathlib.Path(subprocess.check_output(
    ["git", "-C", str(HERE), "rev-parse", "--path-format=absolute", "--git-common-dir"], text=True
).strip()).parent
STATE = ROOT / "tmp" / "transcribe"
# Keeps more jobs in flight than the worker's download window (16) holds, so
# the worker never waits on finished downloads for a line that is not coming.
LOW_WATER, PAGE = 100, 50


def log(message):
    print(f"[run {time.strftime('%H:%M:%S')}] {message}", flush=True)


def encode(url):
    # Blob keys hold Arabic names and spaces.
    parts = urllib.parse.urlsplit(url)
    return urllib.parse.urlunsplit(parts._replace(path=urllib.parse.quote(parts.path)))


class Run:
    def __init__(self, args):
        self.args = args
        self.kind = args.type.capitalize()
        self.api = requests.Session()
        self.api.headers["Authorization"] = "Bearer " + (STATE / "api-token").read_text().strip()
        self.cursor_file = STATE / f"cursor-{args.type}"
        self.cursor = int(self.cursor_file.read_text()) if self.cursor_file.exists() else 0
        self.ledger = (STATE / "ledger.jsonl").open("a")
        self.sent = []  # ids in the order sent; the cursor follows its done prefix
        self.done = set()
        self.lock = threading.Lock()
        self.stop = threading.Event()
        self.counts = {}
        self.audio_seconds = 0.0

    def pending(self, after_id, limit):
        r = self.api.get(f"{self.args.server}/api/transcriptions/pending",
                         params={"type": self.args.type, "after_id": after_id, "limit": limit}, timeout=60)
        r.raise_for_status()
        return r.json()["pending"]

    def feed(self, worker):
        last, remaining = self.cursor, self.args.limit
        deadline = time.time() + self.args.hours * 3600
        try:
            while remaining > 0 and not self.stop.is_set() and time.time() < deadline:
                with self.lock:
                    in_flight = len(self.sent) - len(self.done)
                if in_flight >= LOW_WATER:
                    time.sleep(1)
                    continue
                page = self.pending(last, min(PAGE, remaining))
                if not page:
                    log("nothing left to transcribe")
                    break
                for item in page:
                    with self.lock:
                        self.sent.append(item["id"])
                    worker.stdin.write(json.dumps({"id": item["id"], "url": encode(item["audio_url"])}) + "\n")
                worker.stdin.flush()
                last, remaining = page[-1]["id"], remaining - len(page)
        except Exception as e:  # noqa: BLE001 — stop feeding, let the worker drain
            log(f"feeding stopped: {type(e).__name__}: {e}")
        finally:
            worker.stdin.close()

    def upload(self, result):
        payload = {"transcription_json": json.dumps(result["transcription"], ensure_ascii=False)}
        url = f"{self.args.server}/api/transcriptions/{self.args.type}/{result['id']}/upload"
        for attempt in range(3):
            try:
                r = self.api.post(url, data=payload, timeout=60)
                if r.status_code == 409:
                    return "exists"
                r.raise_for_status()
                return "uploaded"
            except requests.RequestException as e:
                log(f"upload {result['id']} failed ({e}), attempt {attempt + 1}")
                time.sleep(5 * (attempt + 1))
        failed = STATE / "failed"
        failed.mkdir(exist_ok=True)
        (failed / f"{self.args.type}-{result['id']}.json").write_text(payload["transcription_json"])
        return "upload_failed"

    def handle(self, result):
        status = self.upload(result) if result["status"] == "ok" else result["status"]
        self.audio_seconds += result.get("duration") or 0
        self.counts[status] = self.counts.get(status, 0) + 1
        entry = {"type": self.kind, "id": result["id"], "status": status, "duration": result.get("duration"),
                 "at": time.strftime("%FT%T")}
        for key in ("error", "peak"):
            if key in result:
                entry[key] = result[key]
        self.ledger.write(json.dumps(entry, ensure_ascii=False) + "\n")
        self.ledger.flush()
        with self.lock:
            self.done.add(result["id"])
            while self.sent and self.sent[0] in self.done:
                self.cursor = self.sent.pop(0)
                self.done.discard(self.cursor)
        self.cursor_file.write_text(str(self.cursor))

    def main(self):
        pod = json.loads((STATE / "pod.json").read_text())
        log(f"pod {pod['id']} ({pod['gpu']}), {self.args.type} from id {self.cursor}, "
            f"limit {self.args.limit}, {self.args.hours} h")
        worker = subprocess.Popen(
            ["ssh", "-i", str(pathlib.Path(self.args.ssh_key).expanduser()), "-p", pod["port"],
             "-o", "ServerAliveInterval=30", "-o", "StrictHostKeyChecking=accept-new", f"root@{pod['host']}",
             "set -a; . /root/worker.env; exec /root/v/bin/python /root/worker.py"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1,
        )
        threading.Thread(target=self.feed, args=(worker,), daemon=True).start()
        started = time.time()
        try:
            for line in worker.stdout:
                self.handle(json.loads(line))
                total = sum(self.counts.values())
                if total % 25 == 0:
                    self.report(started)
        except KeyboardInterrupt:
            self.stop.set()
        worker.wait()
        self.report(started)
        with self.lock:
            unfinished = len(self.sent)
        if unfinished:
            log(f"{unfinished} sent records got no result; the cursor stays before them")
        return 0 if worker.returncode == 0 else 1

    def report(self, started):
        elapsed = time.time() - started
        speed = self.audio_seconds / elapsed if elapsed else 0
        log(f"{self.counts} — {self.audio_seconds / 3600:.2f} h audio in {elapsed / 60:.1f} min "
            f"({speed:.0f}x realtime), cursor {self.cursor}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--type", default="fatwa", choices=["fatwa", "lecture", "lesson"])
    parser.add_argument("--limit", type=int, default=100, help="records to send this run")
    parser.add_argument("--hours", type=float, default=12, help="stop sending after this long")
    parser.add_argument("--server", default="https://durusalbadr.com")
    parser.add_argument("--ssh-key", default="~/.ssh/id_ed25519")
    sys.exit(Run(parser.parse_args()).main())


if __name__ == "__main__":
    main()
