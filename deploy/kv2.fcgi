#!/bin/sh
# Layout: <site>/public/kv2.fcgi, <site>/bin/kv2-bin, <site>/kv2.env, <site>/logs/
site=$(cd "$(dirname "$0")/.." && pwd)
set -a
. "$site/kv2.env"
set +a
exec "$site/bin/kv2-bin" \
  -Dlogging.appenders=file \
  -Dlogging.file.name="$site/logs/kv2.log" \
  -Dlogging.level=INFO
