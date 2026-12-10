# Bulk transcription on a rented GPU

Transcribes untranscribed fatwas (lectures and lessons work the same way) with
[Cohere Transcribe 2](https://huggingface.co/CohereLabs/cohere-transcribe-2.0)
on one RunPod GPU pod, and uploads the results through
`/api/transcriptions`. Chosen over Whisper because it is far more accurate on
Arabic, especially older recordings, returns nothing for audio without speech
instead of inventing text, and is faster.

| File | Runs on | Does |
|---|---|---|
| `run.sh` | dev box | starts a run as a systemd user unit; the pod is deleted however it ends |
| `pod.sh` | dev box | `up` / `down` / `status` / `ssh` for the one pod |
| `run.py` | dev box | pages the pending list, feeds the pod, uploads, keeps the ledger |
| `pod-setup.sh` | pod | installs the pinned model stack, smoke test, dead-man switch |
| `worker.py` | pod | reads jobs on stdin, writes results on stdout |
| `arabic_fix.py` | dev box | restores dropped initial hamza before upload (الى → إلى) |
| `build_fixes.py` | dev box | rebuilds `arabic_fixes.tsv` from the site's own text |

## Before the first run

- `tmp/transcribe/api-token` in the main checkout (mode 600): production's
  `credentials.api.download_token`.
- Bitwarden item `rundpod` (field `api key`); `run.sh` copies it to
  `tmp/transcribe/runpod.key`.
- An SSH key registered on the RunPod account (`~/.ssh/id_ed25519` by
  default, `SSH_KEY=` to change).

## Running

```sh
scripts/transcribe/run.sh --type fatwa --limit 100     # a pilot
scripts/transcribe/run.sh --type fatwa --hours 8       # a long run (no --limit: until done)
scripts/transcribe/run.sh --ids "$PWD/ids.txt" --dry-run      # chosen records, saved to tmp/transcribe/dry/, not uploaded
scripts/transcribe/run.sh --type fatwa --replace "$PWD/redo.txt"   # 'id audio_url' lines: re-transcribe, overwriting their transcripts
journalctl --user -fu almaktabah-transcribe            # follow
systemctl --user stop almaktabah-transcribe            # stop; the pod is still deleted
scripts/transcribe/pod.sh status                       # record, balance, leaked pods
```

Start runs from the main checkout: the unit's teardown runs `pod.sh` from
where `run.sh` was started, so it must outlive the run. State lives in the
main checkout's `tmp/transcribe/`:

- `cursor-<type>`: the last id fully handled; the next run starts after it.
- `ledger.jsonl`: one line per record: `uploaded`, `exists` (already had a
  transcript), `empty` (no speech found; nothing uploaded), `error` (download
  or decode failed) or `upload_failed` (the transcript is kept in
  `failed/`). Records past the cursor with `empty` or `error` are not retried
  automatically: collect their ids from the ledger and pass them with `--ids`.

## Arabic spelling

The model often drops the hamza at the start of a word (الى, او, الانسان).
`run.py` restores it before upload, only for words in `arabic_fixes.tsv`: a
bare spelling whose hamza form makes up at least 90% of that word in the
site's own text. Nothing else is changed. ة/ه, hamza inside a word and words
that already carry a hamza are left alone, because a frequency count cannot
tell كتابة from كتابه or كأن from كان. `arabic_fix.AMBIGUOUS` lists bare
words that are real words too (فان, the imperative اعلم). Tests:
`uv run --no-project python -m unittest test_arabic_fix` in this folder.

To rebuild the table, export a word list ("word<TAB>count", every Arabic word
of the rich texts and ElevenLabs transcripts, tashkeel removed, count ≥ 3)
from production and run `build_fixes.py <list>`.

Each uploaded transcript records the repair in `postprocess`
(`{"name": "arabic_fix", "version": …}`): the version is a hash of
`arabic_fixes.tsv` and `arabic_fix.py`, so it changes whenever the table or the
rules do. Transcripts without the field were repaired with the table and rules
as first released, before the field was added.

## Audio

The worker decodes every file to two channels and mixes them itself: some old
recordings have one channel phase-inverted, so the usual mono mix cancels the
voice and the model hears nothing (it returns an empty transcript). When the
mix is much quieter than the louder channel, that channel is used alone.

## Safety

- The API token never leaves the dev box: the pod only sees public audio URLs.
- Upload refuses to replace an existing transcript.
- The pod is deleted by `ExecStopPost` when the run ends for any reason, and
  by its own dead-man switch if its worker has been gone for 20 minutes (the
  dev box died). `pod.sh down` deletes every pod named
  `almaktabah-transcribe`, recorded or not, proves each deletion, and keeps
  the record if it cannot.
- After 5 files in a row fail on their own, the worker stops instead of
  marking the rest of the backlog as failed (a broken GPU).
- One pod at a time: `pod.sh up` refuses when one is recorded or running.
