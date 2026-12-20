# Docker Volume Backup with Borg

A container that backs up the Docker volumes of a host to a single encrypted [BorgBackup](https://www.borgbackup.org/) repository. Image: `ghcr.io/itefix/docker-volume-backup-borg`.

## Concept

- **One repository per host, one archive per run.** The repository is named by `BORG_CONTEXT` (default: the host name), so each host gets its own repo and passphrase on a shared backup server.
- **Every volume by default.** All Docker volumes are backed up through their host mountpoint, resolved via the Docker API on each run. New containers are protected without editing a list, and recreated containers are handled correctly. Cache and log volumes are skipped by name pattern.
- **Containers and paths on top.** Name containers to include all of their mounts (bind mounts too), or list plain host directories.
- **Logical database dumps.** MySQL/MariaDB (`mysqldump`) and PostgreSQL (`pg_dumpall`) containers are dumped via `docker exec`, and SQLite files get a consistent online snapshot. The dumps are added to the archive next to the raw volume. No stop/start of containers.
- **Self-initializing and monitored.** The repo is created on first run (`repokey-blake2`), old archives are pruned, and Prometheus metrics are written for the node_exporter textfile collector.

## Quick start

1. Create an env file (see [.env.example](.env.example)):
   ```env
   BORG_PASSPHRASE=your-secure-passphrase-here
   BORG_CONTEXT=myhost
   BACKUP_SSH_USER=user
   BACKUP_SSH_HOST=backup-server.example.com
   BACKUP_SSH_PORT=22
   ```

2. Put an SSH key (and optionally a `known_hosts`) in a directory, authorized on the backup server:
   ```bash
   mkdir -p /root/backup-borg
   ssh-keygen -t ed25519 -N '' -f /root/backup-borg/borg-key
   ssh-keyscan -p 22 backup-server.example.com > /root/backup-borg/known_hosts
   ssh-copy-id -i /root/backup-borg/borg-key.pub user@backup-server.example.com
   ```

3. Run it:
   ```bash
   docker run --rm \
     --env-file .env \
     -v /var/run/docker.sock:/var/run/docker.sock \
     -v /var/lib/docker/volumes:/var/lib/docker/volumes:ro \
     -v /root/backup-borg:/ssh:ro \
     ghcr.io/itefix/docker-volume-backup-borg:latest
   ```

Volume paths must be visible **at the same path inside the container** as on the host. The script stops with an error otherwise, so nothing is silently left out of the archive.

## Configuration

| Variable | Default | Description |
|---|---|---|
| `BORG_PASSPHRASE` | - | **Required.** Repository passphrase |
| `BORG_REPO` | composed from `BACKUP_SSH_*` | Full repository location (SSH URL or local path). Takes precedence |
| `BACKUP_SSH_USER` / `BACKUP_SSH_HOST` / `BACKUP_SSH_PORT` | - / - / `22` | Backup server. Gives `ssh://user@host:port/./<BORG_CONTEXT>` |
| `BORG_CONTEXT` | container hostname | Name of this backup job: repo path and metrics label. Set it explicitly |
| `BORG_SSH_KEY` | `/ssh/borg-key` | SSH key used if the file exists |
| `BORG_SSH_KNOWN_HOSTS` | `/ssh/known_hosts` | known_hosts used if the file exists |
| `BORG_RSH` | built from the above | Overrides the whole SSH command |
| `BACKUP_ALL_VOLUMES` | `true` | Back up every Docker volume |
| `VOLUME_EXCLUDE_PATTERNS` | `*-cache,*-logs,*-log,*-positions` | Comma-separated globs on volume names to skip |
| `VOLUME_EXCLUDE_EXTRA` | - | Per-host additions to the exclude globs |
| `BACKUP_CONTAINERS` | - | Comma-separated containers whose mounts (volumes and bind mounts) are added |
| `BACKUP_PATHS` | - | Comma-separated host directories to add |
| `EXCLUDE_PATTERNS` | - | Comma-separated patterns for `borg create --exclude` |
| `MYSQL_DUMP_CONTAINERS` | - | Comma-separated MySQL/MariaDB containers to dump (`mysqldump --all-databases`, using the container's `MYSQL_ROOT_PASSWORD`) |
| `POSTGRES_DUMP_CONTAINERS` | - | Comma-separated PostgreSQL containers to dump (`pg_dumpall` as the container's `POSTGRES_USER`, default `postgres`) |
| `SQLITE_DATABASES` | - | Comma-separated SQLite file paths. Host paths, visible at the same path in the backup container |
| `DUMP_DIR` | `/var/backups/db-dumps` | Dump location inside the container |
| `BORG_COMPRESSION` | `lz4` | Borg compression algorithm |
| `KEEP_DAILY` / `KEEP_WEEKLY` / `KEEP_MONTHLY` | `7` / `4` / `6` | Retention |
| `METRICS_DIR` | `/var/lib/node-exporter/textfile` | Where `borg_backup.prom` is written, if the directory exists |
| `TZ` | `UTC` | Timezone |

### Mounts

| Mount | Purpose |
|---|---|
| `/var/run/docker.sock` | Resolve volumes and containers; run `mysqldump` via `docker exec` |
| `/var/lib/docker/volumes` (`:ro`) | Volume data |
| `/ssh` (`:ro`) | `borg-key` and `known_hosts` for a remote repository |
| any path in `BACKUP_PATHS`, or bind mount of a `BACKUP_CONTAINERS` container | Mount read-only at the **same path** as on the host |
| `METRICS_DIR` | Mount the node_exporter textfile directory to publish metrics |

## Examples

Back up everything, plus SQL dumps of a MariaDB and a PostgreSQL container, and a SQLite database:

```env
MYSQL_DUMP_CONTAINERS=mysql
POSTGRES_DUMP_CONTAINERS=postgres
SQLITE_DATABASES=/var/lib/docker/volumes/app-data/_data/app.db
```

SQLite is opened read-only, so the `:ro` volume mount works. The raw `.db` file is still part of the volume backup, but the snapshot is the one to restore (a raw copy of a live database can be inconsistent). Dumps appear in the archive under `var/backups/db-dumps/`.

Skip a volume, and add a bind-mounted directory:

```env
VOLUME_EXCLUDE_EXTRA=immich-db-old
BACKUP_PATHS=/etc/nginx
```
```bash
docker run --rm --env-file .env ... -v /etc/nginx:/etc/nginx:ro ghcr.io/itefix/docker-volume-backup-borg:latest
```

Only specific containers instead of all volumes:

```env
BACKUP_ALL_VOLUMES=false
BACKUP_CONTAINERS=app,db
```

### Schedule with cron

```bash
0 2 * * * docker run --rm --env-file /root/backup-borg/.env -v /var/run/docker.sock:/var/run/docker.sock -v /var/lib/docker/volumes:/var/lib/docker/volumes:ro -v /root/backup-borg:/ssh:ro ghcr.io/itefix/docker-volume-backup-borg:latest >> /var/log/borg-backup.log 2>&1
```

## Commands

The default command is `backup`. Other commands operate on the repository, with an optional archive name:

```bash
docker run --rm --env-file .env -v /root/backup-borg:/ssh:ro ghcr.io/itefix/docker-volume-backup-borg list
docker run --rm --env-file .env -v /root/backup-borg:/ssh:ro ghcr.io/itefix/docker-volume-backup-borg list ARCHIVE
docker run --rm --env-file .env -v /root/backup-borg:/ssh:ro ghcr.io/itefix/docker-volume-backup-borg info
```

`list`, `info`, `extract`, `check`, `compact`, `prune`, `delete`, `diff` and `export-tar` get `BORG_REPO` (or `BORG_REPO::ARCHIVE`) added. Anything else is passed to `borg` unchanged.

### Restore

Archives hold the original host paths. Extract into a scratch directory, then copy back what you need:

```bash
docker run --rm --env-file .env \
  -v /root/backup-borg:/ssh:ro \
  -v "$(pwd)/restore":/restore -w /restore \
  ghcr.io/itefix/docker-volume-backup-borg extract ARCHIVE var/lib/docker/volumes/myvolume
```

## Metrics

If `METRICS_DIR` exists, a successful run writes `borg_backup.prom`:

- `borg_backup_last_success_timestamp_seconds{context}`
- `borg_backup_volumes{context,state="backed_up|excluded"}` (when `BACKUP_ALL_VOLUMES` is on)

Alert on the timestamp going stale.

## Security

- The container has access to the Docker socket and all volume data. Run it on trusted hosts only.
- Protect the env file (it holds the passphrase). Without the passphrase, backups cannot be restored.
- Test restores regularly.

## Versioning

This project follows [Semantic Versioning](https://semver.org/). Changes are recorded in [CHANGELOG.md](CHANGELOG.md).

```bash
# 1. Move the "Unreleased" entries in CHANGELOG.md under a new version heading
git commit -am "chore: release vX.Y.Z"

# 2. Tag and push: the docker workflow builds and publishes the image
git tag -a vX.Y.Z -m "vX.Y.Z"
git push origin main vX.Y.Z
```

GitHub Actions ([.github/workflows](.github/workflows)):

- `docker`: pull requests get a build check. Version tags (`vX.Y.Z`), a monthly schedule (to pick up Alpine updates) and manual runs publish a multi-arch image (amd64, arm64) to `ghcr.io/itefix/docker-volume-backup-borg` as `X.Y.Z`, `X.Y` and `latest`. Scheduled runs use the newest version in the changelog.
- `cleanup`: monthly, deletes untagged image versions older than a year. Run it manually with `dry_run` to preview.

## License

BSD 2-Clause License - See LICENSE file for details.
