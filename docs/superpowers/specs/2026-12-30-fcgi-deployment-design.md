# FastCGI deployment with java-fcgi-ffm: design

Date: 2026-12-30

## Goal

Run kv2 on the test host, `techtest3.ordoacerbus.com` (SSH alias `nodetest`), as a FastCGI application using [java-fcgi-ffm](https://github.com/edward3h/java-fcgi-ffm), with working Discord sign-in.

This is the _Cheapskate_ deployment stage described in `docs/architecture.md`.

## Constraints

* The host is Dreamhost shared hosting: Ubuntu 24.04, x86_64, glibc 2.39, with a separate MySQL 8.4 server (`mysql.ordoacerbus.com`). It only has Java 8, so kv2 must be a GraalVM native binary.
* The development machine has glibc 2.43, so the binary is built in an Ubuntu 24.04 container.
* java-fcgi-ffm is not published to Maven Central.
* The server must not run database migrations. They are a separate step, run at deployment time.
* Apart from how migrations are run, `./gradlew run`, the tests and CI must behave as they do now.

## Database migrations

This change applies to every environment, not only FastCGI.

* Liquibase moves out of the server into a `migrate` source set in the root project, with its own entry point. It reads `DB_URL`, `DB_USERNAME` and `DB_PASSWORD`, applies the changelog and exits non-zero on failure.
* `DataSourceFactory` only creates the connection pool. `liquibase-core` is no longer a runtime dependency of the server, so it is not in the native binary.
* The changelog stays in `src/main/resources/db/`, where kiwiproc reads it at build time.

| Environment | How migrations run |
|---|---|
| Local development | a `migrateDevDatabase` task, run after `startDevMySQL`; `run` depends on it |
| Tests and UI tests | `MySQLContainerExtension` calls the migration code after starting the container |
| Deployment | the deploy task runs it from the development machine, through an SSH tunnel via `nodetest` |

The host only has Java 8, which cannot run Liquibase, hence the tunnel.

## Build

kv2 consumes the library through an opt-in composite build of a sibling checkout (`../java-fcgi-ffm`).

A Gradle property, `fcgi`, turns on:

* `includeBuild("../java-fcgi-ffm")` in `settings.gradle`
* a `runtimeOnly` dependency on `org.ethelred.fcgi:httpserver`
* the native build and deployment tasks

Without `-Pfcgi`, none of these apply. This matters because the `httpserver` module replaces the JDK's `HttpServer` provider whenever it is on the classpath, and falls back to CGI mode when standard input is not a socket.

No application code is expected to change for the adapter itself: Avaje Jex picks up the provider through the `HttpServer` SPI, and `Jex.port(8080)` is ignored.

kv2 builds with Gradle 9.9.4 and java-fcgi-ffm with 9.6.1. The composite build uses kv2's version, so the first task is to confirm that the library configures under it.

### Native image

The binary is built by running GraalVM's `native-image` (Java 25) directly in the container, without the Gradle plugin, with `--enable-native-access=ALL-UNNAMED`. Areas that will probably need reachability configuration:

* MySQL Connector/J and HikariCP
* JTE precompiled templates
* Avaje Config YAML files
* Nimbus JOSE (JWT)
* HTTPS calls to Discord

Configuration is gathered with the native-image tracing agent where possible and committed under `src/main/resources/META-INF/native-image/`.

## Static files

Apache serves static files; no request for one starts or reaches the FastCGI process.

* A Gradle task collects what `AssetController` serves today into `public/assets/`, keeping the same URLs: `assets/**` from the classpath (the generated stylesheet and the TeaVM script) and the contents of `META-INF/resources/webjars/**`. It copies the same file types: `css`, `js`, `png` and `woff2`.
* `.htaccess` serves existing files directly. A request under `/assets/` for a missing file gets Apache's 404 rather than being passed to kv2.
* Directory listings are off.
* The native binary does not embed these files.
* `AssetController` stays, for `./gradlew run`.

## Deployment layout

On the host, under `~/techtest3.ordoacerbus.com/`:

| Path | Contents |
|---|---|
| `bin/kv2-bin` | native binary, outside the web root so that it cannot be downloaded |
| `public/kv2.fcgi` | shell wrapper: reads the secrets file, then `exec`s the binary |
| `public/.htaccess` | serves static files and routes other requests to `kv2.fcgi` |
| `public/assets/` | static files |
| `kv2.env` | secrets, mode 600, outside the web root |
| `logs/kv2.log` | application log, outside the web root |

A Gradle task builds these files, runs the migrations, and then uploads with `rsync`. Only `public/assets/` is uploaded with `--delete`, so that removed files do not linger; nothing else on the host is deleted. A failed migration stops the deployment before anything is uploaded. Between the migration and the upload the previous binary runs against the new schema, so a change that would break it needs to be split across two deployments. The secrets file is generated from `.env.deploy`, which is separate from `.env` so that `./gradlew run` never picks up the test database.

The existing `public/.htaccess` is copied to `htaccess.bak` beside `public/` before the first upload. Replacing it means the whole site is served by kv2; the example binaries stay in place.

### Configuration

| Setting | Source |
|---|---|
| `DB_URL`, `DB_USERNAME`, `DB_PASSWORD` | the shared test database (credentials as in `java-fcgi-ffm/.env`) |
| `JWT_SECRET` | newly generated for this deployment; Base64, at least 32 bytes decoded |
| `DISCORD_CLIENT_ID`, `DISCORD_CLIENT_SECRET` | the Discord application |
| `DISCORD_REDIRECT_URI` | `https://techtest3.ordoacerbus.com/oauth/callback/discord` |
| log file location | system property passed by the wrapper |

No Avaje profile is set, so `kv2.dev.enabled` stays `false` and the dev login and stub OAuth routes return 404.

kv2 shares the database with the java-fcgi-ffm examples. Before the first deployment, check that no existing table clashes with kv2's tables or Liquibase's `DATABASECHANGELOG` tables.

## Library change

The `httpserver` adapter writes only the first value of each response header, so a second `Set-Cookie` is lost. kv2's OAuth callback sets the session cookie and removes the state cookie in one response. Fix this in java-fcgi-ffm, on its own branch, with a test.

Further library bugs found along the way are fixed the same way.

The adapter also routed only on `SCRIPT_URL`, which Apache does not set for rewriting configured in `.htaccess`. It now falls back to the path of `REQUEST_URI`.

## Known risks

* **Start-up time and process limits.** The host may start several processes and stop idle ones. The first request to a new process pays for dependency injection and the connection pool.

## Testing

1. `./gradlew check` without `-Pfcgi` still passes.
2. Run the native binary behind Apache with `mod_fcgid` in Docker, based on `java-fcgi-ffm/docker`, with a MySQL 8.4 container migrated by the same step. Check pages, that assets are served by Apache without reaching kv2, database reads and writes, and request bodies.
3. Deploy, then check with `curl`: the home page, a stylesheet, a script, a webjar asset, a database-backed page, and that `/dev/login` returns 404.
4. Sign in with Discord in a browser (manual).

## Documentation

Add a deployment section to `README.md` covering migrations, `-Pfcgi`, the sibling checkout and the deploy task, and update the Deployment section of `docs/architecture.md`, which still links to `fcgi-with-graal`.

## Prerequisites from the maintainer

* Discord client id and secret in kv2's `.env`
* the redirect URI above added to the Discord application

## Out of scope

* publishing java-fcgi-ffm to Maven Central
* building or deploying from CI
* a production deployment
