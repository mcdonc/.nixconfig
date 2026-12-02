#!/usr/bin/env bash
# GitHub Actions JIT runner pool (systemd service; see
# hosts/roles/gh-jit-pool.nix). One instance per repo: polls that repo's
# queued jobs carrying the pool's label; boots fresh disposable runner
# VMs (up to MAX_VMS) so GitHub can assign jobs to them. The pool does
# NOT track which job goes to which VM — the JIT runner picks up
# whatever GitHub assigns.
#
# Multiple hosts may run pools against the same repo's queue. Every
# runner this pool registers carries RUNNER_PREFIX in its name;
# prune_stale_runners only ever touches this pool's own runners, and a
# VM whose runner came online but was never assigned a job (it lost the
# boot race against another pool's runner) is killed after
# IDLE_KILL_SECS instead of idling until the hard timeout.
#
# Injected by the NixOS role (substituted at build time):
#   @vmRun@        — full path to the VM closure's run-*-vm script
#   @tokenFile@    — age-secret path holding a PAT with repo administration
#   @maxVms@       — pool concurrency cap
#   @runnerPrefix@ — GitHub runner name prefix for this host's pool
#   @repo@         — owner/repo this pool serves
#   @label@        — job label this pool's runners register with
#   @stateDir@     — persistent dir (per-job qcow2 disks + console logs)
#   @runDir@       — volatile dir (active-VM bookkeeping)
# Environment (PATH): curl, jq, qemu-img, flock, coreutils.
set -euo pipefail

REPO="@repo@"
LABEL="@label@"
STATE="@stateDir@" # persistent: per-job qcow2 disks + console logs
RUN="@runDir@" # volatile: active-VM bookkeeping
MAX_VMS="@maxVms@"
VM_TIMEOUT_SECS=3600 # 60 min hard kill per VM
IDLE_KILL_SECS=600 # kill online-but-never-assigned runners after 10 min
POLL_SECS=20

VM_RUN="@vmRun@"
TOKEN_FILE="@tokenFile@"
PREFIX="@runnerPrefix@"

mkdir -p "$STATE" "$RUN/active"

# The VM closure 9p-shares the host's nix tarball cache read-only
# (see klangk-jit.nix); qemu refuses to start if the path is missing.
mkdir -p /home/chrism/.cache/nix/tarball-cache-v2
chown chrism:users /home/chrism/.cache/nix/tarball-cache-v2 2>/dev/null || true

api() {
  local method=$1 path=$2 body=${3:-}
  local args=(
    -sS --max-time 30 --retry 2
    -X "$method"
    -H "Authorization: Bearer $(cat "$TOKEN_FILE")"
    -H "Accept: application/vnd.github+json"
  )
  if [ -n "$body" ]; then
    args+=(-H "Content-Type: application/json" -d "$body")
  fi
  curl "${args[@]}" "https://api.github.com/repos/$REPO/$path"
}

active_count() {
  find "$RUN/active" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l
}

# Count queued jobs with our label across all queued workflow runs.
queued_job_count() {
  local count=0 run_ids run_id jobs_json n
  run_ids=$(api GET "actions/runs?status=queued&per_page=30" |
    jq -r '.workflow_runs[]?.id' 2>/dev/null) || { echo 0; return; }
  for run_id in $run_ids; do
    jobs_json=$(api GET "actions/runs/$run_id/jobs") || continue
    n=$(echo "$jobs_json" |
      jq '[.jobs[]? | select(.status == "queued") | select((.labels | index("'"$LABEL"'")) != null)] | length' 2>/dev/null) || continue
    count=$((count + n))
  done
  echo "$count"
}

cleanup_vm() {
  local dir=$1 vmid
  vmid=$(basename "$dir")
  local runner_id disk tmpdir pid
  runner_id=$(cat "$dir/runner_id" 2>/dev/null || true)
  disk=$(cat "$dir/disk" 2>/dev/null || true)
  tmpdir=$(cat "$dir/tmpdir" 2>/dev/null || true)
  pid=$(cat "$dir/pid" 2>/dev/null || true)
  if [ -n "$runner_id" ]; then
    api DELETE "actions/runners/$runner_id" >/dev/null 2>&1 || true
  fi
  [ -n "$disk" ] && rm -f -- "$disk"
  [ -n "$tmpdir" ] && rm -rf -- "$tmpdir"
  # Keep the console log (renamed): it is the only record of why a VM
  # died — qemu's stderr lands there via the boot redirection, and
  # deleting it on reap erased every death's evidence so far.
  mv "$STATE/console-$vmid.log" "$STATE/console-$vmid.dead.log" 2>/dev/null || true
  rm -rf -- "$dir"
  echo "pool: reaped VM $vmid (pid $pid)"
}

# True if the VM's runner is registered, connected, and idle (online
# and NOT executing a job): it came up but was never assigned one, or
# has finished. A runner mid-job also reports status "online" — its
# busy flag is what distinguishes the two — so busy MUST be checked or
# the reaper kills VMs whose jobs are still running. API errors count
# as not-idle so a flaky response never kills a healthy VM.
runner_is_idle() {
  local runner_id=$1 status
  [ -n "$runner_id" ] || return 1
  status=$(api GET "actions/runners/$runner_id" |
    jq -r '"\(.status) \(.busy)"' 2>/dev/null) || return 1
  [ "$status" = "online false" ]
}

# Reap dead, timed-out, or idle-loser VMs.
reap() {
  local dir vmid pid started age runner_id
  for dir in "$RUN/active"/*; do
    [ -d "$dir" ] || continue
    vmid=$(basename "$dir")
    pid=$(cat "$dir/pid" 2>/dev/null || true)
    started=$(cat "$dir/started" 2>/dev/null || echo 0)
    age=$(( $(date +%s) - started ))
    runner_id=$(cat "$dir/runner_id" 2>/dev/null || true)

    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
      if [ "$age" -ge "$VM_TIMEOUT_SECS" ]; then
        echo "pool: VM $vmid exceeded ${VM_TIMEOUT_SECS}s; killing pid $pid"
        kill "$pid" 2>/dev/null || true
        sleep 2
        kill -9 "$pid" 2>/dev/null || true
      elif [ "$age" -ge "$IDLE_KILL_SECS" ] && runner_is_idle "$runner_id"; then
        echo "pool: VM $vmid runner idle since boot (${age}s; lost assignment race); killing pid $pid"
        kill "$pid" 2>/dev/null || true
        sleep 2
        kill -9 "$pid" 2>/dev/null || true
      else
        continue
      fi
    fi
    cleanup_vm "$dir"
  done
}

# Boot one VM with a fresh JIT token.
boot_vm() {
  local vmid ts name dir disk reg token runner_id tmpdir

  ts=$(date +%s)
  vmid="vm-$ts-$$-$RANDOM"
  dir="$RUN/active/$vmid"
  disk="$STATE/$vmid.qcow2"
  name="$PREFIX-$vmid"

  mkdir -p "$dir"

  reg=$(api POST "actions/runners/generate-jitconfig" \
    "{\"name\":\"$name\",\"runner_group_id\":1,\"labels\":[\"$LABEL\"]}") || {
    echo "pool: jitconfig request failed" >&2
    rm -rf "$dir"
    return 0
  }
  token=$(echo "$reg" | jq -r '.encoded_jit_config // empty')
  runner_id=$(echo "$reg" | jq -r '.runner.id // empty')
  if [ -z "$token" ] || [ -z "$runner_id" ]; then
    echo "pool: jitconfig response unusable: $(echo "$reg" | head -c 200)" >&2
    rm -rf "$dir"
    return 0
  fi

  printf '%s' "$runner_id" >"$dir/runner_id"
  printf '%s' "$disk" >"$dir/disk"
  printf '%s' "$ts" >"$dir/started"

  rm -f -- "$disk"

  tmpdir=$(mktemp -d "$STATE/$vmid.XXXXXX")
  mkdir -p "$tmpdir/xchg"
  printf '%s' "$token" >"$tmpdir/xchg/jitconfig"
  cp /nix/var/nix/db/db.sqlite "$tmpdir/xchg/host-nix-db.sqlite"
  printf '%s' "$tmpdir" >"$dir/tmpdir"

  USE_TMPDIR=1 TMPDIR="$tmpdir" NIX_DISK_IMAGE="$disk" "$VM_RUN" >"$STATE/console-$vmid.log" 2>&1 &
  printf '%s' "$!" >"$dir/pid"

  echo "pool: booted $vmid (runner $runner_id, pid $!)"
}

# Delete offline runners left over from crashed pools/VMs — only those
# our own prefix (another host's pool may be mid-boot with its own).
prune_stale_runners() {
  local id name runner_status
  while IFS=$'\t' read -r id name runner_status; do
    [ -n "$id" ] || continue
    if [ "$runner_status" = "offline" ] && [[ "$name" == "$PREFIX"-vm-* ]]; then
      echo "pool: pruning stale runner $name ($id)"
      api DELETE "actions/runners/$id" >/dev/null 2>&1 || true
    fi
  done < <(api GET "actions/runners?per_page=100" |
    jq -r '.runners[]? | [.id, .name, .status] | @tsv' 2>/dev/null || true)
}

echo "pool: starting (repo $REPO, label $LABEL, max $MAX_VMS VMs, prefix $PREFIX, poll ${POLL_SECS}s)"
prune_stale_runners

while true; do
  reap

  active=$(active_count)
  if [ "$active" -lt "$MAX_VMS" ]; then
    queued=$(queued_job_count)
    # Boot VMs for queued jobs. The count of boots already in flight
    # (active) is part of the demand: a job stays "queued" until a
    # runner picks it up, and a freshly-booted VM's runner takes ~90s
    # to register — counting slots alone (queued vs MAX-active) boots
    # a second and third VM for one job, and the losers get reaped
    # after the assignment race. So: boot only what the queue demands
    # beyond the VMs already serving it.
    need=$((queued - active))
    if [ "$need" -gt $((MAX_VMS - active)) ]; then
      need=$((MAX_VMS - active))
    fi
    if [ "$need" -gt 0 ]; then
      echo "pool: $queued queued jobs, $active active VMs, booting $need"
      for _ in $(seq 1 "$need"); do
        boot_vm
      done
      continue
    fi
  fi

  sleep "$POLL_SECS"
done
