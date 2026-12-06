# /// script
# requires-python = ">=3.11"
# dependencies = ["faster-whisper>=1.1", "numpy"]
# ///
"""Rough transcript of each WAV (first minutes of a lesson), for page matching only.

The output never goes to the database: lessons.transcription_json is public.

usage: uv run transcribe.py <model> <outdir> <wav>...   -> <outdir>/<stem>.json
"""
import json
import sys
import time
import wave
from pathlib import Path

import numpy as np
from faster_whisper import WhisperModel

model_name, out, wavs = sys.argv[1], Path(sys.argv[2]), sys.argv[3:]
out.mkdir(parents=True, exist_ok=True)
model = WhisperModel(model_name, device="cpu", compute_type="int8", cpu_threads=8)
for w in wavs:
    dest = out / (Path(w).stem + ".json")
    if dest.exists():
        continue
    t = time.time()
    with wave.open(w) as f:
        audio = np.frombuffer(f.readframes(f.getnframes()), dtype=np.int16).astype(np.float32) / 32768
    segs, _ = model.transcribe(audio, language="ar", beam_size=1, vad_filter=True)
    data = [{"start": s.start, "end": s.end, "text": s.text} for s in segs]
    dest.write_text(json.dumps({"secs": time.time() - t, "segments": data}, ensure_ascii=False))
    print(Path(w).stem, round(time.time() - t, 1), flush=True)
