#!/usr/bin/env bash
# Copyright (c) 2026 Paul Butcher. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.

# Apply an autonomy level to a repository: its Forgejo settings, and a pull request with the
# files the level needs, which it merges as you once its CI succeeds, waiting at most
# SETUP_WAIT_SECONDS (3600). With --review it leaves the pull requests for you to review and merge.
# With no repository, sets up every repository at the level the configuration starts it at.
#   scripts/setup-repo.sh [--review] [REPOSITORY LEVEL]
set -euo pipefail
. "$(dirname "$0")/lib.sh"
review=0
[ "${1:-}" = --review ] && { review=1; shift; }
confirm "This applies autonomy levels to the project's repositories"
pulls=()
setup() {
  local out s=0
  out="$(tools setup-repo "$@" </dev/null)" || s=$?
  [ "$s" = 0 ] || [ "$s" = 3 ] || exit "$s"
  [ -z "$out" ] || pulls+=($out)
}
if [ $# = 0 ]; then
  while IFS=$'\t' read -r repo level _; do setup "$repo" "$level"; done < "$KIT_CONFIG/repos.tsv"
else
  setup "$@"
fi
[ "${#pulls[@]}" = 0 ] && exit 0
if [ "$review" = 1 ]; then
  echo "Review and merge each pull request above, then run this again." >&2
  exit 3
fi
echo "Merging each pull request above as you once its CI succeeds." >&2
# The gatekeeper's code, with your token instead of its own.
exec docker compose run --rm --no-deps -T -e SETUP_WAIT_SECONDS \
  -e TOKEN_FILE=/run/secrets/human/token -v "$STATE_DIR/secrets/human:/run/secrets/human:ro" \
  gatekeeper land --human "${pulls[@]}"
