"""The site's transcriptions API, shared by run.py (rented pod) and local.py (own GPU)."""

import json
import pathlib
import subprocess
import time
import urllib.parse

import requests

import arabic_fix

HERE = pathlib.Path(__file__).resolve().parent
ROOT = pathlib.Path(subprocess.check_output(
    ["git", "-C", str(HERE), "rev-parse", "--path-format=absolute", "--git-common-dir"], text=True
).strip()).parent
STATE = ROOT / "tmp" / "transcribe"


def log(message):
    print(f"[{time.strftime('%H:%M:%S')}] {message}", flush=True)


def read_token():
    return (STATE / "api-token").read_text().strip()


def encode(url):
    # Blob keys hold Arabic names, spaces and sometimes "?" or "#" (a question
    # as the file name): everything after the host is the key, never a query.
    # The pending API sends it escaped; unquoting first also accepts a raw key.
    scheme, rest = url.split("://", 1)
    host, _, key = rest.partition("/")
    return f"{scheme}://{host}/{urllib.parse.quote(urllib.parse.unquote(key))}"


class SiteApi:
    def __init__(self, server, token, failed):
        self.server = server
        self.failed = failed  # folder for the transcripts that could not be uploaded
        self.session = requests.Session()
        self.session.headers["Authorization"] = f"Bearer {token}"
        self.fixes = arabic_fix.load()
        self.postprocess = {"name": "arabic_fix", "version": arabic_fix.version()}

    def pending(self, **params):
        r = self.session.get(f"{self.server}/api/transcriptions/pending", params=params, timeout=60)
        r.raise_for_status()
        return r.json()

    def repaired(self, transcription):
        text = arabic_fix.fix(transcription["text"], self.fixes)
        segments = [{**s, "text": arabic_fix.fix(s["text"], self.fixes)} for s in transcription["segments"]]
        return {**transcription, "text": text, "segments": segments, "postprocess": self.postprocess}

    def upload(self, kind, record_id, transcription, replace=False):
        """Repairs and sends a transcript: "uploaded", "exists" (the record already has one),
        "rejected" (the site will never take it) or "upload_failed" (kept in self.failed)."""
        return self.post(kind, record_id, json.dumps(self.repaired(transcription), ensure_ascii=False), replace)

    def post(self, kind, record_id, transcription_json, replace=False):
        payload = {"transcription_json": transcription_json}
        if replace:
            payload["replace"] = "true"
        url = f"{self.server}/api/transcriptions/{kind.lower()}/{record_id}/upload"
        for attempt in range(3):
            try:
                r = self.session.post(url, data=payload, timeout=60)
                if r.status_code == 409:
                    return "exists"
                if r.status_code in (404, 422):
                    log(f"the site rejected {kind} {record_id}: {r.status_code} {r.text[:200]}")
                    return "rejected"
                r.raise_for_status()
                return "uploaded"
            except requests.RequestException as e:
                log(f"upload of {kind} {record_id} failed ({e}), attempt {attempt + 1}")
                time.sleep(5 * (attempt + 1))
        self.failed.mkdir(exist_ok=True)
        (self.failed / f"{kind.lower()}-{record_id}.json").write_text(transcription_json)
        return "upload_failed"
