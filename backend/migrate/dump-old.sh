#!/usr/bin/env bash
# Purane Supabase project ka data dump karta hai (public + auth + storage schemas).
# Chahiye: purane project ka database password (Supabase dashboard > Settings > Database)
# Usage: bash backend/migrate/dump-old.sh '<OLD_DB_CONNECTION_STRING>'
# Example string: postgresql://postgres:PASSWORD@db.jfizzduvmzavtqwzqacy.supabase.co:5432/postgres
# Abhi wala (Pixelgram) project: postgresql://postgres:PASSWORD@db.ojctcqahhkdehtgffzvx.supabase.co:5432/postgres
# (agar IPv6 error aaye to dashboard > Connect > Session pooler wali string use karo)
set -euo pipefail

OLD_DB="${1:-}"
if [[ -z "$OLD_DB" ]]; then
  echo "Usage: bash backend/migrate/dump-old.sh 'postgresql://postgres:PASS@db.xxx.supabase.co:5432/postgres'"
  exit 1
fi

mkdir -p /tmp/pixelgram-migrate
echo "==> Dump le raha hoon (public, auth, storage)..."
if command -v pg_dump >/dev/null 2>&1 && pg_dump --version | grep -qE ' (1[7-9]|[2-9][0-9])\.'; then
pg_dump "$OLD_DB" \
  --format=custom \
  --schema=public --schema=auth --schema=storage \
  --no-owner --no-privileges \
  -f /tmp/pixelgram-migrate/old-backup.dump
else
  # pg_dump nahi hai ya purana version hai — Docker wala pg_dump 17 use karo
  docker run --rm --network host -v /tmp/pixelgram-migrate:/out postgres:17 \
    pg_dump "$OLD_DB" \
    --format=custom \
    --schema=public --schema=auth --schema=storage \
    --no-owner --no-privileges \
    -f /out/old-backup.dump
fi

echo "==> Dump ready: /tmp/pixelgram-migrate/old-backup.dump"
ls -lh /tmp/pixelgram-migrate/old-backup.dump
