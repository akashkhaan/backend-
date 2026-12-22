#!/usr/bin/env bash
# Pixelgram self-hosted backend installer (Supabase open-source on your VPS)
# Usage: sudo bash backend/install.sh --domain api.yourdomain.com
set -euo pipefail

DOMAIN=""
SITE="https://pixelgram.cv"   # website/app ka address (login redirect ke liye)
REPO_URL="https://github.com/akashkhaan/Ar-pixelgram.git"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --domain) DOMAIN="$2"; shift 2 ;;
    --site) SITE="$2"; shift 2 ;;
    *) echo "Unknown arg: $1"; exit 1 ;;
  esac
done

if [[ $EUID -ne 0 ]]; then echo "Run as root: sudo bash backend/install.sh --domain api.yourdomain.com"; exit 1; fi
if [[ -z "$DOMAIN" ]]; then echo "Missing --domain (e.g. api.yourdomain.com)"; exit 1; fi

echo "==> [1/8] System update + basics"
apt-get update -y
apt-get install -y curl git ufw nodejs npm ca-certificates gnupg

echo "==> [2/8] Docker install"
if ! command -v docker >/dev/null 2>&1; then
  curl -fsSL https://get.docker.com | sh
fi
docker compose version >/dev/null

echo "==> [3/8] 2GB swap (agar pehle se nahi hai)"
if ! swapon --show | grep -q swapfile; then
  fallocate -l 2G /swapfile
  chmod 600 /swapfile
  mkswap /swapfile
  swapon /swapfile
  echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

echo "==> [4/8] Supabase official docker setup clone"
mkdir -p /opt/pixelgram
cd /opt/pixelgram
if [[ ! -d supabase-docker ]]; then
  git clone --depth 1 --filter=blob:none --sparse https://github.com/supabase/supabase.git supabase-docker
  cd supabase-docker
  git sparse-checkout set docker
  cd ..
fi
if [[ ! -d /opt/pixelgram/docker ]]; then
  cp -r supabase-docker/docker /opt/pixelgram/docker
fi
# App repo (migrations + edge functions yahin se aate hain)
if [[ ! -d /opt/pixelgram/repo/.git ]]; then
  git clone --depth 1 "$REPO_URL" /opt/pixelgram/repo || echo "  (app repo clone nahi hua — migrations/functions baad me copy karna)"
fi
cd /opt/pixelgram/docker

echo "==> [5/8] Env + keys generate"
if [[ ! -f .env ]]; then
  cp .env.example .env
  POSTGRES_PASSWORD=$(openssl rand -hex 24)
  JWT_SECRET=$(openssl rand -hex 32)
  DASHBOARD_PASSWORD=$(openssl rand -hex 12)
  sed -i "s|^POSTGRES_PASSWORD=.*|POSTGRES_PASSWORD=${POSTGRES_PASSWORD}|" .env
  sed -i "s|^JWT_SECRET=.*|JWT_SECRET=${JWT_SECRET}|" .env
  sed -i "s|^DASHBOARD_PASSWORD=.*|DASHBOARD_PASSWORD=${DASHBOARD_PASSWORD}|" .env
  node /opt/pixelgram/backend/gen-keys.mjs "$JWT_SECRET" > /opt/pixelgram/docker/keys.generated
  ANON_KEY=$(grep ANON_KEY /opt/pixelgram/docker/keys.generated | cut -d= -f2)
  SERVICE_KEY=$(grep SERVICE_ROLE_KEY /opt/pixelgram/docker/keys.generated | cut -d= -f2)
  sed -i "s|^ANON_KEY=.*|ANON_KEY=${ANON_KEY}|" .env
  sed -i "s|^SERVICE_ROLE_KEY=.*|SERVICE_ROLE_KEY=${SERVICE_KEY}|" .env
  # Baaki secrets (Supabase ka official generator) — demo/default values hatane ke liye
  if [[ -f utils/generate-keys.sh ]]; then
    sh utils/generate-keys.sh --update-env >/dev/null
    rm -f .env.old
    # generator ne naye JWT keys banaye — keys.generated update karo
    {
      grep '^ANON_KEY=' .env
      grep '^SERVICE_ROLE_KEY=' .env
    } > /opt/pixelgram/docker/keys.generated
  fi
  chmod 600 .env /opt/pixelgram/docker/keys.generated
  sed -i "s|^SITE_URL=.*|SITE_URL=${SITE}|" .env
  sed -i "s|^ADDITIONAL_REDIRECT_URLS=.*|ADDITIONAL_REDIRECT_URLS=${SITE}/**,https://${DOMAIN}/**|" .env
  sed -i "s|^API_EXTERNAL_URL=.*|API_EXTERNAL_URL=https://${DOMAIN}|" .env
  sed -i "s|^SUPABASE_PUBLIC_URL=.*|SUPABASE_PUBLIC_URL=https://${DOMAIN}|" .env
fi

# Override file hamesha load ho (official .env me COMPOSE_FILE sirf docker-compose.yml hota hai)
if grep -q '^COMPOSE_FILE=' .env; then
  sed -i "s|^COMPOSE_FILE=.*|COMPOSE_FILE=docker-compose.yml:docker-compose.override.yml|" .env
else
  echo "COMPOSE_FILE=docker-compose.yml:docker-compose.override.yml" >> .env
fi

# .env.production ki values (Firebase, VAPID, B2, Resend...) .env me merge — jo pehle se hai use nahi chhedta
if [[ -f /opt/pixelgram/backend/.env.production ]]; then
  while IFS= read -r line; do
    [[ -z "$line" || "$line" == \#* || "$line" != *=* ]] && continue
    key="${line%%=*}"; val="${line#*=}"
    [[ -z "$val" ]] && continue
    grep -q "^${key}=" .env || printf '%s\n' "$line" >> .env
  done < /opt/pixelgram/backend/.env.production
fi

echo "==> [6/8] Pixelgram override + functions + Caddy"
cp /opt/pixelgram/backend/docker-compose.override.yml /opt/pixelgram/docker/
mkdir -p /opt/pixelgram/docker/volumes/functions
cp -r /opt/pixelgram/backend/functions/* /opt/pixelgram/docker/volumes/functions/ 2>/dev/null || true
# App ke edge functions (supabase/functions) — main/ router ko nahi chhedta
for FN_SRC in /opt/pixelgram/repo/supabase/functions /opt/pixelgram/supabase/functions "$(dirname "$0")/../supabase/functions"; do
  if [[ -d "$FN_SRC" ]]; then
    for fn in "$FN_SRC"/*/; do
      name=$(basename "$fn")
      [[ "$name" == "main" ]] && continue
      rm -rf "/opt/pixelgram/docker/volumes/functions/$name"
      cp -r "$fn" "/opt/pixelgram/docker/volumes/functions/$name"
    done
    echo "  functions copied from $FN_SRC"
    break
  fi
done
mkdir -p /opt/pixelgram/caddy
sed "s|API_DOMAIN|${DOMAIN}|g" /opt/pixelgram/backend/caddy/Caddyfile > /opt/pixelgram/caddy/Caddyfile

echo "==> [7/8] Firewall"
ufw allow 22/tcp || true
ufw allow 80/tcp || true
ufw allow 443/tcp || true
ufw --force enable || true

echo "==> [8/8] Start stack"
cd /opt/pixelgram/docker
docker compose pull
docker compose up -d

echo ""
echo "==================================================="
echo " Backend chalu ho gaya!"
echo " API URL: https://${DOMAIN}"
echo " Studio (admin DB UI): https://${DOMAIN}"
echo "   (user: .env ka DASHBOARD_USERNAME, pass: .env ka DASHBOARD_PASSWORD)"
echo "   Purana tareeka (sirf server ke andar): http://127.0.0.1:8000"
echo " Keys: /opt/pixelgram/docker/keys.generated"
echo " Agle step: backend/README.md padho (migrate + admin)"
echo "==================================================="
