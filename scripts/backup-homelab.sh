#!/usr/bin/env bash
# Back up PostgreSQL separately from the shared files on NAS-NODE.
set -euo pipefail

BACKUP_ENV_FILE="${BACKUP_ENV_FILE:-/etc/homelab-backup.env}"
if [[ -r "$BACKUP_ENV_FILE" ]]; then
  # This file is an administrator-managed shell environment file (mode 0600).
  # shellcheck source=/dev/null
  set -a
  source "$BACKUP_ENV_FILE"
  set +a
fi

BACKUP_ROOT="${BACKUP_ROOT:-/var/backups/homelab}"
PG_BACKUP_DIR="${PG_BACKUP_DIR:-$BACKUP_ROOT/pg}"
FILES_BACKUP_DIR="${FILES_BACKUP_DIR:-$BACKUP_ROOT/files/OrgHub}"
SOURCE_DIR="${SOURCE_DIR:-/srv/shared/org}"
BACKUP_MODE="${BACKUP_MODE:-rsync}"
LOCK_FILE="${LOCK_FILE:-/run/lock/homelab-backup.lock}"
RETENTION_DAYS="${RETENTION_DAYS:-14}"

usage() {
  printf 'Usage: %s [--mode rsync|restic]\n' "${0##*/}"
}

while (($# > 0)); do
  case "$1" in
    --mode)
      if (($# < 2)); then
        usage >&2
        exit 2
      fi
      BACKUP_MODE="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'Unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

case "$BACKUP_MODE" in
  rsync|restic) ;;
  *)
    printf 'Unsupported backup mode: %s (expected rsync or restic)\n' "$BACKUP_MODE" >&2
    exit 2
    ;;
esac

if [[ ! "$RETENTION_DAYS" =~ ^[1-9][0-9]*$ ]]; then
  printf 'RETENTION_DAYS must be a positive integer.\n' >&2
  exit 2
fi

if ! command -v flock >/dev/null 2>&1; then
  printf 'Required command not found: flock\n' >&2
  exit 1
fi

exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  printf 'Another homelab backup is already running; exiting.\n' >&2
  exit 0
fi

for command_name in date find gzip mkdir mktemp mv rm runuser; do
  if ! command -v "$command_name" >/dev/null 2>&1; then
    printf 'Required command not found: %s\n' "$command_name" >&2
    exit 1
  fi
done

if [[ ! -d "$SOURCE_DIR" ]]; then
  printf 'Backup source directory does not exist: %s\n' "$SOURCE_DIR" >&2
  exit 1
fi

mkdir -p "$PG_BACKUP_DIR"
backup_date="$(date +%F)"
dump_file="$PG_BACKUP_DIR/pg_all_${backup_date}.sql.gz"
temporary_dump="$(mktemp "$PG_BACKUP_DIR/.pg_all_${backup_date}.XXXXXX")"
cleanup() {
  rm -f -- "$temporary_dump"
}
trap cleanup EXIT

runuser -u postgres -- pg_dumpall | gzip -c >"$temporary_dump"
mv -f -- "$temporary_dump" "$dump_file"
find "$PG_BACKUP_DIR" -type f -name 'pg_all_*.sql.gz' -mtime "+$((RETENTION_DAYS - 1))" -delete

case "$BACKUP_MODE" in
  rsync)
    for command_name in rsync; do
      if ! command -v "$command_name" >/dev/null 2>&1; then
        printf 'Required command not found for rsync mode: %s\n' "$command_name" >&2
        exit 1
      fi
    done
    mkdir -p "$FILES_BACKUP_DIR"
    rsync -a --delete -- "$SOURCE_DIR/" "$FILES_BACKUP_DIR/"
    ;;
  restic)
    if ! command -v restic >/dev/null 2>&1; then
      printf 'Required command not found for restic mode: restic\n' >&2
      exit 1
    fi
    if [[ -z "${RESTIC_REPOSITORY:-}" ]]; then
      printf 'RESTIC_REPOSITORY must be set in %s for restic mode.\n' "$BACKUP_ENV_FILE" >&2
      exit 1
    fi
    restic backup -- "$SOURCE_DIR"
    ;;
esac

printf 'PostgreSQL dump and %s file backup completed successfully.\n' "$BACKUP_MODE"
