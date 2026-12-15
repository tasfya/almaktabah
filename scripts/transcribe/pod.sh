#!/usr/bin/env bash
# Rents, prepares and deletes the one RunPod GPU pod that transcribes audio.
#
#   scripts/transcribe/pod.sh up       rent a pod, install the model, smoke-test it
#   scripts/transcribe/pod.sh down     delete the recorded pod and prove it is gone
#   scripts/transcribe/pod.sh status   the record, the account balance, any leaked pod
#   scripts/transcribe/pod.sh ssh ...  run a command on the pod
#
# The record ($STATE/pod.json) is the only thing on this machine pointing at a
# billing pod, so it lives in the main checkout's tmp/ (a worktree removal
# would delete it with the pod still up) and is cleared only after a deletion
# that was confirmed.
#
# The RunPod API key comes from $RUNPOD_API_KEY or Bitwarden item "rundpod".
set -euo pipefail

NAME=almaktabah-transcribe
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)")
STATE="$ROOT/tmp/transcribe"
RECORD="$STATE/pod.json"
SSH_KEY="${SSH_KEY:-$HOME/.ssh/id_ed25519}"
IMAGE="runpod/pytorch:2.4.0-py3.11-cuda12.4.1-devel-ubuntu22.04"
# Comma-separated, cheapest first. A card with no stock fails in seconds and costs nothing; a
# card that rents but fails the smoke test is deleted and the next one tried.
GPU_CHOICES="${GPU_CHOICES:-NVIDIA GeForce RTX 4090:COMMUNITY,NVIDIA GeForce RTX 4090:SECURE,NVIDIA L40S:SECURE,NVIDIA A40:SECURE}"
# torch 2.15's default wheel is built for CUDA 13.
MIN_CUDA=13.0
mkdir -p "$STATE"

log() { echo "pod: $*" >&2; }

if [ -z "${RUNPOD_API_KEY:-}" ] && [ -s "$STATE/runpod.key" ]; then
  RUNPOD_API_KEY=$(cat "$STATE/runpod.key")
elif [ -z "${RUNPOD_API_KEY:-}" ]; then
  RUNPOD_API_KEY=$(bw get item rundpod | jq -r '.fields[] | select(.name == "api key") | .value')
fi
export RUNPOD_API_KEY

record_field() { [ -f "$RECORD" ] && jq -r --arg f "$1" '.[$f] // empty' "$RECORD" || true; }

pod_ssh() {
  ssh -i "$SSH_KEY" -p "$(record_field port)" -o StrictHostKeyChecking=accept-new \
    -o ServerAliveInterval=30 -o ConnectTimeout=15 "root@$(record_field host)" "$@"
}

# Every pod of ours that is not terminated, stopped ones included (a stopped
# pod still bills its disk). Fails when the list cannot be read.
our_pods() {
  runpodctl pod list --all --name "$NAME" | jq -r --arg name "$NAME" \
    '.[] | select(.name == $name and .desiredStatus != "TERMINATED") | .id'
}

gone() {
  local id="$1" status
  # Gone means TERMINATED, or absent from the full list: anything else,
  # an unexpected answer included, counts as still there.
  if status=$(runpodctl pod get "$id" 2>/dev/null | jq -er '.desiredStatus'); then
    [ "$status" = TERMINATED ]
  else
    runpodctl pod list --all | jq -e --arg id "$id" 'map(select(.id == $id)) | length == 0' >/dev/null
  fi
}

# Deletes a pod and proves it went: the exit code of `pod delete` is a claim,
# not the outcome (it fails on a pod the dead-man switch already deleted, and
# succeeds before the pod is gone), and a silent no-op here costs money.
delete_verified() {
  local id="$1"
  runpodctl pod delete "$id" >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6; do
    gone "$id" && return 0
    sleep 5
  done
  log "could not confirm that pod $id is gone"; return 1
}

# Deletes every pod of ours. One pod at a time is the rule, so a pod with our
# name that is not recorded was lost between create and record: it goes too.
delete_all() {
  local ids id failed=0
  ids=$(our_pods) || { log "pod list did not answer: cannot prove no pod is billing"; return 1; }
  for id in $ids; do
    if delete_verified "$id"; then log "pod $id deleted"; else failed=1; fi
  done
  return $failed
}

up() {
  exec 9>"$STATE/pod.lock"
  flock -n 9 || { log "another pod.sh up holds the lock"; exit 1; }
  if [ -n "$(record_field id)" ]; then
    log "pod $(record_field id) is already recorded; run 'pod.sh down' first"; exit 1
  fi
  local existing
  existing=$(our_pods)
  if [ -n "$existing" ]; then
    log "a pod named $NAME already exists ($existing) without a record; delete it first"; exit 1
  fi

  local choice gpu cloud json id host port choices
  IFS=, read -ra choices <<<"$GPU_CHOICES"
  for choice in "${choices[@]}"; do
    # Split on the last colon: GPU names have spaces, never colons.
    gpu=${choice%:*}; cloud=${choice##*:}
    log "renting $gpu ($cloud)"
    if ! json=$(runpodctl pod create --name "$NAME" --gpu-id "$gpu" --cloud-type "$cloud" \
        --image "$IMAGE" --container-disk-in-gb 40 --ports "22/tcp" --min-cuda-version "$MIN_CUDA" \
        --wait --wait-timeout 10m 2>"$STATE/create.err"); then
      log "no pod: $(tail -c 300 "$STATE/create.err")"
      # A --wait timeout keeps the pod it created.
      delete_all || { log "a pod may be billing: check 'pod.sh status'"; exit 1; }
      continue
    fi
    id=$(echo "$json" | jq -r '.id')
    host=$(echo "$json" | jq -r '.ssh.ip // empty')
    port=$(echo "$json" | jq -r '.ssh.port // empty')
    jq -n --arg id "$id" --arg gpu "$gpu" --arg cloud "$cloud" --arg host "$host" --arg port "$port" \
      --arg created "$(date -u +%FT%TZ)" '{id: $id, gpu: $gpu, cloud: $cloud, host: $host, port: $port, created: $created}' \
      > "$RECORD.tmp" && mv "$RECORD.tmp" "$RECORD"
    log "pod $id up at $host:$port; installing"
    if [ -n "$host" ] && prepare; then
      log "pod $id ready ($gpu, $cloud)"
      return 0
    fi
    log "pod $id failed to prepare; deleting it"
    delete_all || { log "pod $id may still be billing; the record is kept"; exit 1; }
    rm -f "$RECORD"
  done
  log "no GPU in '$GPU_CHOICES' could be rented and prepared"; exit 1
}

prepare() {
  local tries=0
  until pod_ssh true 2>/dev/null; do
    tries=$((tries + 1)); [ $tries -lt 20 ] || return 1
    sleep 5
  done
  scp -q -i "$SSH_KEY" -P "$(record_field port)" -o StrictHostKeyChecking=accept-new \
    "$HERE/worker.py" "$HERE/worker.py.lock" "$HERE/pod-setup.sh" "root@$(record_field host):/root/" || return 1
  pod_ssh "bash /root/pod-setup.sh" >"$STATE/setup.log" 2>&1 || { log "setup failed:"; tail -20 "$STATE/setup.log" >&2; return 1; }
  tail -3 "$STATE/setup.log" >&2
}

down() {
  local id
  id=$(record_field id)
  if [ -n "$id" ] && ! delete_verified "$id"; then
    log "pod $id may still be billing; the record is kept"; exit 1
  fi
  [ -z "$id" ] || log "pod $id deleted"
  rm -f "$RECORD"
  delete_all || { log "a pod named $NAME may still be billing"; exit 1; }
}

status() {
  if [ -f "$RECORD" ]; then cat "$RECORD"; else log "no pod recorded"; fi
  runpodctl user | jq -c '{balance: .clientBalance, spend_per_hour: .currentSpendPerHr}'
  local ids
  ids=$(our_pods) || { log "pod list did not answer"; return 1; }
  [ -z "$ids" ] || log "pods named $NAME on the account: $ids"
}

case "${1:-}" in
  up) up ;;
  down) down ;;
  status) status ;;
  ssh) shift; pod_ssh "$@" ;;
  *) echo "usage: $0 up|down|status|ssh <command>" >&2; exit 2 ;;
esac
