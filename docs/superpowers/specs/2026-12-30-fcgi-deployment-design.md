# FastCGI deployment with java-fcgi-ffm: design

Date: 2026-12-30

## Goal

Run kv2 on the test host, `techtest3.ordoacerbus.com` (SSH alias `nodetest`), as a FastCGI application using [java-fcgi-ffm](https://github.com/edward3h/java-fcgi-ffm), with working Discord sign-in.

This is the _Cheapskate_ deployment stage described in `docs/architecture.md`.

## Constraints

* The host is Dreamhost shared hosting: Ubuntu 24.04, x86_64, glibc 2.39, MySQL 8.0. It only has Java 8, so kv2 must be a GraalVM native binary.
* The development machine has glibc 2.43, so the binary is built in an Ubuntu 24.04 container.
* java-fcgi-ffm is not published to Maven Central.
* `./gradlew run`, the tests and CI must behave as they do now.

## Build

kv2 consumes the library through an opt-in composite build of a sibling checkout (`../java-fcgi-ffm`).

A Gradle property, `fcgi`, turns on:

* `includeBuild("../java-fcgi-ffm")` in `settings.gradle`
* a `runtimeOnly` dependency on `org.ethelred.fcgi:httpserver`
* the GraalVM native-image plugin and the deployment tasks

Without `-Pfcgi`, none of these apply. This matters because the `httpserver` module replaces the JDK's `HttpServer` provider whenever it is on the classpath, and falls back to CGI mode when standard input is not a socket.

No application code is expected to change for the adapter itself: Avaje Jex picks up the provider through the `HttpServer` SPI, and `Jex.port(8080)` is ignored.

kv2 builds with Gradle 9.9.4 and java-fcgi-ffm with 9.6.1. The composite build uses kv2's version, so the first task is to confirm that the library configures under it.

### Native image

The binary is built with GraalVM for Java 25, with `--enable-native-access=ALL-UNNAMED`. Areas that will probably need reachability configuration:

* Liquibase and its changelog files
* MySQL Connector/J and HikariCP
* JTE precompiled templates
* static assets on the classpath: `assets/`, the TeaVM output and webjars
* Avaje Config YAML files
* Nimbus JOSE (JWT)
* HTTPS calls to Discord

Configuration is gathered with the native-image tracing agent where possible and committed under `src/main/resources/META-INF/native-image/`.

## Deployment layout

On the host, under `~/techtest3.ordoacerbus.com/`:

| Path | Contents |
|---|---|
| `public/kv2-bin` | native binary |
| `public/kv2.fcgi` | shell wrapper: reads the secrets file, then `exec`s the binary |
| `public/.htaccess` | routes requests to `kv2.fcgi` |
| `kv2.env` | secrets, mode 600, outside the web root |
| `logs/kv2.log` | application log, outside the web root |

A Gradle task prepares these files and uploads them with `rsync`, without `--delete`. The secrets file is generated from kv2's local `.env`.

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

## Known risks

* **Migrations at startup.** Liquibase runs as each process starts. If the host kills a process mid-migration, the lock in `DATABASECHANGELOGLOCK` has to be cleared by hand. Accepted for this first attempt.
* **Start-up time and process limits.** The host may start several processes and stop idle ones. The first request to a new process pays for dependency injection, the connection pool and the Liquibase check.

## Testing

1. `./gradlew check` without `-Pfcgi` still passes.
2. Run the native binary behind Apache with `mod_fcgid` in Docker, based on `java-fcgi-ffm/docker`, with a MySQL container. Check pages, assets, database reads and writes, and request bodies.
3. Deploy, then check with `curl`: the home page, a stylesheet, a script, a webjar asset, a database-backed page, and that `/dev/login` returns 404.
4. Sign in with Discord in a browser (manual).

## Documentation

Add a deployment section to `README.md` covering `-Pfcgi`, the sibling checkout and the deploy task, and update the Deployment section of `docs/architecture.md`, which still links to `fcgi-with-graal`.

## Prerequisites from the maintainer

* Discord client id and secret in kv2's `.env`
* the redirect URI above added to the Discord application

## Out of scope

* publishing java-fcgi-ffm to Maven Central
* building or deploying from CI
* a production deployment
