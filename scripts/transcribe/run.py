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
import os
import pathlib
import subprocess
import sys
import threading
import time
import urllib.parse

import requests

import arabic_fix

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
    # Blob keys hold Arabic names, spaces and sometimes "?" or "#" (a question
    # as the file name): everything after the host is the key, never a query.
    # The pending API sends it escaped; unquoting first also accepts a raw key.
    scheme, rest = url.split("://", 1)
    host, _, key = rest.partition("/")
    return f"{scheme}://{host}/{urllib.parse.quote(urllib.parse.unquote(key))}"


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
        self.fixes = arabic_fix.load()
        self.postprocess = {"name": "arabic_fix", "version": arabic_fix.version()}

    def pending(self, after_id, limit):
        r = self.api.get(f"{self.args.server}/api/transcriptions/pending",
                         params={"type": self.args.type, "after_id": after_id, "limit": limit}, timeout=60)
        r.raise_for_status()
        return r.json()["pending"]

    def items(self):
        """Pages of records: from the cursor, the ids listed in --ids, or the --replace list."""
        if self.args.replace:
            records = self.args.replace_records[: self.args.limit or None]
            for start in range(0, len(records), PAGE):
                yield records[start:start + PAGE]
            return
        if not self.args.ids:
            last, remaining = self.cursor, self.args.limit or float("inf")
            while remaining > 0:
                page = self.pending(last, int(min(PAGE, remaining)))
                if not page:
                    return
                yield page
                last, remaining = page[-1]["id"], remaining - len(page)
            return
        for record_id in [int(x) for x in pathlib.Path(self.args.ids).read_text().split()][: self.args.limit or None]:
            page = [i for i in self.pending(record_id - 1, 1) if i["id"] == record_id]
            if page:
                yield page
            else:
                log(f"{self.kind} {record_id} is not pending, skipped")

    def feed(self, worker):
        deadline = time.time() + self.args.hours * 3600
        try:
            for page in self.items():
                while True:
                    with self.lock:
                        in_flight = len(self.sent) - len(self.done)
                    if in_flight < LOW_WATER or self.stop.is_set():
                        break
                    time.sleep(1)
                if self.stop.is_set() or time.time() > deadline:
                    break
                for item in page:
                    with self.lock:
                        self.sent.append(item["id"])
                    worker.stdin.write(json.dumps({"id": item["id"], "url": encode(item["audio_url"])}) + "\n")
                worker.stdin.flush()
            else:
                log("no more records to send")
        except Exception as e:  # noqa: BLE001 — stop feeding, let the worker drain
            log(f"feeding stopped: {type(e).__name__}: {e}")
        finally:
            worker.stdin.close()

    def repaired(self, transcription):
        text = arabic_fix.fix(transcription["text"], self.fixes)
        segments = [{**s, "text": arabic_fix.fix(s["text"], self.fixes)} for s in transcription["segments"]]
        return {**transcription, "text": text, "segments": segments, "postprocess": self.postprocess}

    def upload(self, result):
        payload = {"transcription_json": json.dumps(self.repaired(result["transcription"]), ensure_ascii=False)}
        if self.args.replace:
            payload["replace"] = "true"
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
        if self.args.dry_run:
            out = STATE / "dry" / f"{self.args.type}-{result['id']}.json"
            out.parent.mkdir(exist_ok=True)
            if result["status"] == "ok":
                # What would be uploaded, next to the model's own text.
                result = {**result, "repaired": self.repaired(result["transcription"])}
            out.write_text(json.dumps(result, ensure_ascii=False, indent=1))
            status = "dry_" + result["status"]
        else:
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
        # A dry run or a hand-picked list says nothing about what comes next.
        if not (self.args.dry_run or self.args.ids or self.args.replace):
            tmp = self.cursor_file.with_suffix(".tmp")
            tmp.write_text(str(self.cursor))
            os.replace(tmp, self.cursor_file)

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
                try:
                    result = json.loads(line)
                except json.JSONDecodeError:
                    log(f"pod said: {line.rstrip()}")
                    continue
                self.handle(result)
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


def replace_records(path):
    """Reads 'id audio_url' lines; the URL escaped or not."""
    records = []
    for number, line in enumerate(pathlib.Path(path).read_text().splitlines(), 1):
        if not line.strip():
            continue
        parts = line.split(maxsplit=1)
        if len(parts) != 2 or not parts[0].isdigit() or not parts[1].startswith("https://"):
            raise ValueError(f"{path}:{number}: expected 'id https://…', got {line[:80]!r}")
        records.append({"id": int(parts[0]), "audio_url": parts[1].strip()})
    if not records:
        raise ValueError(f"{path}: no records")
    return records


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--type", choices=["fatwa", "lecture", "lesson"], help="default fatwa; required with --replace")
    parser.add_argument("--limit", type=int, default=0, help="records to send this run (default: no limit)")
    parser.add_argument("--hours", type=float, default=12, help="stop sending after this long")
    parser.add_argument("--ids", help="file of record ids to send instead of paging from the cursor")
    parser.add_argument("--replace", metavar="FILE",
                        help="file of 'id audio_url' lines (URL escaped or not): transcribe these and "
                             "overwrite their existing transcripts")
    parser.add_argument("--check", action="store_true", help="only validate the arguments (run.sh does, before renting a pod)")
    parser.add_argument("--dry-run", action="store_true",
                        help="save results under tmp/transcribe/dry/ instead of uploading; the cursor does not move")
    parser.add_argument("--server", default="https://durusalbadr.com")
    parser.add_argument("--ssh-key", default=os.environ.get("SSH_KEY", "~/.ssh/id_ed25519"))
    args = parser.parse_args()
    if args.replace and args.ids:
        parser.error("--replace and --ids are exclusive")
    if args.replace and not args.type:
        parser.error("--replace overwrites transcripts: give --type explicitly")
    args.type = args.type or "fatwa"
    for path in (args.replace, args.ids):
        if path and not pathlib.Path(path).is_absolute():
            parser.error(f"{path}: give an absolute path (the run starts in another directory)")
    try:
        args.replace_records = replace_records(args.replace) if args.replace else None
        if args.ids:
            [int(x) for x in pathlib.Path(args.ids).read_text().split()]
    except (OSError, ValueError) as e:
        parser.error(str(e))
    if args.check:
        sys.exit(0)
    sys.exit(Run(args).main())


if __name__ == "__main__":
    main()
