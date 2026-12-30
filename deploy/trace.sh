#!/bin/bash
# Record native-image reachability metadata. Needs ./gradlew -Pfcgi fcgiLib fcgiBuilderImage first.
set -euo pipefail
cd "$(dirname "$0")/.."
out=src/main/resources/META-INF/native-image/org.ethelred/kv2
mkdir -p "$out"
compose=(docker compose -f deploy/local/compose.yml)
"${compose[@]}" up -d --wait mysql
DB_URL=jdbc:mysql://localhost:3307/db ./gradlew -q migrateDevDatabase

cp=$(find build/fcgi/lib -name '*.jar' ! -name 'httpserver-*' ! -name 'fcgi-*' -printf '/work/%p:')
base=http://localhost:8080
jar=$(mktemp)
docker run -d --name kv2-trace --network host --user "$(id -u):$(id -g)" -v "$PWD:/work" -w /tmp \
  -e DB_URL=jdbc:mysql://localhost:3307/db -e DB_USERNAME=kv2 -e DB_PASSWORD=12345 \
  -e JWT_SECRET=MTExMTExMTExMTExMTExMTExMTExMTExMTExMTExMTE= \
  kv2-native-builder java "-agentlib:native-image-agent=config-output-dir=/work/$out" \
  -Dkv2.dev.enabled=true -Dlogging.appenders=console \
  -Dkv2.oauth.discord.authorize-url=$base/stub/oauth/authorize \
  -Dkv2.oauth.discord.token-url=$base/stub/oauth/token \
  -Dkv2.oauth.discord.api-base-url=$base/stub/api/v9 \
  -cp "$cp" org.ethelred.kv2.Application >/dev/null
trap 'docker rm -f kv2-trace >/dev/null; rm -f "$jar"' EXIT
curl -sf --retry 30 --retry-delay 1 --retry-connrefused -o /dev/null $base/

status() { curl -s -b "$jar" -c "$jar" -o /dev/null -w "%{http_code} $*\n" "$@"; }

# OAuth through the stub: outbound HTTP client and JSON
state=$(curl -s -c "$jar" -o /dev/null -w '%{redirect_url}' $base/oauth/discord | sed 's/.*state=\([^&]*\).*/\1/')
status "$base/oauth/callback/discord?code=111111111111111111&state=$state"
# Database reads and writes, templates, JSON
status $base/
roster=$(curl -s -b "$jar" -o /dev/null -w '%{redirect_url}' -X POST $base/roster/new)
id=${roster%/edit}
id=${id##*/}
status "$base/roster/$id"
status "$base/roster/$id/edit"
status $base/abc/rosters
status "$base/abc/rosters/$id"
status -H 'Content-Type: application/json' -X PATCH -d '{"body":"traced"}' "$base/abc/rosters/$id"
status -X POST -H 'Content-Type: text/plain' -d '# Traced' $base/abc/rosters
status -X DELETE "$base/abc/rosters/$id"
status $base/roster/does-not-exist
status $base/dev/login
status $base/oauth/logout
docker stop kv2-trace >/dev/null # the agent writes its output on shutdown
