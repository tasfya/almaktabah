#!/usr/bin/env bash
# Runs on the pod (pod.sh up copies it there): installs the pinned model stack,
# smoke-tests the GPU, and starts the dead-man switch.
set -euo pipefail
cd /root

# The model's code is only on transformers main, which moves: pin the commit
# and the model revision that were benchmarked.
TRANSFORMERS_COMMIT=4d3c8dcf9064055d92f5ff36b6b5e25706cb79c0
MODEL_REVISION=48365bd792a8542f8a833ee468c261106a9dc80d
TORCH_VERSION=2.15.0
echo "MODEL_REVISION=$MODEL_REVISION" > /root/worker.env

apt-get update -qq >/dev/null && apt-get install -y -qq ffmpeg >/dev/null
curl -LsSf https://astral.sh/uv/install.sh | sh >/dev/null 2>&1
export PATH="$HOME/.local/bin:$PATH"
uv venv -q --python 3.11 /root/v
uv pip install -q --python /root/v/bin/python "torch==$TORCH_VERSION" \
  "transformers[torch,audio] @ git+https://github.com/huggingface/transformers@$TRANSFORMERS_COMMIT" \
  accelerate librosa soundfile sentencepiece

MODEL_REVISION=$MODEL_REVISION /root/v/bin/python worker.py --smoke

# Deletes this pod if the worker has not touched its heartbeat for 20 minutes:
# the dev box's own teardown cannot run if that machine dies mid-run. RunPod
# gives every pod RUNPOD_POD_ID and an API key scoped to that pod.
touch /root/heartbeat
# An ssh session does not see the container's environment; its first process does.
eval "$(tr '\0' '\n' </proc/1/environ | grep -E '^RUNPOD_(POD_ID|API_KEY)=' | sed 's/^/export /')"
# Without the switch, a dead dev box leaves the pod billing: fail the setup,
# and pod.sh deletes the pod.
command -v runpodctl >/dev/null || { echo "no runpodctl on the pod: no dead-man switch" >&2; exit 1; }
[ -n "${RUNPOD_POD_ID:-}" ] || { echo "no RUNPOD_POD_ID on the pod: no dead-man switch" >&2; exit 1; }
# The image's runpodctl may predate `pod delete`; the old spelling still works there.
setsid nohup bash -c 'while sleep 60; do
  if [ $(( $(date +%s) - $(stat -c %Y /root/heartbeat 2>/dev/null || echo 0) )) -gt 1200 ]; then
    date; runpodctl pod delete "$RUNPOD_POD_ID" || runpodctl remove pod "$RUNPOD_POD_ID"
  fi
done' </dev/null >/root/deadman.log 2>&1 &
echo "dead-man switch armed for pod $RUNPOD_POD_ID ($(runpodctl version 2>/dev/null | head -1))"
nvidia-smi --query-gpu=name,driver_version,memory.total --format=csv,noheader
