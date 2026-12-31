#!/bin/bash
# Migrate, then upload. Argument: the migration classpath. Run via ./gradlew -Pfcgi deployFcgi
set -euo pipefail
cd "$(dirname "$0")/.."
migrate_cp=$1
host=nodetest
site=techtest3.ordoacerbus.com
[[ -f .env.deploy ]] || { echo "Run deploy/init-env.sh first" >&2; exit 1; }
set -a
. ./.env.deploy
set +a

# Migrate through a tunnel; the host cannot run Liquibase (Java 8)
db_host=${DB_URL#jdbc:mysql://}
db_host=${db_host%%/*}
sock=$(mktemp -u)
ssh -fNM -S "$sock" -o ExitOnForwardFailure=yes -L "127.0.0.1:13306:$db_host:3306" "$host"
trap 'ssh -S "$sock" -O exit "$host" 2>/dev/null' EXIT
DB_URL=${DB_URL/$db_host/127.0.0.1:13306} java -cp "$migrate_cp" org.ethelred.kv2.migrate.Migrate

ssh "$host" "cd $site && mkdir -p bin logs public/assets &&
  if [ ! -e htaccess.bak ] && [ -f public/.htaccess ]; then cp public/.htaccess htaccess.bak; fi"
rsync -az --delete build/fcgi/static/assets/ "$host:$site/public/assets/"
rsync -az --chmod=F600 .env.deploy "$host:$site/kv2.env"
rsync -az --chmod=F755 build/fcgi/bin/kv2-bin "$host:$site/bin/kv2-bin"
rsync -az --chmod=F755 deploy/kv2.fcgi "$host:$site/public/kv2.fcgi"
rsync -az --chmod=F644 deploy/htaccess "$host:$site/public/.htaccess"
ssh "$host" "touch $site/public/kv2.fcgi" # makes mod_fcgid restart running processes
