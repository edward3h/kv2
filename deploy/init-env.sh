#!/bin/bash
# Create .env.deploy once, from .env and ../java-fcgi-ffm/.env
set -euo pipefail
cd "$(dirname "$0")/.."
[[ -e .env.deploy ]] && { echo ".env.deploy already exists" >&2; exit 1; }
get() { sed -nE "s/^(export )?$2=//p" "$1" | tail -1 | sed -E "s/^[\"'](.*)[\"']\$/\1/"; }
lib=../java-fcgi-ffm/.env
umask 077
{
  echo "DB_URL='jdbc:mysql://$(get $lib MYSQL_HOST)/$(get $lib MYSQL_DATABASE)?connectTimeout=5000&socketTimeout=10000'"
  echo "DB_USERNAME='$(get $lib MYSQL_USERNAME)'"
  echo "DB_PASSWORD='$(get $lib MYSQL_PASSWORD)'"
  echo "JWT_SECRET='$(openssl rand -base64 32)'"
  echo "DISCORD_CLIENT_ID='$(get .env DISCORD_CLIENT_ID)'"
  echo "DISCORD_CLIENT_SECRET='$(get .env DISCORD_CLIENT_SECRET)'"
  echo "DISCORD_REDIRECT_URI='https://techtest3.ordoacerbus.com/oauth/callback/discord'"
} > .env.deploy
echo "empty values: $(grep -c "=''" .env.deploy || true)"
