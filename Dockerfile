FROM alpine:latest

ARG VERSION=0.0.0-dev
LABEL org.opencontainers.image.version="${VERSION}"
LABEL org.opencontainers.image.source="https://github.com/itefix/docker-volume-backup-borg"
LABEL org.opencontainers.image.description="Back up Docker volumes to an encrypted BorgBackup repository"
LABEL org.opencontainers.image.licenses="BSD-2-Clause"

# Install borgbackup, docker CLI and sqlite (for consistent SQLite snapshots)
RUN apk add --no-cache \
    borgbackup \
    docker-cli \
    bash \
    openssh-client \
    sqlite \
    tzdata

# Create backup script directory
RUN mkdir -p /scripts /backups

# Copy backup script
COPY backup.sh /scripts/backup.sh
RUN chmod +x /scripts/backup.sh

# Set working directory
WORKDIR /scripts

# Set backup script as entrypoint
ENTRYPOINT ["/scripts/backup.sh"]

# Default command is backup
CMD ["backup"]
