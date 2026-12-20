#!/bin/bash
# docker-volume-backup-borg
#
# One Borg repository per host, one archive per run. Docker volumes are backed up by
# their host mountpoint (resolved via the Docker API at backup time), so the backup
# stays correct when containers are recreated with new volumes.
set -euo pipefail

COMMAND="${1:-backup}"

# --- Configuration -----------------------------------------------------------

BORG_CONTEXT="${BORG_CONTEXT:-$(hostname)}"

# Repository: either BORG_REPO directly, or composed from the BACKUP_SSH_* variables
# as ssh://user@host:port/./<context> (the shape used on a shared backup server).
BACKUP_SSH_USER="${BACKUP_SSH_USER:-}"
BACKUP_SSH_HOST="${BACKUP_SSH_HOST:-}"
BACKUP_SSH_PORT="${BACKUP_SSH_PORT:-22}"
BORG_SSH_KEY="${BORG_SSH_KEY:-/ssh/borg-key}"
BORG_SSH_KNOWN_HOSTS="${BORG_SSH_KNOWN_HOSTS:-/ssh/known_hosts}"

if [ -z "${BORG_REPO:-}" ] && [ -n "$BACKUP_SSH_USER" ] && [ -n "$BACKUP_SSH_HOST" ]; then
    BORG_REPO="ssh://${BACKUP_SSH_USER}@${BACKUP_SSH_HOST}:${BACKUP_SSH_PORT}/./${BORG_CONTEXT}"
fi

# What to back up
BACKUP_ALL_VOLUMES="${BACKUP_ALL_VOLUMES:-true}"
VOLUME_EXCLUDE_PATTERNS="${VOLUME_EXCLUDE_PATTERNS:-*-cache,*-logs,*-log,*-positions}"
VOLUME_EXCLUDE_EXTRA="${VOLUME_EXCLUDE_EXTRA:-}"
BACKUP_CONTAINERS="${BACKUP_CONTAINERS:-}"
BACKUP_PATHS="${BACKUP_PATHS:-}"
EXCLUDE_PATTERNS="${EXCLUDE_PATTERNS:-}"

# Logical database dumps (written to DUMP_DIR, then added to the archive)
MYSQL_DUMP_CONTAINERS="${MYSQL_DUMP_CONTAINERS:-}"
POSTGRES_DUMP_CONTAINERS="${POSTGRES_DUMP_CONTAINERS:-}"
SQLITE_DATABASES="${SQLITE_DATABASES:-}"
DUMP_DIR="${DUMP_DIR:-/var/backups/db-dumps}"

# Borg options and retention
BORG_COMPRESSION="${BORG_COMPRESSION:-lz4}"
KEEP_DAILY="${KEEP_DAILY:-7}"
KEEP_WEEKLY="${KEEP_WEEKLY:-4}"
KEEP_MONTHLY="${KEEP_MONTHLY:-6}"

# node_exporter textfile collector directory (metrics are written if it exists)
METRICS_DIR="${METRICS_DIR:-/var/lib/node-exporter/textfile}"

# --- Helpers -----------------------------------------------------------------

die() { echo "ERROR: $*" >&2; exit 1; }

# Split a comma-separated list into lines, trimming whitespace and dropping empties.
split_csv() {
    printf '%s\n' "$1" | tr ',' '\n' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^$/d'
}

is_true() { case "${1,,}" in true|1|yes|y|on) return 0 ;; *) return 1 ;; esac; }

[ -n "${BORG_PASSPHRASE:-}" ] || die "BORG_PASSPHRASE must be set"
[ -n "${BORG_REPO:-}" ] || die "BORG_REPO (or BACKUP_SSH_USER + BACKUP_SSH_HOST) must be set"
export BORG_PASSPHRASE BORG_REPO

# Default SSH command from the key/known_hosts mounted at /ssh, unless BORG_RSH is given.
if [ -z "${BORG_RSH:-}" ] && [[ "$BORG_REPO" == ssh://* ]]; then
    BORG_RSH="ssh -p ${BACKUP_SSH_PORT}"
    if [ -f "$BORG_SSH_KEY" ]; then
        BORG_RSH="$BORG_RSH -i $BORG_SSH_KEY -o IdentitiesOnly=yes"
    fi
    if [ -f "$BORG_SSH_KNOWN_HOSTS" ]; then
        BORG_RSH="$BORG_RSH -o UserKnownHostsFile=$BORG_SSH_KNOWN_HOSTS"
    fi
fi
[ -z "${BORG_RSH:-}" ] || export BORG_RSH

# --- Repository commands -----------------------------------------------------

# `list`, `info`, `extract`, ... take an optional archive name:
#   list            -> borg list <repo>
#   list ARCHIVE    -> borg list <repo>::ARCHIVE
# Anything else is passed straight to borg.
if [ "$COMMAND" != "backup" ]; then
    case "$COMMAND" in
        list|info|extract|check|compact|prune|delete|diff|export-tar)
            shift
            target="$BORG_REPO"
            if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                target="$BORG_REPO::$1"
                shift
            fi
            exec borg "$COMMAND" "$@" "$target"
            ;;
        *)
            exec borg "$@"
            ;;
    esac
fi

# --- Backup ------------------------------------------------------------------

echo "Starting backup of context '$BORG_CONTEXT' at $(date)"

PATHS=()
VOLUMES_BACKED=0
VOLUMES_EXCLUDED=0

# 1. Plain directories
while IFS= read -r p; do
    PATHS+=("$p")
done < <(split_csv "$BACKUP_PATHS")

# 2. Logical database dumps
if [ -n "$MYSQL_DUMP_CONTAINERS$POSTGRES_DUMP_CONTAINERS$SQLITE_DATABASES" ]; then
    mkdir -p "$DUMP_DIR"
fi

# MySQL/MariaDB: uses the container's own MYSQL_ROOT_PASSWORD
while IFS= read -r c; do
    echo "mysqldump: $c"
    docker exec "$c" sh -c 'exec mysqldump -uroot -p"$MYSQL_ROOT_PASSWORD" --all-databases --single-transaction --quick' \
        > "$DUMP_DIR/mysql-$c.sql"
    PATHS+=("$DUMP_DIR/mysql-$c.sql")
done < <(split_csv "$MYSQL_DUMP_CONTAINERS")

# PostgreSQL: pg_dumpall as the container's POSTGRES_USER (default postgres), over the
# local socket inside the container
while IFS= read -r c; do
    echo "pg_dumpall: $c"
    docker exec "$c" sh -c 'exec pg_dumpall -U "${POSTGRES_USER:-postgres}"' \
        > "$DUMP_DIR/postgres-$c.sql"
    PATHS+=("$DUMP_DIR/postgres-$c.sql")
done < <(split_csv "$POSTGRES_DUMP_CONTAINERS")

# SQLite: consistent snapshot with the online backup API. Paths are host paths, visible
# at the same location in this container (e.g. under /var/lib/docker/volumes).
while IFS= read -r db; do
    [ -f "$db" ] || die "SQLite database not found in container: $db"
    out="$DUMP_DIR/sqlite-$(printf '%s' "$db" | tr '/' '_').db"
    echo "sqlite: $db"
    rm -f "$out"
    sqlite3 -readonly "$db" ".backup '$out'"
    PATHS+=("$out")
done < <(split_csv "$SQLITE_DATABASES")

# 3. Every mount (volumes and bind mounts) of the named containers
if [ -n "$BACKUP_CONTAINERS" ]; then
    while IFS= read -r c; do
        echo "container: $c"
        while IFS= read -r src; do
            [ -n "$src" ] && PATHS+=("$src")
        done < <(docker inspect --format '{{range .Mounts}}{{.Source}}{{"\n"}}{{end}}' "$c")
    done < <(split_csv "$BACKUP_CONTAINERS")
fi

# 4. Every Docker volume, minus excluded names (bash globs on the volume name)
if is_true "$BACKUP_ALL_VOLUMES"; then
    mapfile -t EXCLUDES < <(split_csv "${VOLUME_EXCLUDE_PATTERNS},${VOLUME_EXCLUDE_EXTRA}")
    while IFS= read -r vol; do
        skip=0
        for pat in "${EXCLUDES[@]}"; do
            # shellcheck disable=SC2053
            if [[ $vol == $pat ]]; then skip=1; break; fi
        done
        if [ "$skip" -eq 1 ]; then
            VOLUMES_EXCLUDED=$((VOLUMES_EXCLUDED + 1))
            echo "volume excluded: $vol"
            continue
        fi
        PATHS+=("$(docker volume inspect --format '{{.Mountpoint}}' "$vol")")
        VOLUMES_BACKED=$((VOLUMES_BACKED + 1))
        echo "volume: $vol"
    done < <(docker volume ls -q)
    echo "volumes: $VOLUMES_BACKED backed up, $VOLUMES_EXCLUDED excluded"
fi

[ "${#PATHS[@]}" -gt 0 ] || die "No paths resolved to back up"

mapfile -t PATHS < <(printf '%s\n' "${PATHS[@]}" | sort -u)

# Paths must be visible at the same location inside this container, otherwise they
# would be silently missing from the archive.
for p in "${PATHS[@]}"; do
    [ -e "$p" ] || die "Path not found in container: $p (mount it at the same path as on the host)"
done

EXCLUDE_ARGS=()
while IFS= read -r pat; do
    EXCLUDE_ARGS+=(--exclude "$pat")
done < <(split_csv "$EXCLUDE_PATTERNS")

borg info "$BORG_REPO" >/dev/null 2>&1 || {
    echo "Initializing Borg repository at $BORG_REPO"
    borg init --encryption=repokey-blake2 "$BORG_REPO"
}

# borg exits 1 on warnings (e.g. a file changed while being read): keep going, report at the end.
rc=0
borg create --stats --compression "$BORG_COMPRESSION" --exclude-caches \
    "${EXCLUDE_ARGS[@]}" \
    "$BORG_REPO::{now:%Y-%m-%d_%H-%M-%S}" \
    "${PATHS[@]}" || rc=$?
[ "$rc" -lt 2 ] || die "borg create failed with exit code $rc"

borg prune --stats --keep-daily "$KEEP_DAILY" --keep-weekly "$KEEP_WEEKLY" --keep-monthly "$KEEP_MONTHLY" "$BORG_REPO"
borg compact "$BORG_REPO"

# Health metrics for Prometheus (node_exporter textfile collector), if present.
if [ -d "$METRICS_DIR" ] && [ "$rc" -eq 0 ]; then
    tmp="$METRICS_DIR/.borg_backup.prom.$$"
    {
        echo '# HELP borg_backup_last_success_timestamp_seconds Unix time of the last successful backup run.'
        echo '# TYPE borg_backup_last_success_timestamp_seconds gauge'
        echo "borg_backup_last_success_timestamp_seconds{context=\"$BORG_CONTEXT\"} $(date +%s)"
        if is_true "$BACKUP_ALL_VOLUMES"; then
            echo '# HELP borg_backup_volumes Docker volumes seen by the last backup run, by outcome.'
            echo '# TYPE borg_backup_volumes gauge'
            echo "borg_backup_volumes{context=\"$BORG_CONTEXT\",state=\"backed_up\"} $VOLUMES_BACKED"
            echo "borg_backup_volumes{context=\"$BORG_CONTEXT\",state=\"excluded\"} $VOLUMES_EXCLUDED"
        fi
    } > "$tmp"
    chmod 0644 "$tmp"
    mv "$tmp" "$METRICS_DIR/borg_backup.prom"
fi

if [ "$rc" -ne 0 ]; then
    echo "Backup finished with warnings at $(date)" >&2
    exit "$rc"
fi
echo "Backup completed successfully at $(date)"
