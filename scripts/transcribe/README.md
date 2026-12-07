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
scripts/transcribe/run.sh --type fatwa --hours 8       # a long run
journalctl --user -fu almaktabah-transcribe            # follow
systemctl --user stop almaktabah-transcribe            # stop; the pod is still deleted
scripts/transcribe/pod.sh status                       # record, balance, leaked pods
```

State lives in the main checkout's `tmp/transcribe/`, so it survives a
worktree removal:

- `cursor-<type>`: the last id fully handled; the next run starts after it.
- `ledger.jsonl`: one line per record: `uploaded`, `exists` (already had a
  transcript), `empty` (no speech found; nothing uploaded), `error` (download
  or decode failed) or `upload_failed` (the transcript is kept in
  `failed/`). Records past the cursor with `empty` or `error` are not retried
  automatically.

## Safety

- The API token never leaves the dev box: the pod only sees public audio URLs.
- Upload refuses to replace an existing transcript.
- The pod is deleted by `ExecStopPost` when the run ends for any reason, and
  by its own dead-man switch if it hears nothing for 20 minutes (the dev box
  died). `pod.sh down` proves the deletion and keeps the record if it cannot.
- One pod at a time: `pod.sh up` refuses when one is recorded or running.
