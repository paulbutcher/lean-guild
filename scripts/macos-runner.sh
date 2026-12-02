#!/usr/bin/env bash
# Copyright (c) 2026 Paul Butcher. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.

# The macOS runner, on the Mac that hosts the kit: a Tart VM that runs one macos CI job and is
# thrown away, then a fresh one for the next. Run it on the Mac itself, not in a container.
#   scripts/macos-runner.sh image   build the VM image jobs start from
#   scripts/macos-runner.sh run     serve the deployment's macos jobs until Ctrl-C
# For run, KIT_ENV names the deployment's settings, for FORGE_PORT and STATE_DIR; FORGE_HOST_PORT
# replaces the port where the forge is reached through another, such as a dev container's forwarded
# one. The image is the Mac's, for any deployment: MACOS_BASE is the Tart image it starts from,
# MACOS_IMAGE its name, and MACOS_DIR (~/.guild-macos) holds the key that logs in to it, the Lean
# toolchains every job shares, which elan installs there the first time a job needs one, and the
# newest 20 jobs' logs, in logs/. run shows each job's registration, the task it takes and how it
# ends, MACOS_LOG=all showing every line, and keeps a heartbeat in the deployment's
# control/macos-runner.json for the kit, which shows whether the runner is online and what it does.
set -euo pipefail
kit="$(cd "$(dirname "$0")/.." && pwd)"
die() { echo "macos-runner: $*" >&2; exit 1; }
log() { echo "macos-runner: $*"; }

[ "$(uname -s)" = Darwin ] || die "run this on the Mac that hosts the kit"
command -v tart >/dev/null || die "Tart isn't installed: brew install openai/tools/tart"
image="${MACOS_IMAGE:-guild-macos}"
base="${MACOS_BASE:-ghcr.io/cirruslabs/macos-sequoia-base:latest}"
dir="${MACOS_DIR:-$HOME/.guild-macos}"
key="$dir/id_ed25519"
toolchains="$dir/toolchains"
ssh_opts=(-i "$key" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5)
on() { local ip="$1"; shift; ssh "${ssh_opts[@]}" "admin@$ip" "$@"; }

# A running VM's address, once it answers ssh.
address() {
  local vm="$1" ip i
  ip="$(tart ip --wait 300 "$vm")" || die "$vm got no address"
  for i in $(seq 120); do
    on "$ip" true 2>/dev/null && { echo "$ip"; return; }
    sleep 2
  done
  die "$vm never answered ssh at $ip"
}

# The job's lines worth knowing as it goes: the VM's own (`guild:`), registering, the task taken
# and its repository, and the runner's warnings and errors; not the job's output.
worth() {
  case "$1" in
    guild:*|*"Runner registered"*|*"fetched one task"*|*" repo is "*|*level=warn*|*level=error*|*level=fatal*) return 0 ;;
  esac
  return 1
}

# The heartbeat the kit reads, in control/macos-runner.json: when it was written, the runner's state
# (starting, waiting, running or stopped) and since when, and the job timeout, in seconds.
beat() {
  local state since
  read -r state since 2>/dev/null < "$state_file" || { state=starting; since="$(date +%s)"; }
  printf '{"seen": %s, "state": "%s", "since": %s, "timeout": %s}\n' \
    "$(date +%s)" "$state" "$since" "$job_timeout" > "$beat_file.tmp" && mv "$beat_file.tmp" "$beat_file"
}
set_state() { printf '%s %s\n' "$1" "$(date +%s)" > "$state_file"; beat; }

# follow VM IP FILE: the VM's job.log, kept in FILE as it comes, since the VM and its copy go when
# the job ends; its lines worth knowing logged, or every line with MACOS_LOG=all.
follow() {
  local vm="$1" ip="$2" file="$3" line
  ssh "${ssh_opts[@]}" -o ServerAliveInterval=30 "admin@$ip" 'touch runner/job.log; exec tail -n +1 -F runner/job.log' \
      </dev/null 2>/dev/null |
    while IFS= read -r line; do
      printf '%s\n' "$line" >> "$file"
      case "$line" in
        *"guild: registered"*) set_state waiting ;;
        *"fetched one task"*) set_state running ;;
        *"guild: the runner ended"*|*"guild: registering failed"*) set_state starting ;;
      esac
      if [ "${MACOS_LOG:-}" = all ] || worth "$line"; then log "$vm: $line"; fi
    done
}

stop_vm() {
  local vm="$1"
  tart stop "$vm" >/dev/null 2>&1 || true
  tart delete "$vm" >/dev/null 2>&1 || true
}

version_of() { sed -n "$2" "$1" | head -1; }

cmd_image() {
  [ $# = 0 ] || die "the image takes no toolchains: jobs share $toolchains, where elan installs each the first time a job needs it"
  mkdir -p "$dir"
  chmod 700 "$dir"
  [ -s "$key" ] || ssh-keygen -q -t ed25519 -N '' -C "$image" -f "$key"
  local node playwright runner ip pid
  node="$(version_of "$kit/layers/lasm/docker/ci/Dockerfile" 's/^FROM node:\([0-9.]*\)-.*/\1/p')"
  playwright="$(version_of "$kit/layers/lasm/docker/ci/Dockerfile" 's/^ARG PLAYWRIGHT_VERSION=\(.*\)/\1/p')"
  runner="$(version_of "$kit/compose.yaml" 's|.*code.forgejo.org/forgejo/runner:\([0-9.]*\).*|\1|p')"
  [ -n "$node" ] && [ -n "$playwright" ] && [ -n "$runner" ] || die "couldn't read the versions from the kit"
  stop_vm "$image"
  log "cloning $base as $image (the first time, this downloads it)"
  tart clone "$base" "$image"
  tart run --no-graphics "$image" >/dev/null 2>&1 &
  pid=$!
  ip="$(tart ip --wait 300 "$image")" || die "$image got no address"
  # The base image's password, once, to install the key.
  printf '#!/bin/sh\necho admin\n' > "$dir/askpass"
  chmod 700 "$dir/askpass"
  local i
  for i in $(seq 120); do
    SSH_ASKPASS="$dir/askpass" SSH_ASKPASS_REQUIRE=force DISPLAY=:0 \
      ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 \
        -o PubkeyAuthentication=no "admin@$ip" 'mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys' < "$key.pub" \
      2>/dev/null && break
    sleep 2
  done
  rm -f "$dir/askpass"
  on "$ip" true || die "couldn't log in to $image at $ip"
  scp "${ssh_opts[@]}" "$kit/layers/lasm/macos/provision.sh" "$kit/layers/lasm/macos/job.sh" "admin@$ip:"
  on "$ip" "NODE_VERSION=$node PLAYWRIGHT_VERSION=$playwright RUNNER_VERSION=$runner bash provision.sh"
  on "$ip" 'rm provision.sh job.sh; sudo shutdown -h now' || true
  wait "$pid" || true
  log "built $image: Node $node, Playwright $playwright, the Forgejo runner $runner"
}

cmd_run() {
  : "${KIT_ENV:?set KIT_ENV to the settings file of the deployment}"
  [ -f "$KIT_ENV" ] || die "no settings file at $KIT_ENV"
  KIT_ENV="$(cd "$(dirname "$KIT_ENV")" && pwd)/$(basename "$KIT_ENV")"
  set -a
  . "$KIT_ENV"
  set +a
  STATE_DIR="${STATE_DIR:-.}"
  case "$STATE_DIR" in /*) ;; *) STATE_DIR="$(dirname "$KIT_ENV")/$STATE_DIR" ;; esac
  local port="${FORGE_HOST_PORT:-${FORGE_PORT:-3000}}" secret="$STATE_DIR/secrets/ci/macos-runner-secret"
  [ -s "$secret" ] || die "no $secret: set MACOS_RUNNER=on in $KIT_ENV, then run scripts/up.sh and scripts/bootstrap.sh"
  [ -s "$key" ] && tart list --quiet 2>/dev/null | grep -qx "$image" || die "no $image image: run scripts/macos-runner.sh image first"
  mkdir -p "$toolchains"
  local vm="$image-job" ip tunnel= vmpid started config file follower= ticker= logs="$dir/logs"
  job_timeout=10800 state_file="$dir/state" beat_file="$STATE_DIR/control/macos-runner.json"
  mkdir -p "$logs" "$STATE_DIR/control"
  trap '[ -z "$tunnel" ] || kill "$tunnel" 2>/dev/null; [ -z "$follower" ] || kill "$follower" 2>/dev/null; [ -z "$ticker" ] || kill "$ticker" 2>/dev/null; set_state stopped; stop_vm "$vm"; exit 0' INT TERM
  set_state starting
  ( while :; do beat; sleep 30; done ) &
  ticker=$!
  config="log:
  level: info
runner:
  file: /Users/admin/runner/.runner
  capacity: 1
  timeout: ${job_timeout}s
  envs:
    FORGE_URL: http://localhost:3000
    PLAYWRIGHT_BROWSERS_PATH: /opt/ms-playwright
  labels:
    - \"macos:host\"
"
  while :; do
    stop_vm "$vm"
    set_state starting
    tart clone "$image" "$vm"
    started="$(date +%s)"
    # The VM mounts it at /Volumes/My Shared Files/toolchains, where the image's elan looks.
    tart run --no-graphics --dir="toolchains:$toolchains" "$vm" >/dev/null 2>&1 &
    vmpid=$!
    ip="$(address "$vm")"
    # The VM reaches the forge through the host, which publishes it on its loopback only.
    ssh "${ssh_opts[@]}" -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 \
      -R "3000:127.0.0.1:$port" "admin@$ip" &
    tunnel=$!
    on "$ip" 'mkdir -p runner && cat > runner/secret' < "$secret"
    on "$ip" 'cat > runner/config.tmp && mv runner/config.tmp runner/config.yml' <<<"$config"
    file="$logs/$(date -u +%Y%m%d-%H%M%S).log"
    follow "$vm" "$ip" "$file" &
    follower=$!
    log "$vm has the runner's files; its job's log is $file"
    wait "$vmpid" || true
    kill "$tunnel" "$follower" 2>/dev/null || true
    log "$vm is done ($(( $(date +%s) - started ))s); a fresh one takes its place"
    # The newest 20 jobs' logs.
    ls -1t "$logs"/*.log 2>/dev/null | tail -n +21 | while IFS= read -r old; do rm -f "$old"; done
    # A VM that stops at once is broken, not busy: don't spin.
    [ $(( $(date +%s) - started )) -ge 60 ] || sleep 30
  done
}

case "${1:-}" in
  image) shift; cmd_image "$@" ;;
  run) cmd_run ;;
  *) die "usage: scripts/macos-runner.sh image | run" ;;
esac
