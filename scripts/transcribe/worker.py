# /// script
# requires-python = "==3.11.*"
# dependencies = [
#   "torch==2.15.0",
#   "torchaudio==2.11.1",
#   # The model's code is only on transformers main, which moves: this is the
#   # commit that was benchmarked.
#   "transformers[torch,audio] @ https://github.com/huggingface/transformers/archive/4d3c8dcf9064055d92f5ff36b6b5e25706cb79c0.zip",
#   "accelerate",
#   "imageio-ffmpeg",
#   "librosa",
#   "sentencepiece",
#   "soundfile",
# ]
#
# # PyPI's torch for Windows has no CUDA.
# [[tool.uv.index]]
# name = "pytorch"
# url = "https://download.pytorch.org/whl/cu132"
# explicit = true
#
# [tool.uv.sources]
# torch = { index = "pytorch" }
# torchaudio = { index = "pytorch" }
# ///
"""Transcribes Arabic audio with Cohere Transcribe 2, on a rented pod (run.py) or a local GPU (local.py).

Reads jobs as JSON lines on stdin ({"id": 1, "url": "https://..."}) and writes
one JSON line per job on stdout:

  {"id": 1, "status": "ok", "duration": 93.2, "transcription": {...}}
  {"id": 1, "status": "empty", "duration": 153.0, "peak": 0.01}
  {"id": 1, "status": "error", "error": "...", "retry": true}

It holds no credentials: audio URLs are public, and whoever started it uploads
the results. Logs go to stderr.

The header above and worker.py.lock (`uv lock --script worker.py` after a
change) are the only place the model stack is pinned.
"""

import argparse
import collections
import http.client
import json
import math
import os
import pathlib
import queue
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor

# Transformers would otherwise download and run unpinned native kernels from
# the Hub. They have no Windows build for this torch, and they report running
# out of memory as a plain RuntimeError.
os.environ["USE_HUB_KERNELS"] = "NO"

import imageio_ffmpeg
import numpy as np
import torch
from transformers import AutoModelForSpeechSeq2Seq, AutoProcessor

MODEL_ID = "CohereLabs/cohere-transcribe-2.0"
MODEL_REVISION = "48365bd792a8542f8a833ee468c261106a9dc80d"
SAMPLE_RATE = 16000
# The model cuts audio into rows of 30 to 35 s and computes all the rows of one
# call at once, so a call's memory grows with its rows.
ROW_SECONDS = 30
ROW_BYTES = 130 * 2**20  # 110 measured
MAX_ROWS = 64
# Long files are cut into pieces, at the quietest point near each mark, so one
# file can be spread over several calls.
PIECE_SECONDS = 300
CUT_WINDOW_SECONDS = 15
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


def rows(audio):
    return max(1, math.ceil(len(audio) / SAMPLE_RATE / ROW_SECONDS))


def quietest(audio, mark, lo, hi):
    """The middle of the quietest 100 ms within CUT_WINDOW_SECONDS of `mark` and inside (lo, hi), in samples."""
    window, frame = CUT_WINDOW_SECONDS * SAMPLE_RATE, SAMPLE_RATE // 10
    starts = range(max(lo + frame, mark - window), min(hi - frame, mark + window), frame)
    return min(starts, key=lambda i: np.abs(audio[i:i + frame]).mean()) + frame // 2 if starts else mark


def cut_points(audio):
    """Piece boundaries (in samples), near every PIECE_SECONDS mark."""
    total, step = len(audio), PIECE_SECONDS * SAMPLE_RATE
    cuts, mark = [0], step
    while mark < total - step // 4:
        cuts.append(quietest(audio, mark, cuts[-1], total))
        mark = cuts[-1] + step
    cuts.append(total)
    return list(zip(cuts[:-1], cuts[1:]))


def out_of_memory(error):
    # Native extensions turn torch's own exception into a RuntimeError.
    return isinstance(error, torch.cuda.OutOfMemoryError) or "out of memory" in str(error)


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
    def __init__(self, vram_gb=None):
        self.processor = AutoProcessor.from_pretrained(MODEL_ID, revision=MODEL_REVISION)
        self.model = AutoModelForSpeechSeq2Seq.from_pretrained(
            MODEL_ID, revision=MODEL_REVISION, device_map="cuda", dtype=torch.bfloat16
        )
        free, total = torch.cuda.mem_get_info()
        used = torch.cuda.memory_reserved()
        usable = min(free * 0.9 + used, (vram_gb or math.inf) * 2**30)
        # A hard limit: past the card's memory, Windows swaps to system RAM
        # and crawls instead of failing.
        torch.cuda.set_per_process_memory_fraction(min(1.0, usable / total))
        self.max_rows = max(1, min(MAX_ROWS, int((usable - used) / ROW_BYTES)))
        log(f"{torch.cuda.get_device_name(0)}: {usable / 2**30:.1f} of {total / 2**30:.1f} GB usable, "
            f"model {used / 2**30:.1f} GB, {self.max_rows} rows per call")

    def pieces(self, audios):
        """Transcribes audio arrays; returns (text, words) for each, words timed within it."""
        results, i = [], 0
        while i < len(audios):
            group, size = [audios[i]], rows(audios[i])
            if size > self.max_rows:
                results.append(self._halves(audios[i]))
                i += 1
                continue
            while i + len(group) < len(audios) and size + rows(audios[i + len(group)]) <= self.max_rows:
                size += rows(audios[i + len(group)])
                group.append(audios[i + len(group)])
            try:
                done = self._generate(group)
            except Exception as e:  # noqa: BLE001 — anything but a lack of memory is raised again
                if not out_of_memory(e):
                    raise
                done = None
            if done is None:
                # Out of the except block, so the failed attempt's tensors, which
                # its traceback still references, are freed before the retry.
                torch.cuda.empty_cache()
                if size == 1:
                    raise RuntimeError("not enough GPU memory for 30 s of audio")
                self.max_rows = size // 2
                log(f"out of memory on {size} rows, continuing with {self.max_rows} per call")
                continue
            results += done
            i += len(group)
        return results

    def _halves(self, audio):
        cut = quietest(audio, len(audio) // 2, 0, len(audio))
        (text1, words1), (text2, words2) = self.pieces([audio[:cut], audio[cut:]])
        offset = cut / SAMPLE_RATE
        return f"{text1.strip()} {text2.strip()}", words1 + [
            {**w, "start": w["start"] + offset, "end": w["end"] + offset} for w in words2
        ]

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
    return float(np.sqrt(np.mean(np.square(x)))) if len(x) else 0.0


def mono(stereo):
    """Mixes two 16-bit channels down to floats, unless they cancel each other out.

    Some old recordings have one channel phase-inverted: each side is loud,
    but their sum is near silence, and the model then hears no speech at all.
    """
    # Every 16th sample is plenty for loudness, and keeps hour-long files cheap.
    sample = stereo[::16].astype(np.float32)
    loud_left, loud_right = rms(sample[:, 0]), rms(sample[:, 1])
    if max(loud_left, loud_right) and rms(sample.mean(axis=1)) < 0.5 * max(loud_left, loud_right):
        return stereo[:, 0 if loud_left >= loud_right else 1].astype(np.float32) / 32768
    mix = stereo[:, 0].astype(np.float32)
    mix += stereo[:, 1]
    mix /= 65536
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
    # Files in a folder rather than a NamedTemporaryFile, which Windows does
    # not let ffmpeg open.
    with tempfile.TemporaryDirectory(prefix="transcribe-") as folder:
        source, raw = os.path.join(folder, "audio"), os.path.join(folder, "raw")
        download(url, source)
        # Two channels, so mono() can see a phase-inverted pair; ffmpeg turns
        # a mono file into two identical ones.
        done = subprocess.run(
            [imageio_ffmpeg.get_ffmpeg_exe(), "-nostdin", "-v", "error", "-i", source,
             "-f", "s16le", "-ac", "2", "-ar", str(SAMPLE_RATE), raw],
            capture_output=True, timeout=DECODE_TIMEOUT,
        )
        if done.returncode:
            raise RuntimeError(f"ffmpeg: {done.stderr.decode(errors='replace').strip()[-300:]}")
        return mono(np.fromfile(raw, dtype=np.int16).reshape(-1, 2))


def transient(error):
    """Whether the same download may well work later: the network or the server failed, not the file."""
    if isinstance(error, urllib.error.HTTPError):
        return error.code == 429 or error.code >= 500
    return isinstance(error, (OSError, http.client.HTTPException))


def fetch(job):
    """(id, audio, None) or (id, None, the error's fields)."""
    try:
        audio = decode(job["url"])
        if len(audio) < SAMPLE_RATE // 2:
            return job["id"], None, {"error": f"audio too short ({len(audio)} samples)"}
        return job["id"], audio, None
    except Exception as e:  # noqa: BLE001 — any download/decode failure is reported per job
        return job["id"], None, {"error": f"{type(e).__name__}: {e}", "retry": transient(e)}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--smoke", action="store_true", help="transcribe two silent seconds and exit")
    parser.add_argument("--heartbeat", type=pathlib.Path, help="file to touch while jobs keep coming (the pod's dead-man switch)")
    parser.add_argument("--prefetch", type=int, default=16, help="recordings to download ahead")
    parser.add_argument("--vram-gb", type=float, help="use at most this much GPU memory")
    args = parser.parse_args()
    # Windows pipes default to a code page without Arabic.
    sys.stdin.reconfigure(encoding="utf-8")
    sys.stdout.reconfigure(encoding="utf-8")

    if not torch.cuda.is_available():
        sys.exit("No usable NVIDIA GPU: this needs a GTX 16 / RTX 20 series card or newer, and a driver from 2025 or later.")
    transcriber = Transcriber(args.vram_gb)
    if args.smoke:
        transcriber.batch([(0, np.zeros(SAMPLE_RATE * 2, dtype=np.float32))])
        log("smoke ok")
        return

    # Bounded small: an item is a whole decoded recording, and a lesson can be hours.
    ready = queue.Queue(maxsize=args.prefetch)
    last_input = [time.time()]

    def next_item(timeout=None):
        """The next decoded job; keeps the heartbeat fresh while the dev box is talking.

        The heartbeat stops once nothing has come from the dev box for 10
        minutes: if that machine died without closing the connection, ssh can
        keep stdin open for hours, and the dead-man switch must still fire.
        """
        deadline = None if timeout is None else time.time() + timeout
        while True:
            if args.heartbeat and time.time() - last_input[0] < 600:
                args.heartbeat.touch()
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
        with ThreadPoolExecutor(max_workers=min(8, args.prefetch)) as pool:
            for line in sys.stdin:
                last_input[0] = time.time()
                if line.strip():
                    pending.append(pool.submit(fetch, json.loads(line)))
                while len(pending) >= args.prefetch or (pending and pending[0].done()):
                    ready.put(pending.popleft().result())
            while pending:
                ready.put(pending.popleft().result())
        ready.put(None)

    threading.Thread(target=produce, daemon=True).start()

    failures = 0  # files in a row that failed even on their own
    done = False
    while not done:
        item = next_item()
        batch, seconds, size = [], 0.0, 0
        while item is not None:
            job_id, audio, error = item
            if error:
                emit({"id": job_id, "status": "error", **error})
            else:
                batch.append((job_id, audio))
                seconds += len(audio) / SAMPLE_RATE
                size += rows(audio)
            if size >= transcriber.max_rows:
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
                results = None
            if results is None:
                torch.cuda.empty_cache()
                results = []
                for job in batch:
                    try:
                        results += transcriber.batch([job])
                        failures = 0
                    except Exception as e:  # noqa: BLE001 — reported for this file only
                        results.append({"id": job[0], "status": "error", "error": f"{type(e).__name__}: {e}", "retry": True})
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
