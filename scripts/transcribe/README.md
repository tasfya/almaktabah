# Bulk transcription

Transcribes the untranscribed fatwas, lectures and lessons with
[Cohere Transcribe 2](https://huggingface.co/CohereLabs/cohere-transcribe-2.0)
on your own NVIDIA GPU (`local.py`) or on one rented RunPod pod (`run.sh`), and
uploads the results through `/api/transcriptions`. Chosen over Whisper because it is far more accurate on
Arabic, especially older recordings, returns nothing for audio without speech
instead of inventing text, and is faster.

## On your own GPU

You need Linux, an NVIDIA card with 8 GB or more (RTX 20 series or newer), a
driver of version 580 or later, 16 GB of RAM, about 15 GB of disk,
[uv](https://docs.astral.sh/uv/getting-started/installation/) and an API key
from the maintainer.

```sh
git clone https://github.com/tasfya/almaktabah && cd almaktabah
uv run scripts/transcribe/local.py --limit 3     # a first try
uv run scripts/transcribe/local.py               # until stopped
```

The first run asks for the key (kept in `tmp/transcribe/api-token`, which git
ignores), then downloads PyTorch and the model.

- **Stop** with Ctrl-C at any time. Finished transcripts are uploaded; only the
  batch on the GPU is lost.
- **Resume** with the same command. It takes the site's list again in priority
  order: fatwas, lectures, lessons, newest first. Transcribed records are no
  longer on it.
- **Keep some GPU memory free** with `--vram-gb 6`. By default it uses 90% of
  what is free when it starts, so close games first. `--type lecture` does
  only lectures; two people working at once should each take a type.
- Nothing is ever overwritten: if someone else transcribed a record first, it
  is logged as `exists` and skipped.
- `tmp/transcribe/local-ledger.jsonl` lists the outcomes. Recordings without
  speech, broken files and those that failed three times are not tried again;
  delete their lines to retry.

This replaces `scripts/local_transcriber.py`, which uses Whisper and is much
less accurate on Arabic.

### For the maintainer: contributors' keys

Each contributor gets their own key. It opens only the transcription API,
cannot overwrite a transcript, and can be revoked without affecting anyone
else:

```sh
bin/kamal app exec --reuse --roles web "bin/rails api_keys:create[mohammed]"   # prints the key, once
bin/kamal app exec --reuse --roles web "bin/rails api_keys:list"               # state and last use
bin/kamal app exec --reuse --roles web "bin/rails api_keys:revoke[mohammed]"
```

Send the key privately (a one-time secret link or a disappearing message),
never in an issue or a pull request. Only its digest is stored: if it is lost,
revoke it and create another under a new name.

## Files

| File | Runs on | Does |
|---|---|---|
| `local.py` | your PC | the whole job on your own GPU |
| `run.sh` | dev box | starts a run as a systemd user unit; the pod is deleted however it ends |
| `pod.sh` | dev box | `up` / `down` / `status` / `ssh` for the one pod |
| `run.py` | dev box | pages the pending list, feeds the pod, uploads, keeps the ledger |
| `pod-setup.sh` | pod | installs the model stack, smoke test, dead-man switch |
| `worker.py` | pod or your PC | reads jobs on stdin, writes results on stdout; its header and `worker.py.lock` pin the model stack |
| `site_api.py` | dev box or your PC | the pending list, the upload |
| `arabic_fix.py` | dev box | restores dropped initial hamza before upload (الى → إلى) |
| `build_fixes.py` | dev box | rebuilds `arabic_fixes.tsv` from the site's own text |

## On a rented pod: before the first run

- `tmp/transcribe/api-token` in the main checkout (mode 600): production's
  `credentials.api.download_token`.
- Bitwarden item `rundpod` (field `api key`); `run.sh` copies it to
  `tmp/transcribe/runpod.key`.
- An SSH key registered on the RunPod account (`~/.ssh/id_ed25519` by
  default, `SSH_KEY=` to change).

## On a rented pod: running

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
The scripts restore it before upload, only for words in `arabic_fixes.tsv`: a
bare spelling whose hamza form makes up at least 90% of that word in the
site's own text. Nothing else is changed. ة/ه, hamza inside a word and words
that already carry a hamza are left alone, because a frequency count cannot
tell كتابة from كتابه or كأن from كان. `arabic_fix.AMBIGUOUS` lists bare
words that are real words too (فان, the imperative اعلم). Tests:
`uv run --no-project python -m unittest test_arabic_fix` in this folder; `test_local.py`
and `test_worker.py` have their command at the top.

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
