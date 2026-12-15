# /// script
# requires-python = ">=3.11"
# dependencies = ["requests"]
# ///
"""Transcribes the site's untranscribed audio on this computer's NVIDIA GPU (Linux).

  uv run scripts/transcribe/local.py

Works through the site in its priority order until stopped with Ctrl-C, and
carries on from there the next time. See README.md, "On your own GPU".
"""

import argparse
import collections
import getpass
import json
import os
import pathlib
import queue
import shutil
import signal
import subprocess
import sys
import threading
import time

import requests

from site_api import HERE, STATE, SiteApi, encode, log, read_token

WORKER = HERE / "worker.py"
LEDGER = STATE / "local-ledger.jsonl"
# The worker is killed on Ctrl-C and cannot clean up after itself.
AUDIO = STATE / "local-audio"
PAGE = 50
# Recordings downloaded ahead. A lesson takes about 250 MB of RAM per hour.
PREFETCH = 3
# Jobs given to the worker at once: enough to keep its downloads going, few
# enough that little goes stale if someone else transcribes them meanwhile.
IN_FLIGHT = 4 * PREFETCH
MAX_ATTEMPTS = 3
MAX_FAILURES_IN_A_ROW = 10


def settled(ledger):
    """The (type, id) pairs that an earlier run showed to be not worth another try.

    They stay in the site's pending list, so every run meets them again:
    recordings without speech, broken files, and whatever failed MAX_ATTEMPTS times.
    """
    skip, attempts = set(), collections.Counter()
    if ledger.exists():
        for line in ledger.read_text().splitlines():
            try:
                entry = json.loads(line)
            except json.JSONDecodeError:
                continue  # a line cut short by a power loss
            key = (entry["type"], entry["id"])
            if entry["status"] in ("empty", "rejected") or (entry["status"] == "error" and not entry.get("retry")):
                skip.add(key)
            elif entry["status"] == "error":
                attempts[key] += 1
    return skip | {key for key, n in attempts.items() if n >= MAX_ATTEMPTS}


def worker_command():
    """Installs the worker's pinned environment (first run only) and returns how to start it."""
    log("preparing the model (the first time downloads several GB)")
    uv = os.environ.get("UV", "uv")
    # This script's own environment, which uv would warn that it ignores.
    env = {key: value for key, value in os.environ.items() if key != "VIRTUAL_ENV"}
    subprocess.run([uv, "sync", "--quiet", "--locked", "--script", str(WORKER)], check=True, env=env)
    python = subprocess.check_output([uv, "python", "find", "--script", str(WORKER)], text=True, env=env).strip()
    # Not through `uv run`: killing that would leave the worker itself running.
    return [python, str(WORKER), "--prefetch", str(PREFETCH)]


class LocalRun:
    def __init__(self, args, api):
        self.args, self.api = args, api
        self.in_flight = {}  # job number -> record
        self.counts = collections.Counter()
        self.failures = 0
        self.unproven = []  # ledger lines of failures since the last success
        self.audio_seconds = 0.0
        self.stopping = False

    def records(self):
        if self.args.jobs:
            yield from self.args.jobs
            return
        skip = settled(LEDGER)
        params = {"order": "priority", "limit": PAGE}
        if self.args.type:
            params["type"] = self.args.type
        while True:
            page = self.page(params)
            if page is None:
                return
            yield from (r for r in page["pending"] if (r["type"], r["id"]) not in skip)
            if not page["next_cursor"]:
                return
            params["cursor"] = page["next_cursor"]

    def page(self, params):
        """A page of the pending list, or None if the site stays out of reach."""
        for wait in (5, 30, 120, None):
            try:
                return self.api.pending(**params)
            except requests.RequestException as e:
                refused = e.response is not None and e.response.status_code < 500
                if refused or wait is None or self.stopping:
                    log(f"no more recordings to fetch: {e}")
                    return None
                log(f"the site did not answer ({type(e).__name__}); trying again in {wait} s")
                for _ in range(wait):
                    if not self.stopping:
                        time.sleep(1)

    def start_worker(self):
        command = worker_command()
        if self.args.vram_gb:
            command += ["--vram-gb", str(self.args.vram_gb)]
        # Its own process group, so Ctrl-C reaches only this process, which
        # still uploads what the worker had finished.
        shutil.rmtree(AUDIO, ignore_errors=True)
        AUDIO.mkdir(parents=True)
        return subprocess.Popen(
            command, env={**os.environ, "TMPDIR": str(AUDIO)}, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            text=True, start_new_session=True,
        )

    def main(self):
        worker = self.start_worker()
        results = queue.Queue()

        def read():
            for line in worker.stdout:
                results.put(line)
            results.put(None)

        threading.Thread(target=read, daemon=True).start()

        def stop(*_):
            if self.stopping:
                sys.exit(130)
            self.stopping = True
            log("stopping; finished transcripts are still uploaded (Ctrl-C again to quit at once)")
            worker.kill()

        signal.signal(signal.SIGINT, stop)
        try:
            self.work(worker, results)
        finally:
            worker.kill()
            worker.wait()
            shutil.rmtree(AUDIO, ignore_errors=True)
            log(f"{dict(self.counts)}, {self.audio_seconds / 3600:.1f} h of audio. Run the same command to continue.")
        return 0 if self.stopping else worker.returncode

    def work(self, worker, results):
        records, number, feeding = self.records(), 0, True
        while True:
            while feeding and not self.stopping and len(self.in_flight) < IN_FLIGHT:
                record = next(records, None) if not self.args.limit or number < self.args.limit else None
                try:
                    if record is None:
                        feeding = False
                        worker.stdin.close()
                        break
                    number += 1
                    self.in_flight[number] = record
                    worker.stdin.write(json.dumps({"id": number, "url": encode(record["audio_url"])}) + "\n")
                    worker.stdin.flush()
                except OSError:  # the worker is gone; its last results are still read below
                    feeding = False
            line = results.get()
            if line is None:
                worker.wait()
                return
            try:
                result = json.loads(line)
            except json.JSONDecodeError:
                continue  # cut short when the worker was stopped
            self.handle(self.in_flight.pop(result["id"]), result)
            if self.failures >= MAX_FAILURES_IN_A_ROW and not self.stopping:
                raise SystemExit(f"{self.failures} recordings in a row could not be processed: check the connection and the GPU.")

    def handle(self, record, result):
        kind, record_id, status = record["type"], record["id"], result["status"]
        if self.args.dry_run:
            out = STATE / "dry" / f"{kind.lower()}-{record_id}.json"
            out.parent.mkdir(exist_ok=True)
            if status == "ok":
                result = {**result, "repaired": self.api.repaired(result["transcription"])}
            out.write_text(json.dumps({**result, "id": record_id}, ensure_ascii=False, indent=1))
        elif status == "ok":
            status = self.api.upload(kind, record_id, result["transcription"])
        # A broken file is expected now and then; only what should have worked counts.
        self.failures = self.failures + 1 if result.get("retry") or status == "upload_failed" else 0
        self.counts[status] += 1
        self.audio_seconds += result.get("duration") or 0
        minutes = f" ({result['duration'] / 60:.0f} min)" if result.get("duration") else ""
        log(f"{kind} {record_id}{minutes}: {status}{' — ' + result['error'] if 'error' in result else ''}")
        if not self.args.dry_run:
            entry = {"type": kind, "id": record_id, "status": status, "duration": result.get("duration"),
                     "at": time.strftime("%Y-%m-%dT%H:%M:%S")}
            entry.update({key: result[key] for key in ("error", "retry") if key in result})
            # A failure says something about the recording only once a later
            # one works; otherwise the network or the GPU may be at fault, and
            # it must not count against MAX_ATTEMPTS.
            self.unproven.append(json.dumps(entry, ensure_ascii=False) + "\n")
            if not result.get("retry"):
                with LEDGER.open("a") as ledger:
                    ledger.writelines(self.unproven)
                self.unproven.clear()


def retry_uploads(api):
    """Sends the transcripts whose upload failed in an earlier run."""
    for path in sorted(api.failed.glob("*.json")):
        kind, record_id = path.stem.split("-")
        status = api.post(kind, record_id, path.read_text())
        log(f"{kind} {record_id}, left from an earlier run: {status}")
        if status != "upload_failed":
            path.unlink()


def jobs(path):
    """Reads 'type id audio_url' lines."""
    records = []
    for line in pathlib.Path(path).read_text().splitlines():
        if line.strip():
            kind, record_id, url = line.split(maxsplit=2)
            records.append({"type": kind.capitalize(), "id": int(record_id), "audio_url": url})
    return records


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--limit", type=int, default=0, help="stop after this many recordings")
    parser.add_argument("--type", choices=["fatwa", "lecture", "lesson"], help="only this type (default: all, in the site's order)")
    parser.add_argument("--vram-gb", type=float, help="use at most this much GPU memory (default: 90%% of what is free)")
    parser.add_argument("--dry-run", action="store_true", help="save results under tmp/transcribe/dry/ instead of uploading")
    parser.add_argument("--jobs", type=jobs, metavar="FILE",
                        help="transcribe the 'type id audio_url' lines of this file; needs no API key with --dry-run")
    parser.add_argument("--server", default="https://durusalbadr.com")
    args = parser.parse_args()

    STATE.mkdir(parents=True, exist_ok=True)
    if args.jobs and args.dry_run:
        token = ""
    else:
        saved = STATE / "api-token"
        token = read_token() if saved.exists() else getpass.getpass("Your API key (asked once, kept in tmp/transcribe/api-token): ").strip()
        try:
            SiteApi(args.server, token, None).pending(limit=1)
        except requests.HTTPError as e:
            if e.response.status_code in (401, 403):
                sys.exit(f"The site refused this API key{f'; correct or delete {saved}' if saved.exists() else ''}.")
            raise
        if not saved.exists():
            saved.touch(mode=0o600)
            saved.write_text(token)
    api = SiteApi(args.server, token, STATE / "local-failed")
    if not args.dry_run:
        retry_uploads(api)
    sys.exit(LocalRun(args, api).main())


if __name__ == "__main__":
    main()
