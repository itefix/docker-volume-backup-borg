# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.0] - 2026-12-20

### Added

- Encrypted, compressed backups of Docker volumes using BorgBackup: one repository per host (`BORG_CONTEXT`), one archive per run.
- Backs up every Docker volume by default (`BACKUP_ALL_VOLUMES`), resolved through the Docker API on each run, with name-glob exclusion (`VOLUME_EXCLUDE_PATTERNS`, `VOLUME_EXCLUDE_EXTRA`).
- `BACKUP_CONTAINERS` to add all mounts (volumes and bind mounts) of named containers, `BACKUP_PATHS` for plain host directories, and `EXCLUDE_PATTERNS` for `borg create --exclude`.
- Logical database dumps: MySQL/MariaDB (`MYSQL_DUMP_CONTAINERS`), PostgreSQL (`POSTGRES_DUMP_CONTAINERS`) and consistent SQLite snapshots (`SQLITE_DATABASES`), written to `DUMP_DIR`.
- Remote repositories over SSH, composed from `BACKUP_SSH_USER`/`BACKUP_SSH_HOST`/`BACKUP_SSH_PORT` and `BORG_CONTEXT`, or set directly with `BORG_REPO`. An SSH key and `known_hosts` mounted at `/ssh` are used automatically.
- Automatic repository initialization, retention pruning (`KEEP_DAILY`, `KEEP_WEEKLY`, `KEEP_MONTHLY`) and compaction.
- Prometheus textfile metrics (`borg_backup.prom`) for last success time and volume counts.
- `list`, `info`, `extract` and other commands with an optional archive name; unknown commands are passed through to `borg`.
- Minimal Alpine-based Docker image, published as a multi-arch image (amd64, arm64) to `ghcr.io/itefix/docker-volume-backup-borg` by GitHub Actions (build on tag and monthly, monthly cleanup of untagged versions).
