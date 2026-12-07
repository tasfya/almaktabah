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

# Deletes a pod and proves it went: exit 0 from `pod delete` is a claim, not
# the outcome, and a silent no-op here is the one failure that costs money.
delete_verified() {
  local id="$1" status
  runpodctl pod delete "$id" >/dev/null || { log "pod delete $id failed"; return 1; }
  if status=$(runpodctl pod get "$id" 2>/dev/null | jq -r '.desiredStatus // empty'); then
    [ -z "$status" ] || [ "$status" = TERMINATED ] && return 0
    log "pod $id still reports '$status' after delete"; return 1
  fi
  if runpodctl pod list | jq -e --arg id "$id" 'map(select(.id == $id)) | length == 0' >/dev/null; then
    return 0
  fi
  log "could not confirm that pod $id is gone"; return 1
}

leak_scan() {
  local recorded list
  recorded=$(record_field id)
  list=$(runpodctl pod list) || { log "pod list did not answer: leak scan could not be trusted"; return 1; }
  echo "$list" | jq -r --arg name "$NAME" --arg rec "$recorded" \
    '.[] | select(.name == $name and .id != $rec and .desiredStatus != "TERMINATED") | "pod: UNRECORDED pod \(.id) is \(.desiredStatus) — delete it: runpodctl pod delete \(.id)"' >&2
}

up() {
  exec 9>"$STATE/pod.lock"
  flock -n 9 || { log "another pod.sh up holds the lock"; exit 1; }
  if [ -n "$(record_field id)" ]; then
    log "pod $(record_field id) is already recorded; run 'pod.sh down' first"; exit 1
  fi
  local existing
  existing=$(runpodctl pod list | jq -r --arg name "$NAME" '.[] | select(.name == $name and .desiredStatus != "TERMINATED") | .id')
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
      # A --wait timeout keeps the pod and names it in the error.
      id=$(grep -oiE 'pod[^a-z0-9]+[a-z0-9]{14}' "$STATE/create.err" | grep -oE '[a-z0-9]{14}$' | head -1 || true)
      [ -z "$id" ] || delete_verified "$id" || log "pod $id may be billing: check 'pod.sh status'"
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
    delete_verified "$id" && rm -f "$RECORD"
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
    "$HERE/worker.py" "$HERE/pod-setup.sh" "root@$(record_field host):/root/" || return 1
  pod_ssh "bash /root/pod-setup.sh" >"$STATE/setup.log" 2>&1 || { log "setup failed:"; tail -20 "$STATE/setup.log" >&2; return 1; }
  tail -3 "$STATE/setup.log" >&2
}

down() {
  local id
  id=$(record_field id)
  if [ -z "$id" ]; then
    log "no pod recorded"
  elif delete_verified "$id"; then
    log "pod $id deleted"
    rm -f "$RECORD"
  else
    log "pod $id may still be billing; the record is kept"; leak_scan || true; exit 1
  fi
  leak_scan
}

status() {
  if [ -f "$RECORD" ]; then cat "$RECORD"; else log "no pod recorded"; fi
  runpodctl user | jq -c '{balance: .clientBalance, spend_per_hour: .currentSpendPerHr}'
  leak_scan
}

case "${1:-}" in
  up) up ;;
  down) down ;;
  status) status ;;
  ssh) shift; pod_ssh "$@" ;;
  *) echo "usage: $0 up|down|status|ssh <command>" >&2; exit 2 ;;
esac
