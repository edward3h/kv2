# FastCGI Deployment Implementation Plan

> **For agentic workers:** REQUIRED: Use superpowers:subagent-driven-development (if subagents available) or superpowers:executing-plans to implement this plan. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Run kv2 on `techtest3.ordoacerbus.com` as a GraalVM native FastCGI application, with Apache serving static files and migrations run at deployment time.

**Architecture:** An opt-in composite build (`-Pfcgi`) adds java-fcgi-ffm's `httpserver` adapter to the runtime classpath. `native-image` runs in an Ubuntu 24.04 container against the collected jars. A shell script migrates through an SSH tunnel and uploads with `rsync`.

**Tech Stack:** Gradle 9.9.4, GraalVM 25, Avaje Inject/Jex, Liquibase 5, MySQL 8.4, Apache `mod_fcgid`, Docker.

**Spec:** `docs/superpowers/specs/2026-12-30-fcgi-deployment-design.md`

**Repositories:** kv2 (branch `feature/fcgi-deploy`) and the sibling `../java-fcgi-ffm` (Task 1 only). Run commands from the kv2 root unless stated. Do not push either repository unless asked. kv2's pre-commit hook runs the whole build, so commits are slow and need Docker.

## File structure

| File | Responsibility |
|---|---|
| `../java-fcgi-ffm/httpserver/.../FCGIHttpExchange.java` | write every response header value |
| `src/migrate/java/org/ethelred/kv2/migrate/Migrate.java` | apply the changelog; the only Liquibase user |
| `src/main/java/.../data/DataSourceFactory.java` | connection pool only |
| `src/test/java/.../MySQLContainerExtension.java` | migrate the test database |
| `gradle/fcgi.gradle` | adapter dependency, jar collection, native build, static files, deploy task |
| `deploy/native-image.Dockerfile` | GraalVM on Ubuntu 24.04 |
| `deploy/trace.sh` | record reachability metadata |
| `deploy/htaccess`, `deploy/kv2.fcgi` | files installed on the server |
| `deploy/local/` | local Apache + MySQL that mirrors the host layout |
| `deploy/init-env.sh` | create `.env.deploy` once |
| `deploy/deploy.sh` | migrate, then upload |

## Chunk 1: Prerequisite fixes

### Task 1: Send every response header value (java-fcgi-ffm)

**Files:**
- Modify: `../java-fcgi-ffm/httpserver/src/main/java/red/ethel/fcgi/httpserver/FCGIHttpExchange.java` (`sendResponseHeaders`)
- Test: `../java-fcgi-ffm/httpserver/src/test/java/red/ethel/fcgi/httpserver/FCGIHttpsServerTest.java`

- [ ] **Step 1: Branch.** The working tree already has two deleted `.serena` files; leave them alone and never `git add -A`.

```bash
git -C ../java-fcgi-ffm switch -c fix/multiple-header-values
```

- [ ] **Step 2: Add the failing test** to `FCGIHttpsServerTest`:

```java
    @Test
    void everyValueOfARepeatedHeaderIsSent() throws IOException {
        var out = new ByteArrayOutputStream();
        var server = new FCGIHttpsServer();
        server.createContext("/", ex -> {
            ex.getResponseHeaders().add("Set-Cookie", "a=1");
            ex.getResponseHeaders().add("Set-Cookie", "b=2");
            ex.sendResponseHeaders(200, 0);
        });

        server.handle(new FCGIExchange(
                Map.of("SCRIPT_URL", "/", "REQUEST_METHOD", "GET"), new ByteArrayInputStream(new byte[0]), out));

        var lines = out.toString(java.nio.charset.StandardCharsets.UTF_8).toLowerCase(java.util.Locale.ROOT);
        assertThat(lines).contains("set-cookie: a=1\r\n");
        assertThat(lines).contains("set-cookie: b=2\r\n");
    }
```

- [ ] **Step 3: Run it.** `cd ../java-fcgi-ffm && ./gradlew :httpserver:test` — expect FAIL on `set-cookie: b=2`.

- [ ] **Step 4: Fix.** Replace the `responseHeaders.forEach(...)` block with:

```java
        responseHeaders.forEach((k, values) -> values.forEach(v -> {
            try {
                out.write((k + ": " + v + "\r\n").getBytes(StandardCharsets.UTF_8));
            } catch (IOException e) {
                throw new UncheckedIOException(e);
            }
        }));
```

- [ ] **Step 5: Run `./gradlew :httpserver:check`** — expect PASS (`spotlessApply` first if formatting fails).

- [ ] **Step 6: Commit** those two files: `fix: send every value of a repeated response header`.

### Task 2: Fix the Font Awesome asset paths

`application.yml` asks for Font Awesome 7.2.0 but the dependency is 7.3.0, so both stylesheets are 404 today.

**Files:**
- Create: `src/test/java/org/ethelred/kv2/AssetsTest.java`
- Modify: `src/main/resources/application.yml`

- [ ] **Step 1: Write the failing test**

```java
/* (C) Edward Harman and contributors 2026 */
package org.ethelred.kv2;

import static org.junit.jupiter.api.Assertions.assertTrue;

import io.avaje.config.Config;
import org.junit.jupiter.api.Test;

class AssetsTest {

    @Test
    void everyConfiguredAssetExists() {
        check("assets.styles", ".css");
        check("assets.scripts", ".js");
    }

    private void check(String key, String extension) {
        var loader = getClass().getClassLoader();
        for (var name : Config.list().of(key)) {
            var found = loader.getResource("assets/" + name + extension) != null
                    || loader.getResource("META-INF/resources/webjars/" + name + extension) != null;
            assertTrue(found, key + " entry not on the classpath: " + name);
        }
    }
}
```

- [ ] **Step 2:** `./gradlew test --tests org.ethelred.kv2.AssetsTest` — expect FAIL naming `font-awesome/7.2.0/css/fontawesome`.
- [ ] **Step 3:** In `application.yml` change both `font-awesome/7.2.0` entries to `font-awesome/7.3.0`.
- [ ] **Step 4:** Run again — expect PASS.
- [ ] **Step 5: Commit:** `Fix Font Awesome asset version`.

### Task 3: Move migrations out of the server

**Files:**
- Create: `src/migrate/java/org/ethelred/kv2/migrate/Migrate.java`, `src/migrate/java/org/ethelred/kv2/migrate/package-info.java`, `src/test/java/org/ethelred/kv2/data/DataSourceFactoryTest.java`
- Modify: `build.gradle`, `src/main/java/org/ethelred/kv2/data/DataSourceFactory.java`, `src/test/java/org/ethelred/kv2/MySQLContainerExtension.java`

- [ ] **Step 1: Write the failing test.** It uses its own container so no other test has migrated it.

```java
/* (C) Edward Harman and contributors 2026 */
package org.ethelred.kv2.data;

import static org.junit.jupiter.api.Assertions.assertFalse;

import com.zaxxer.hikari.HikariDataSource;
import org.junit.jupiter.api.Test;
import org.testcontainers.containers.MySQLContainer;

class DataSourceFactoryTest {

    @Test
    void creatingTheDataSourceDoesNotMigrate() throws Exception {
        try (var mysql = new MySQLContainer<>("mysql:8.4")) {
            mysql.start();
            record Impl(String url, String driverClassName, String username, String password)
                    implements DataSourceConfig {}
            var config = new Impl(
                    mysql.getJdbcUrl(), "com.mysql.cj.jdbc.Driver", mysql.getUsername(), mysql.getPassword());

            try (var ds = (HikariDataSource) new DataSourceFactory().dataSource(config);
                    var conn = ds.getConnection();
                    var tables = conn.getMetaData().getTables(mysql.getDatabaseName(), null, "%", null)) {
                assertFalse(tables.next(), "no tables should have been created");
            }
        }
    }
}
```

- [ ] **Step 2:** `./gradlew test --tests '*DataSourceFactoryTest'` — expect FAIL "no tables should have been created".

- [ ] **Step 3: Create `Migrate`**

```java
/* (C) Edward Harman and contributors 2026 */
package org.ethelred.kv2.migrate;

import java.sql.DriverManager;
import java.sql.SQLException;
import liquibase.Liquibase;
import liquibase.database.DatabaseFactory;
import liquibase.database.jvm.JdbcConnection;
import liquibase.exception.LiquibaseException;
import liquibase.resource.ClassLoaderResourceAccessor;

/** Applies the database changelog. Run at deployment time, never by the server. */
public final class Migrate {
    private Migrate() {}

    public static void main(String[] args) throws SQLException, LiquibaseException {
        run(require("DB_URL"), require("DB_USERNAME"), require("DB_PASSWORD"));
    }

    public static void run(String url, String username, String password) throws SQLException, LiquibaseException {
        try (var conn = DriverManager.getConnection(url, username, password)) {
            var database = DatabaseFactory.getInstance().findCorrectDatabaseImplementation(new JdbcConnection(conn));
            var liquibase = new Liquibase("db/liquibase-changelog.xml", new ClassLoaderResourceAccessor(), database);
            liquibase.update("");
        }
    }

    private static String require(String name) {
        var value = System.getenv(name);
        if (value == null || value.isEmpty()) {
            throw new IllegalStateException(name + " is not set");
        }
        return value;
    }
}
```

`package-info.java`:

```java
/* (C) Edward Harman and contributors 2026 */
@NullMarked
package org.ethelred.kv2.migrate;

import org.jspecify.annotations.NullMarked;
```

- [ ] **Step 4: Remove the migration from `DataSourceFactory`:** delete `runLiquibase`, its call, the `liquibase.*` imports and the now unused `LOGGER` and SLF4J imports. `dataSource` ends with `return new HikariDataSource(hikari);`.

- [ ] **Step 5: Edit `build.gradle`.** Before the `dependencies` block add:

```groovy
sourceSets {
	migrate
}

configurations {
	migrateCompileOnly.extendsFrom(compileOnly)
	testImplementation.extendsFrom(migrateImplementation)
}
```

Replace `implementation("org.liquibase:liquibase-core:5.0.5")` with:

```groovy
	// Migrations: a separate entry point, not part of the server
	migrateImplementation("org.liquibase:liquibase-core:5.0.5")
	migrateRuntimeOnly("mysql:mysql-connector-java:8.0.33")
	migrateRuntimeOnly("io.jstach.rainbowgum:rainbowgum-slf4j:1.0.1")
	testImplementation(sourceSets.migrate.output)
```

In `testing.suites.uiTest.dependencies` add `implementation(sourceSets.migrate.output)` and `implementation("org.liquibase:liquibase-core:5.0.5")`.

At the end of the file (after `dotenvVars` is defined) add:

```groovy
tasks.register('migrateDevDatabase', JavaExec) {
	group = 'dev'
	description = 'Apply database migrations to the local MySQL'
	dependsOn 'startDevMySQL'
	classpath = sourceSets.migrate.runtimeClasspath + files('src/main/resources')
	mainClass = 'org.ethelred.kv2.migrate.Migrate'
	// an exported DB_URL wins over the default, for the local FastCGI test
	environment(DB_URL: providers.environmentVariable('DB_URL').getOrElse('jdbc:mysql://localhost:3306/db'),
		DB_USERNAME: 'kv2', DB_PASSWORD: '12345')
	environment dotenvVars
}
```

and in `tasks.named('run')` replace `dependsOn 'startDevMySQL'` with `dependsOn 'migrateDevDatabase'`.

- [ ] **Step 6: Migrate the test database.** In `MySQLContainerExtension.beforeAll`, after `container.start();`:

```java
            try {
                Migrate.run(container.getJdbcUrl(), container.getUsername(), container.getPassword());
            } catch (SQLException | LiquibaseException e) {
                throw new IllegalStateException("Test database migration failed", e);
            }
```

Add imports `java.sql.SQLException`, `liquibase.exception.LiquibaseException`, `org.ethelred.kv2.migrate.Migrate`.

- [ ] **Step 7:** `./gradlew spotlessApply check` — expect PASS, including `DataSourceFactoryTest` and the UI test.
- [ ] **Step 8:** `./gradlew migrateDevDatabase` — expect BUILD SUCCESSFUL. Then `./gradlew run`, `curl -sf localhost:8080/` returns the home page, stop the run.
- [ ] **Step 9: Commit:** `Run database migrations as a separate step`.

## Chunk 2: Native FastCGI build

### Task 4: Opt-in composite build and jar collection

**Files:**
- Modify: `settings.gradle`, `build.gradle`
- Create: `gradle/fcgi.gradle`

- [ ] **Step 1:** Append to `settings.gradle`:

```groovy
// -Pfcgi builds against a sibling checkout of https://github.com/edward3h/java-fcgi-ffm
if (providers.gradleProperty('fcgi').present) {
	includeBuild('../java-fcgi-ffm')
}
```

- [ ] **Step 2:** Append to `build.gradle`:

```groovy
if (providers.gradleProperty('fcgi').present) {
	apply from: 'gradle/fcgi.gradle'
}
```

- [ ] **Step 3:** Create `gradle/fcgi.gradle`:

```groovy
// FastCGI packaging; applied only with -Pfcgi

dependencies {
	runtimeOnly('org.ethelred.fcgi:httpserver')
}

tasks.register('fcgiLib', Sync) {
	group = 'fcgi'
	description = 'Collect the runtime classpath for native-image'
	from(tasks.named('jar'))
	from(configurations.runtimeClasspath)
	into(layout.buildDirectory.dir('fcgi/lib'))
}
```

- [ ] **Step 4: Verify both modes.**

```bash
./gradlew -Pfcgi fcgiLib && ls build/fcgi/lib | grep -E '^(httpserver|fcgi)-'
./gradlew dependencies --configuration runtimeClasspath | grep -ciE 'fcgi|liquibase'
```

Expected: the two jars are listed; the second command prints `0`.

- [ ] **Step 5: Commit:** `Add opt-in FastCGI adapter build`.

### Task 5: Local Apache that mirrors the host

**Files:**
- Create: `deploy/htaccess`, `deploy/kv2.fcgi` (mode 755), `deploy/local/Dockerfile`, `deploy/local/apache.conf`, `deploy/local/compose.yml`, `deploy/local/kv2.env`
- Modify: `gradle/fcgi.gradle`

- [ ] **Step 1: `deploy/htaccess`**

```apache
Options -Indexes +ExecCGI
DirectoryIndex kv2.fcgi

RewriteEngine On
RewriteBase /

# Static files belong to Apache: a missing asset is a plain 404, never passed to kv2
RewriteRule ^assets(/|$) - [L]

RewriteCond %{REQUEST_FILENAME} -f
RewriteRule ^ - [L]

RewriteRule ^ kv2.fcgi [L,QSA]
```

- [ ] **Step 2: `deploy/kv2.fcgi`**

```sh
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
```

- [ ] **Step 3: Local environment.** `deploy/local/kv2.env` (throwaway values only):

```sh
DB_URL='jdbc:mysql://mysql:3306/db'
DB_USERNAME='kv2'
DB_PASSWORD='12345'
JWT_SECRET='MTExMTExMTExMTExMTExMTExMTExMTExMTExMTExMTE='
```

`deploy/local/Dockerfile`:

```dockerfile
FROM ubuntu:24.04
RUN apt-get update && apt-get install -y apache2 libapache2-mod-fcgid \
    && rm -rf /var/lib/apt/lists/* && a2enmod fcgid rewrite
COPY apache.conf /etc/apache2/sites-available/000-default.conf
CMD ["apache2ctl", "-D", "FOREGROUND"]
```

`deploy/local/apache.conf`:

```apache
<VirtualHost *:80>
    DocumentRoot /srv/site/public
    <Directory /srv/site/public>
        AllowOverride All
        AddHandler fcgid-script .fcgi
        Require all granted
    </Directory>
    ErrorLog ${APACHE_LOG_DIR}/error.log
    CustomLog ${APACHE_LOG_DIR}/access.log combined
</VirtualHost>
```

`deploy/local/compose.yml`:

```yaml
name: kv2-fcgi
services:
  mysql:
    image: mysql:8.4
    environment:
      MYSQL_ROOT_PASSWORD: root
      MYSQL_DATABASE: db
      MYSQL_USER: kv2
      MYSQL_PASSWORD: "12345"
    ports: ["127.0.0.1:3307:3306"]
    healthcheck:
      test: ["CMD", "mysqladmin", "ping", "-h", "127.0.0.1", "-ukv2", "-p12345"]
      interval: 2s
      retries: 30
      start_period: 30s
  apache:
    build: .
    ports: ["127.0.0.1:8088:80"]
    volumes: ["../../build/fcgi/site:/srv/site"]
    depends_on:
      mysql: {condition: service_healthy}
```

- [ ] **Step 4: Add the static file and site tasks** to `gradle/fcgi.gradle`:

```groovy
def staticTypes = ['css', 'js', 'png', 'woff2']

tasks.register('fcgiStatic', Sync) {
	group = 'fcgi'
	description = 'Collect the files Apache serves under /assets/'
	dependsOn(configurations.runtimeClasspath)
	from({ configurations.runtimeClasspath.files.findAll { it.name.endsWith('.jar') }.collect { zipTree(it) } }) {
		staticTypes.each {
			include "assets/**/*.$it"
			include "META-INF/resources/webjars/**/*.$it"
		}
		eachFile {
			path = path.replaceFirst('^(assets|META-INF/resources/webjars)/', '')
		}
		includeEmptyDirs = false
	}
	duplicatesStrategy = DuplicatesStrategy.EXCLUDE
	into(layout.buildDirectory.dir('fcgi/static/assets'))
}

tasks.register('fcgiSite', Sync) {
	group = 'fcgi'
	description = 'Assemble the host layout for the local Apache test'
	from(layout.buildDirectory.dir('fcgi/static')) { into 'public' }
	from('deploy/htaccess') { into 'public'; rename { '.htaccess' } }
	from('deploy/kv2.fcgi') { into 'public'; filePermissions { unix('rwxr-xr-x') } }
	from('deploy/local/kv2.env')
	from(layout.buildDirectory.file('fcgi/bin/kv2-bin')) { into 'bin'; filePermissions { unix('rwxr-xr-x') } }
	into(layout.buildDirectory.dir('fcgi/site'))
	dependsOn('fcgiStatic')
	doLast {
		def logs = layout.buildDirectory.dir('fcgi/site/logs').get().asFile
		logs.mkdirs()
		logs.setWritable(true, false) // Apache runs as www-data
	}
}
```

- [ ] **Step 5:** `./gradlew -Pfcgi fcgiSite && find build/fcgi/site/public -type f` — expect `assets/style.css`, `assets/editor.js`, `assets/font-awesome/7.3.0/css/solid.css`, `assets/codemirror/6.65.7/lib/codemirror.js`, `.htaccess`, `kv2.fcgi`, and no `.java` files.
- [ ] **Step 6: Commit:** `Add FastCGI server files and local Apache environment`.

### Task 6: Native image

**Files:**
- Create: `deploy/native-image.Dockerfile`, `deploy/trace.sh` (mode 755), `src/main/resources/META-INF/native-image/org.ethelred/kv2/reachability-metadata.json` (generated)
- Modify: `gradle/fcgi.gradle`

- [ ] **Step 1: `deploy/native-image.Dockerfile`**

```dockerfile
FROM ubuntu:24.04
RUN apt-get update && apt-get install -y build-essential zlib1g-dev curl ca-certificates \
    && rm -rf /var/lib/apt/lists/*
RUN mkdir /opt/graalvm && curl -fsSL \
    https://github.com/graalvm/graalvm-ce-builds/releases/download/jdk-25.0.2/graalvm-community-jdk-25.0.2_linux-x64_bin.tar.gz \
    | tar -xz -C /opt/graalvm --strip-components=1
ENV PATH=/opt/graalvm/bin:$PATH
```

- [ ] **Step 2: Add build tasks** to `gradle/fcgi.gradle`:

```groovy
tasks.register('fcgiBuilderImage', Exec) {
	group = 'fcgi'
	commandLine 'docker', 'build', '-t', 'kv2-native-builder', '-f', 'deploy/native-image.Dockerfile', 'deploy'
}

tasks.register('fcgiNativeImage', Exec) {
	group = 'fcgi'
	description = 'Build build/fcgi/bin/kv2-bin on Ubuntu 24.04'
	dependsOn('fcgiLib', 'fcgiBuilderImage')
	inputs.dir(layout.buildDirectory.dir('fcgi/lib'))
	outputs.file(layout.buildDirectory.file('fcgi/bin/kv2-bin'))
	def uid = providers.exec { commandLine 'id', '-u' }.standardOutput.asText.get().trim()
	def gid = providers.exec { commandLine 'id', '-g' }.standardOutput.asText.get().trim()
	commandLine 'docker', 'run', '--rm', '--user', "$uid:$gid",
		'-v', "${layout.buildDirectory.dir('fcgi').get().asFile}:/work", '-w', '/work',
		'kv2-native-builder', 'native-image',
		'--no-fallback', '--enable-native-access=ALL-UNNAMED', '--enable-url-protocols=http,https',
		'-H:+ReportExceptionStackTraces',
		'-Djava.library.path=/usr/lib64:/lib64:/lib:/usr/lib:/usr/lib/x86_64-linux-gnu',
		'-Dcom.zaxxer.hikari.useReflectionProxyFactory=true',
		'-cp', 'lib/*', '-o', 'bin/kv2-bin', 'org.ethelred.kv2.Application'
}

tasks.named('fcgiSite') { dependsOn('fcgiNativeImage') }
```

- [ ] **Step 3: `deploy/trace.sh`** runs the server on the JVM with the tracing agent and exercises it. The adapter jars are left out so that the JDK server listens on port 8080. No `/assets/` URL is requested, so assets are not embedded.

```bash
#!/bin/bash
# Record native-image reachability metadata. Needs ./gradlew -Pfcgi fcgiLib fcgiBuilderImage first.
set -euo pipefail
cd "$(dirname "$0")/.."
out=src/main/resources/META-INF/native-image/org.ethelred/kv2
mkdir -p "$out"
compose=(docker compose -f deploy/local/compose.yml)
"${compose[@]}" up -d --wait mysql
DB_URL=jdbc:mysql://localhost:3307/db DB_USERNAME=kv2 DB_PASSWORD=12345 ./gradlew -q migrateDevDatabase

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
  -cp "$cp" org.ethelred.kv2.Application
trap 'docker rm -f kv2-trace >/dev/null; rm -f "$jar"' EXIT
curl -sf --retry 30 --retry-delay 1 --retry-connrefused -o /dev/null $base/

# OAuth through the stub: outbound HTTP client and JSON
state=$(curl -s -c "$jar" -o /dev/null -w '%{redirect_url}' $base/oauth/discord | sed 's/.*state=\([^&]*\).*/\1/')
curl -sf -b "$jar" -c "$jar" -o /dev/null "$base/oauth/callback/discord?code=111111111111111111&state=$state"
# Database reads and writes, templates, JSON
curl -sf -b "$jar" -o /dev/null $base/
roster=$(curl -sf -b "$jar" -o /dev/null -w '%{redirect_url}' -X POST $base/roster/new)
id=${roster%/edit}
id=${id##*/}
curl -sf -b "$jar" -o /dev/null "$base/roster/$id"
curl -sf -b "$jar" -o /dev/null "$base/roster/$id/edit"
curl -sf -b "$jar" $base/abc/rosters
curl -sf -b "$jar" "$base/abc/rosters/$id"
curl -sf -b "$jar" -H 'Content-Type: application/json' -X PATCH -d '{"title":"traced"}' "$base/abc/rosters/$id"
curl -sf -b "$jar" -X DELETE "$base/abc/rosters/$id"
curl -s -o /dev/null $base/roster/does-not-exist
curl -s -o /dev/null $base/logout
docker stop kv2-trace >/dev/null # the agent writes its output on shutdown
```

Before running, check the request body `updateRosterFields` accepts and the redirect `newRoster` issues (`src/main/java/org/ethelred/kv2/controllers/`), and adjust those two lines if they differ.

- [ ] **Step 4:** `./gradlew -Pfcgi fcgiLib fcgiBuilderImage && deploy/trace.sh` — expect exit 0 and a non-empty `reachability-metadata.json`. Read the file: it must include `application.yml` and no `assets/` entries. It needs no `db/**` entries: the server does not read the changelog.
- [ ] **Step 5:** `./gradlew -Pfcgi fcgiNativeImage fcgiSite` — expect `build/fcgi/bin/kv2-bin`.
- [ ] **Step 6:** Start Apache against a migrated database:

```bash
docker compose -f deploy/local/compose.yml up -d --wait mysql
DB_URL=jdbc:mysql://localhost:3307/db ./gradlew migrateDevDatabase
docker compose -f deploy/local/compose.yml up -d --build --wait
curl -si localhost:8088/ | head -20
```

Expected: `200` and the home page. On failure read `build/fcgi/site/logs/kv2.log` and `docker compose -f deploy/local/compose.yml exec apache cat /var/log/apache2/error.log`. Use @superpowers:systematic-debugging. A missing class or resource is fixed by extending the trace; a library bug is fixed in java-fcgi-ffm with a test, as in Task 1.

- [ ] **Step 7: Check behaviour through Apache.**

```bash
base=localhost:8088
for p in assets/style.css assets/editor.js assets/font-awesome/7.3.0/css/solid.css; do
  curl -so /dev/null -w "%{http_code} $p\n" $base/$p
done
curl -so /dev/null -w '%{http_code}\n' $base/assets/missing.css   # 404
curl -so /dev/null -w '%{http_code}\n' $base/assets/              # 403
curl -so /dev/null -w '%{http_code}\n' $base/dev/login            # 404
curl -so /dev/null -w '%{http_code}\n' "$base/abc/rosters"
grep -c getAsset build/fcgi/site/logs/kv2.log                     # 0
```

Expected: three `200`s, then the codes in the comments; `abc/rosters` matches what `./gradlew run` returns for a signed-out request.

Signed-in writes cannot use dev login here. Make a session by restarting with `-Dkv2.dev.enabled=true` added temporarily to `build/fcgi/site/public/kv2.fcgi`, post to `/dev/login`, create and edit a roster (this exercises request bodies), then rebuild the site with `./gradlew -Pfcgi fcgiSite` to remove the flag.

- [ ] **Step 8:** `docker compose -f deploy/local/compose.yml down -v`, then **commit:** `Build kv2 as a native FastCGI binary`.

## Chunk 3: Deployment

### Task 7: Deploy script

**Files:**
- Create: `deploy/init-env.sh`, `deploy/deploy.sh` (both mode 755)
- Modify: `gradle/fcgi.gradle`, `.gitignore`, the spec

- [ ] **Step 1:** Add `.env.deploy` to `.gitignore`. It is separate from `.env` so that `./gradlew run` never picks up the test database. Update the spec's "Deployment layout" paragraph to say the secrets file is generated from `.env.deploy`, and "Native image" to say `native-image` runs directly in the container, without the Gradle plugin.

- [ ] **Step 2: `deploy/init-env.sh`** (never prints a value)

```bash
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
grep -c "=''" .env.deploy | sed 's/^/empty values: /'
```

- [ ] **Step 3: `deploy/deploy.sh`**

```bash
#!/bin/bash
# Migrate, then upload. Arguments: the migration classpath. Run via ./gradlew -Pfcgi deployFcgi
set -euo pipefail
cd "$(dirname "$0")/.."
migrate_cp=$1
host=nodetest
site=techtest3.ordoacerbus.com
[[ -f .env.deploy ]] || { echo "Run deploy/init-env.sh first" >&2; exit 1; }
set -a; . ./.env.deploy; set +a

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
```

- [ ] **Step 4: Add the task** to `gradle/fcgi.gradle`:

```groovy
tasks.register('deployFcgi', Exec) {
	group = 'fcgi'
	description = 'Migrate the database and upload kv2 to the test host'
	dependsOn('fcgiNativeImage', 'fcgiStatic', 'migrateClasses')
	commandLine 'deploy/deploy.sh',
		(sourceSets.migrate.runtimeClasspath + files('src/main/resources')).asPath
}
```

- [ ] **Step 5:** `bash -n deploy/init-env.sh deploy/deploy.sh` and `./gradlew -Pfcgi deployFcgi --dry-run` — expect no errors.
- [ ] **Step 6: Commit:** `Add FastCGI deploy task`. Confirm `.env.deploy` is not staged.

### Task 8: Deploy and verify

**This changes the live test site. Confirm with the maintainer before Step 4.**

- [ ] **Step 1:** `deploy/init-env.sh` — expect `empty values: 0`.
- [ ] **Step 2: Check for table clashes** (read-only):

```bash
( . ./.env.deploy; db=${DB_URL#jdbc:mysql://}; h=${db%%/*}; n=${db#*/}; n=${n%%\?*}
  printf "MYSQL_PWD='%s' mysql -h '%s' -u '%s' '%s' -e 'show tables'\n" "$DB_PASSWORD" "$h" "$DB_USERNAME" "$n" \
  | ssh nodetest bash -s )
```

Compare with the tables created by `src/main/resources/db/changelog/` and with `DATABASECHANGELOG*`. If any clash, stop and ask.

- [ ] **Step 3:** Ask the maintainer to confirm that `https://techtest3.ordoacerbus.com/oauth/callback/discord` is a redirect in the Discord application.
- [ ] **Step 4:** `./gradlew -Pfcgi deployFcgi` — expect BUILD SUCCESSFUL.
- [ ] **Step 5: Verify.** Repeat the loop and status checks from Task 6 Step 7 with `base=https://techtest3.ordoacerbus.com`, and:

```bash
curl -s $base/ | grep -o 'assets/[^"]*'
curl -si $base/oauth/discord | grep -iE '^(HTTP|location|set-cookie)'
curl -so /dev/null -w '%{http_code}\n' $base/kv2.env   # must not return the secrets
ssh nodetest 'tail -50 techtest3.ordoacerbus.com/logs/kv2.log'
```

`kv2.env` is outside `public/`, so that request reaches kv2 and returns its 404.

- [ ] **Step 6:** Ask the maintainer to sign in with Discord in a browser and create a roster.

To roll back the site: `ssh nodetest 'cp techtest3.ordoacerbus.com/htaccess.bak techtest3.ordoacerbus.com/public/.htaccess'`. Database migrations are not rolled back.

### Task 9: Documentation

**Files:** Modify `README.md`, `docs/architecture.md`

- [ ] **Step 1: README.** Under "Running", say that `./gradlew run` migrates first, and that `./gradlew migrateDevDatabase` does it alone. Add:

```markdown
### Deploying (FastCGI)

The test deployment runs kv2 as a native FastCGI binary behind Apache, using
[java-fcgi-ffm](https://github.com/edward3h/java-fcgi-ffm) checked out beside this repository.
You need Docker and SSH access to the host as `nodetest`.

1. Run `deploy/init-env.sh` once to create `.env.deploy`.
2. Run `./gradlew -Pfcgi deployFcgi`. It builds the binary, migrates the database, then uploads.

Apache serves `/assets/`; everything else goes to kv2. To test locally, run
`./gradlew -Pfcgi fcgiSite` and `docker compose -f deploy/local/compose.yml up -d --build --wait`,
migrate with `DB_URL=jdbc:mysql://localhost:3307/db ./gradlew migrateDevDatabase`, and open
http://localhost:8088. After changing dependencies or reflection use, run `deploy/trace.sh`.
```

- [ ] **Step 2: `docs/architecture.md`.** Replace the `fcgi-with-graal` link with `[java-fcgi-ffm](https://github.com/edward3h/java-fcgi-ffm)`, and state that migrations run at deployment time and Apache serves static files.
- [ ] **Step 3:** `./gradlew check` (without `-Pfcgi`) — expect PASS.
- [ ] **Step 4: Commit:** `Document FastCGI deployment`.
