#!/usr/bin/env bash
# Copyright (c) 2026 Paul Butcher. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.

# Back up the kit into BACKUP_DIR (default backups/ under STATE_DIR), one folder per backup named
# by its UTC time, keeping the newest BACKUP_KEEP (7). scripts/backup-install.sh runs it daily;
# scripts/restore-test.sh checks that the newest restores. Each backup holds:
#   forgejo.tar.gz      `forgejo dump`: repositories, the database as SQL, attachments and
#                       Forgejo's configuration; the SQL is of an online backup of the database,
#                       since a dump reading the live one while agents write to it fails as
#                       "database disk image is malformed"
#   ledger.db           the dispatcher's run ledger, an SQLite online backup
#   run-archive.tar.gz  every run's and session's log and transcript
#   before.json, after.json
#                       what Forgejo held just before and after the dump (kit snapshot), for
#                       scripts/restore-test.sh
# secrets/ and control/ aren't in it: they are files under STATE_DIR.
# Each attempt is recorded for the dispatcher, which shows it and makes a failure a notice:
# control/backup-ok holds the last success's time and folder, control/backup-failed the last
# failure's time, BACKUP_LOG, the log the daily job writes to, and the step that failed with its
# last line of errors. A failure before STATE_DIR is known goes unrecorded, and becomes a notice
# once no backup has succeeded for a day.
set -euo pipefail
out=""
reason=""
err="$(mktemp)"
finish() {
  local rc=$? name detail
  [ -z "$out" ] || rm -rf "$out.partial"
  rm -f "$err"
  case "${STATE_DIR:-}" in /*) [ -d "$STATE_DIR/control" ] || return 0 ;; *) return 0 ;; esac
  if [ "$rc" = 0 ]; then name=backup-ok detail="$out" reason=""; else name=backup-failed detail="${BACKUP_LOG:-}"; fi
  printf '%s\n%s\n%s\n' "$(date +%s)" "$detail" "$reason" > "$STATE_DIR/control/$name.partial"
  mv "$STATE_DIR/control/$name.partial" "$STATE_DIR/control/$name"
}
trap finish EXIT
# step WHAT CMD...: CMD, its errors kept so that a failure records why.
step() {
  local what="$1"
  shift
  if "$@" 2>"$err"; then cat "$err" >&2; return; fi
  cat "$err" >&2
  reason="$what: $(sed '/^[[:space:]]*$/d' "$err" | tail -1 | sed 's/:$//')"
  return 1
}
. "$(dirname "$0")/lib.sh"
umask 077  # tokens' hashes, Forgejo's secrets, transcripts
dir="${BACKUP_DIR:-$STATE_DIR/backups}"
keep="${BACKUP_KEEP:-7}"
out="$dir/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$out.partial"
image="$COMPOSE_PROJECT_NAME-tools:1"
volume() { echo "${COMPOSE_PROJECT_NAME}_$1"; }

step "taking the snapshot before" docker compose run --rm -T tools snapshot > "$out.partial/before.json"

# The dump reads an online backup of the database, through a copy of the configuration naming it.
# It records that copy as its app.ini, so Forgejo's own is appended after the end-of-archive marker
# Go's tar writes, two zero blocks, is cut; extracting the archive keeps the last. Called where
# `set -e` is off, so each command is chained.
dump() {
  docker compose exec -T forgejo sh -c 'rm -f /tmp/gitea/kit-*' &&
  # As Forgejo's user, which owns the database's shared memory file.
  docker run --rm --network none --user 1000:1000 -v "$(volume forgejo-data):/f" --entrypoint sh "$image" \
    -c 'sqlite3 /f/data/gitea.db ".backup /tmp/gitea.db" && cat /tmp/gitea.db' |
    docker compose exec -T forgejo sh -c 'cat > /tmp/gitea/kit-backup.db' &&
  docker compose exec -T forgejo sh -c \
    'sed "/^\[database\]/,/^\[/ s|^PATH *=.*|PATH = /tmp/gitea/kit-backup.db|" "$GITEA_APP_INI" > /tmp/gitea/kit-backup.ini' &&
  docker compose exec -T forgejo forgejo dump -c /tmp/gitea/kit-backup.ini --quiet --type tar --skip-index \
    --skip-repo-archives --skip-log --file - |
    docker run --rm -i --network none --user 1000:1000 -v "$(volume forgejo-data):/f:ro" --entrypoint sh "$image" \
      -c 'head -c -1024 && mkdir /tmp/c && cp /f/custom/conf/app.ini /tmp/c/ && tar -C /tmp/c -cf - app.ini' |
    gzip > "$out.partial/forgejo.tar.gz" &&
  { [ "$(tar -tzf "$out.partial/forgejo.tar.gz" | grep -cx app.ini)" = 2 ] ||
    { echo "Forgejo's app.ini didn't follow the dump's" >&2; false; }; } &&
  docker compose exec -T forgejo sh -c 'rm -f /tmp/gitea/kit-*'
}
step "dumping Forgejo" dump || { echo "The dump failed; trying it once more." >&2; step "dumping Forgejo, twice" dump; }

# As the dispatcher's user, so that any journal SQLite makes belongs to it.
step "backing up the ledger" docker run --rm --network none --user "$HOST_UID:$HOST_GID" -v "$(volume dispatcher-state):/state" \
  --entrypoint sh "$image" -c 'sqlite3 /state/ledger.db ".backup /tmp/ledger.db" && cat /tmp/ledger.db' \
  > "$out.partial/ledger.db"

# Through compose, which makes the volume with its labels if no agent has yet.
step "archiving the runs" docker compose run --rm --no-deps -T --entrypoint tar archive-init -C /archive -czf - . > "$out.partial/run-archive.tar.gz"

step "taking the snapshot after" docker compose run --rm -T tools snapshot > "$out.partial/after.json"

mv "$out.partial" "$out"
echo "Backed up to $out ($(du -sh "$out" | cut -f1))."

# The newest $keep backups stay; so does anything that isn't a backup.
ls -1d "$dir"/[0-9]*Z 2>/dev/null | sort -r | tail -n +"$((keep + 1))" | while read -r old; do
  rm -rf "$old"
  echo "Removed the old backup $old."
done
