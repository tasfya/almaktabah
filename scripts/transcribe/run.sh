#!/usr/bin/env bash
# Starts a transcription run as a systemd user unit, detached from this shell:
# rents the pod, transcribes, and deletes the pod however the run ends
# (ExecStopPost runs after a crash or a kill too).
#
#   scripts/transcribe/run.sh --type fatwa --limit 100
#   journalctl --user -fu almaktabah-transcribe     # follow it
#   systemctl --user stop almaktabah-transcribe     # stop early; the pod is still deleted
set -euo pipefail

UNIT=almaktabah-transcribe
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)")
STATE="$ROOT/tmp/transcribe"
mkdir -p "$STATE"

if systemctl --user is-active --quiet "$UNIT"; then
  echo "run.sh: $UNIT is already running" >&2; exit 1
fi
[ -s "$STATE/api-token" ] || { echo "run.sh: missing $STATE/api-token (see scripts/transcribe/README.md)" >&2; exit 1; }
# The unit cannot reach Bitwarden, so the key is read here, once, into a
# file only this user can read.
if [ ! -s "$STATE/runpod.key" ]; then
  (umask 077; bw get item rundpod | jq -r '.fields[] | select(.name == "api key") | .value' >"$STATE/runpod.key")
fi

# Bad arguments or a bad id list must fail here, before a pod is rented.
"$HERE/run.py" --check "$@"

systemctl --user reset-failed "$UNIT" 2>/dev/null || true
systemd-run --user --unit "$UNIT" --collect \
  --setenv=PATH="$PATH" --setenv=HOME="$HOME" \
  ${SSH_KEY:+--setenv=SSH_KEY="$SSH_KEY"} ${GPU_CHOICES:+--setenv=GPU_CHOICES="$GPU_CHOICES"} \
  -p TimeoutStopSec=300 \
  -p ExecStopPost="$HERE/pod.sh down" \
  bash -c "$(printf '%q ' "$HERE/pod.sh" up) && exec $(printf '%q ' "$HERE/run.py" "$@")"
echo "run.sh: started; follow with: journalctl --user -fu $UNIT"
