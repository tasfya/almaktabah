"""Runs on the rented GPU pod: transcribes Arabic audio with Cohere Transcribe 2.

Reads jobs as JSON lines on stdin ({"id": 1, "url": "https://..."}) and writes
one JSON line per job on stdout:

  {"id": 1, "status": "ok", "duration": 93.2, "transcription": {...}}
  {"id": 1, "status": "empty", "duration": 153.0, "peak": 0.01}
  {"id": 1, "status": "error", "error": "..."}

The pod holds no credentials: audio URLs are public, and the dev box uploads
the results. Logs go to stderr.
"""

import collections
import json
import os
import pathlib
import queue
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor

import numpy as np
import torch
from transformers import AutoModelForSpeechSeq2Seq, AutoProcessor

MODEL_ID = "CohereLabs/cohere-transcribe-2.0"
MODEL_REVISION = os.environ["MODEL_REVISION"]
SAMPLE_RATE = 16000
# Audio seconds per GPU batch. 30 fatwas (100 min) peaked at 17 GB on a 24 GB
# card without timestamps; timestamps cost more, hence the margin. An OOM
# halves the batch and retries.
BATCH_SECONDS = float(os.environ.get("BATCH_SECONDS", 1800))
# All chunks of one input go through generate together, so a long file is
# cut into pieces first, at the quietest point near each mark.
PIECE_SECONDS = 300
CUT_WINDOW_SECONDS = 15
HEARTBEAT = pathlib.Path("/root/heartbeat")
DOWNLOAD_TIMEOUT = 120  # seconds without data before a download is abandoned
DECODE_TIMEOUT = 600  # well under the dead-man switch's 20 minutes
MAX_FAILURES = 5

# Same rules as ElevenLabs::TranscriptFormatter, so the player shows
# segments of the same shape whichever provider made them.
SENTENCE_END = (".", "!", "?", "؟")
MIN_SENTENCE_SECONDS = 2.0
MAX_SEGMENT_SECONDS = 15.0
PAUSE_SECONDS = 1.0


def log(message):
    print(f"[worker {time.strftime('%H:%M:%S')}] {message}", file=sys.stderr, flush=True)


def emit(result):
    sys.stdout.write(json.dumps(result, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def normalize(text):
    # The model sometimes writes the article with alef wasla (ٱلله); search and
    # readers expect a plain alef.
    return text.replace("ٱ", "ا")


def cut_points(audio):
    """Piece boundaries (in samples) at the quietest 100 ms near every PIECE_SECONDS mark."""
    total = len(audio)
    step, window, frame = PIECE_SECONDS * SAMPLE_RATE, CUT_WINDOW_SECONDS * SAMPLE_RATE, SAMPLE_RATE // 10
    cuts, mark = [0], step
    while mark < total - step // 4:
        lo, hi = max(cuts[-1] + frame, mark - window), min(total - frame, mark + window)
        frames = [(np.abs(audio[i:i + frame]).mean(), i) for i in range(lo, hi, frame)]
        cuts.append(min(frames)[1] + frame // 2 if frames else mark)
        mark = cuts[-1] + step
    cuts.append(total)
    return list(zip(cuts[:-1], cuts[1:]))


def segments(words):
    groups, current = [], []
    for i, word in enumerate(words):
        current.append(word)
        nxt = words[i + 1] if i + 1 < len(words) else None
        if nxt is None:
            groups.append(current)
            break
        length = word["end"] - current[0]["start"]
        if (nxt["start"] - word["end"] >= PAUSE_SECONDS or length >= MAX_SEGMENT_SECONDS
                or (word["text"].endswith(SENTENCE_END) and length >= MIN_SENTENCE_SECONDS)):
            groups.append(current)
            current = []
    return [
        {"start": round(g[0]["start"], 3), "end": round(g[-1]["end"], 3), "text": " ".join(w["text"] for w in g)}
        for g in groups
    ]


class Transcriber:
    def __init__(self):
        self.processor = AutoProcessor.from_pretrained(MODEL_ID, revision=MODEL_REVISION)
        self.model = AutoModelForSpeechSeq2Seq.from_pretrained(
            MODEL_ID, revision=MODEL_REVISION, device_map="cuda", dtype=torch.bfloat16
        )

    def pieces(self, audios):
        """Transcribes audio arrays; returns (text, words) for each, words timed within it."""
        if not audios:
            return []
        try:
            return self._generate(audios)
        except torch.cuda.OutOfMemoryError:
            if len(audios) == 1:
                raise
        # Out of the except block, so the failed attempt's tensors, which its
        # traceback still references, are freed before the retry.
        torch.cuda.empty_cache()
        half = len(audios) // 2
        log(f"out of memory on {len(audios)} pieces, splitting")
        return self.pieces(audios[:half]) + self.pieces(audios[half:])

    def _generate(self, audios):
        inputs = self.processor.apply_transcription_request(audios, language="ar")
        index = inputs["audio_chunk_index"]
        inputs = inputs.to(self.model.device, dtype=self.model.dtype)
        with torch.inference_mode():
            out = self.model.generate(**inputs, return_alignment_logits=True)
        texts = self.processor.decode(out.sequences, skip_special_tokens=True, audio_chunk_index=index)
        stamps = self.processor.align_word_timestamps(
            texts, out.alignment_logits, inputs["attention_mask"], language="ar", audio_chunk_index=index
        )
        return [
            (text, [{"text": c["text"], "start": c["timestamp"][0], "end": c["timestamp"][1]} for c in st["chunks"]])
            for text, st in zip(texts, stamps)
        ]

    def batch(self, jobs):
        """jobs: [(id, audio)] -> one result per job."""
        plan = []  # (job index, offset seconds, audio piece)
        for j, (_, audio) in enumerate(jobs):
            for start, end in cut_points(audio):
                plan.append((j, start / SAMPLE_RATE, audio[start:end]))
        outputs = self.pieces([p[2] for p in plan])

        texts = [[] for _ in jobs]
        words = [[] for _ in jobs]
        for (j, offset, _), (text, piece_words) in zip(plan, outputs):
            texts[j].append(text.strip())
            words[j] += [
                {"text": normalize(w["text"].strip()), "start": w["start"] + offset, "end": w["end"] + offset}
                for w in piece_words if w["text"].strip()
            ]

        results = []
        for j, (job_id, audio) in enumerate(jobs):
            duration = round(len(audio) / SAMPLE_RATE, 2)
            text = normalize(" ".join(t for t in texts[j] if t)).strip()
            if not text:
                results.append({"id": job_id, "status": "empty", "duration": duration,
                                "peak": round(float(np.abs(audio).max()) if len(audio) else 0.0, 4)})
                continue
            results.append({"id": job_id, "status": "ok", "duration": duration, "transcription": {
                "text": text,
                "segments": segments(words[j]),
                "language": "ar",
                "duration": duration,
                "provider": "cohere",
                "model": MODEL_ID,
                "model_revision": MODEL_REVISION,
            }})
        return results


def rms(x):
    # Every 16th sample is plenty for loudness, and keeps hour-long files cheap.
    x = x[::16]
    return float(np.sqrt(np.mean(np.square(x)))) if len(x) else 0.0


def mono(stereo):
    """Mixes two channels down, unless they cancel each other out.

    Some old recordings have one channel phase-inverted: each side is loud,
    but their sum is near silence, and the model then hears no speech at all.
    """
    left, right = stereo[:, 0], stereo[:, 1]
    mix = (left + right) / 2
    loud_left, loud_right = rms(left), rms(right)
    if max(loud_left, loud_right) and rms(mix) < 0.5 * max(loud_left, loud_right):
        # A copy, so the two-channel buffer is freed.
        return np.ascontiguousarray(left if loud_left >= loud_right else right)
    return mix


def download(url, path):
    # Downloaded in full first: ffmpeg reading the URL itself takes a dropped
    # connection for the end of the file and transcribes half a recording.
    # http.client raises IncompleteRead when fewer bytes arrive than announced.
    # The bucket's CDN refuses urllib's default user agent.
    request = urllib.request.Request(url, headers={"User-Agent": "almaktabah-transcriber/1"})
    with urllib.request.urlopen(request, timeout=DOWNLOAD_TIMEOUT) as response, open(path, "wb") as out:
        expected = response.headers.get("Content-Length")
        out.write(response.read())
        if expected is not None and out.tell() != int(expected):
            raise OSError(f"got {out.tell()} of {expected} bytes")


def decode(url):
    with tempfile.NamedTemporaryFile(dir="/root", suffix=".audio") as f:
        download(url, f.name)
        # Two channels, so mono() can see a phase-inverted pair; ffmpeg turns
        # a mono file into two identical ones.
        done = subprocess.run(
            ["ffmpeg", "-nostdin", "-v", "error", "-i", f.name, "-f", "f32le", "-ac", "2", "-ar", str(SAMPLE_RATE), "-"],
            capture_output=True, timeout=DECODE_TIMEOUT,
        )
    if done.returncode:
        raise RuntimeError(f"ffmpeg: {done.stderr.decode(errors='replace').strip()[-300:]}")
    return mono(np.frombuffer(done.stdout, dtype=np.float32).reshape(-1, 2))


def fetch(job):
    try:
        audio = decode(job["url"])
        if len(audio) < SAMPLE_RATE // 2:
            return job["id"], None, f"audio too short ({len(audio)} samples)"
        return job["id"], audio, None
    except Exception as e:  # noqa: BLE001 — any download/decode failure is reported per job
        return job["id"], None, f"{type(e).__name__}: {e}"


def main():
    if "--smoke" in sys.argv:
        clip = np.zeros(SAMPLE_RATE * 2, dtype=np.float32)
        assert torch.cuda.is_available(), "CUDA is not available"
        Transcriber().batch([(0, clip)])
        log(f"smoke ok on {torch.cuda.get_device_name(0)}")
        return

    transcriber = Transcriber()
    log(f"model loaded on {torch.cuda.get_device_name(0)}")
    # Bounded small: an item is a whole decoded recording, and a lesson can be hours.
    ready = queue.Queue(maxsize=16)
    last_input = [time.time()]

    def next_item(timeout=None):
        """The next decoded job; keeps the heartbeat fresh while the dev box is talking.

        The heartbeat stops once nothing has come from the dev box for 10
        minutes: if that machine died without closing the connection, ssh can
        keep stdin open for hours, and the dead-man switch must still fire.
        """
        deadline = None if timeout is None else time.time() + timeout
        while True:
            if time.time() - last_input[0] < 600:
                HEARTBEAT.touch()
            wait = 60 if deadline is None else min(60, deadline - time.time())
            if wait <= 0:
                raise queue.Empty
            try:
                return ready.get(timeout=wait)
            except queue.Empty:
                if deadline is not None and time.time() >= deadline:
                    raise

    def produce():
        # A sliding window rather than pool.map, which reads all of stdin
        # before yielding anything.
        pending = collections.deque()
        with ThreadPoolExecutor(max_workers=8) as pool:
            for line in sys.stdin:
                last_input[0] = time.time()
                if line.strip():
                    pending.append(pool.submit(fetch, json.loads(line)))
                while len(pending) >= 16 or (pending and pending[0].done()):
                    ready.put(pending.popleft().result())
            while pending:
                ready.put(pending.popleft().result())
        ready.put(None)

    threading.Thread(target=produce, daemon=True).start()

    failures = 0  # files in a row that failed even on their own
    done = False
    while not done:
        item = next_item()
        batch, seconds = [], 0.0
        while item is not None:
            job_id, audio, error = item
            if error:
                emit({"id": job_id, "status": "error", "error": error})
            else:
                batch.append((job_id, audio))
                seconds += len(audio) / SAMPLE_RATE
            if seconds >= BATCH_SECONDS:
                break
            try:
                item = next_item(timeout=2 if batch else None)
            except queue.Empty:
                break
        done = item is None
        if batch:
            started = time.time()
            try:
                results = transcriber.batch(batch)
                failures = 0
            except Exception as e:  # noqa: BLE001 — retried file by file below
                log(f"batch of {len(batch)} failed ({type(e).__name__}: {e}); retrying one file at a time")
                results = []
                for job in batch:
                    try:
                        results += transcriber.batch([job])
                        failures = 0
                    except Exception as e:  # noqa: BLE001 — reported for this file only
                        results.append({"id": job[0], "status": "error", "error": f"{type(e).__name__}: {e}"})
                        failures += 1
                        if failures >= MAX_FAILURES:
                            # The GPU is likely broken (a CUDA fault poisons the
                            # context): stop rather than mark every file as failed.
                            for result in results:
                                emit(result)
                            log(f"{failures} files failed in a row; stopping")
                            sys.exit(3)
            for result in results:
                emit(result)
            log(f"{len(batch)} files, {seconds / 60:.1f} min audio in {time.time() - started:.1f}s")
    log("stdin closed, exiting")


if __name__ == "__main__":
    main()
