#!/usr/bin/env bash
# Rozana backup: database + storage files. 7 din purane backup auto-delete.
# Cron: 0 3 * * * /opt/pixelgram/backend/backup.sh
set -euo pipefail

DOCKER_DIR="/opt/pixelgram/docker"
BACKUP_DIR="/opt/pixelgram/backups/$(date +%Y-%m-%d)"
POSTGRES_PASSWORD=$(grep '^POSTGRES_PASSWORD=' "$DOCKER_DIR/.env" | cut -d= -f2-)

mkdir -p "$BACKUP_DIR"

echo "==> DB backup..."
docker exec -e PGPASSWORD="$POSTGRES_PASSWORD" supabase-db \
  pg_dump -U postgres -d postgres --format=custom \
  > "$BACKUP_DIR/db.dump"

echo "==> Storage backup..."
docker run --rm --volumes-from supabase-storage -v "$BACKUP_DIR":/backup alpine \
  tar czf /backup/storage.tar.gz -C /var/lib/storage . 2>/dev/null || echo "(storage backup skip)"

# Offsite copy (optional): server kharab ho jaye to bhi backup bacha rahe.
# Setup: apt install rclone && rclone config  (B2 / Google Drive remote banao)
# Phir /opt/pixelgram/docker/.env me: BACKUP_RCLONE_REMOTE=b2backup:pixelgram-backups
RCLONE_REMOTE=$(grep '^BACKUP_RCLONE_REMOTE=' "$DOCKER_DIR/.env" | cut -d= -f2- || true)
if [[ -n "${RCLONE_REMOTE}" ]] && command -v rclone >/dev/null 2>&1; then
  echo "==> Offsite upload -> ${RCLONE_REMOTE}"
  rclone copy "$BACKUP_DIR" "${RCLONE_REMOTE}/$(date +%Y-%m-%d)" || echo "(offsite upload fail — local backup safe hai)"
fi

echo "==> 7 din purane backups delete..."
find /opt/pixelgram/backups -maxdepth 1 -type d -mtime +7 -exec rm -rf {} +

echo "==> Backup done: $BACKUP_DIR"
