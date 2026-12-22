# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Multi-architecture PHP Docker image builder. Two parallel Dockerfile variants (v1 and v2) produce images for PHP 8.3, 8.4, 8.5 across alpine/bookworm (v1) and alpine/trixie (v2), with fpm, cli, and apache types (apache only on Debian — not Alpine). Published to Docker Hub, GHCR, and Quay.io. PHP 8.6 is deferred until upstream PECL extensions (`redis`, `memcached`, `imagick`, `imap`, `yaml`) tag PHP 8.6-compatible releases.

Deprecation policy: PHP versions are removed from the build matrix when upstream security support ends ([php.net schedule](https://www.php.net/supported-versions.php)). PHP 8.3 is scheduled for removal after 2027-12-31.

## Local Build Commands

```bash
# Build a single image locally
./extras/test-build.sh v1 8.5-fpm-alpine
./extras/test-build.sh v2 8.5-fpm-alpine    # tags as php-docker:8.5-fpm-alpine-v2
./extras/test-build.sh both 8.5-fpm-alpine   # builds both variants

# Both Dockerfiles require BuildKit (test-build.sh sets DOCKER_BUILDKIT=1 automatically)

# Smoke test installed extensions (php_test.php is not baked into the image — bind-mount it)
docker run --rm -v "$(pwd)/extras/php_test.php:/app/php_test.php:ro" \
  php-docker:8.5-fpm-alpine php /app/php_test.php
```

Tag format: `<php-version>-<type>-<baseos>` (e.g., `8.4-cli-trixie`, `8.3-fpm-bookworm`).

Build args used by both Dockerfiles: `VERSION`, `PHPVERSION`, `BASEOS`.

## CI/CD

Primary workflow: `.github/workflows/docker-ci.yml` — runs on push to main, PRs, weekly schedule (Tuesday 3 AM UTC), and `workflow_dispatch`. Uses a build matrix across all variant/version/type/base combinations with `fail-fast: false`.

Key matrix rules:
- v1 uses bookworm for Debian; v2 uses trixie
- No apache type on alpine
- Multi-arch production builds: linux/amd64, linux/arm64, linux/arm/v7
- PR fast-path tests only newest + oldest PHP versions (currently 8.5 + 8.3); push/schedule runs the full matrix

Trigger filtering: `docker-ci.yml` uses an **include-list** under `on.push.paths` and `on.pull_request.paths` (currently `Dockerfile.v1`, `Dockerfile.v2`, `s6-overlay/**`, `extras/retry.sh`, `extras/php_test.php`, `.github/workflows/docker-ci.yml`) so unrelated changes (other workflows, docs) don't fire the full matrix. When adding any file that affects the built image or build pipeline (new Dockerfile, file COPYed in by a Dockerfile, s6 service script, smoke test, etc.), add it to BOTH the `push` and `pull_request` `paths:` blocks in the same commit.

## Architecture: v1 vs v2

**v1 (Dockerfile.v1)**: Simple single-stage build. No init system. Base images are Docker Hub official images (`php:<tag>`). Requires BuildKit (`COPY --chmod`, `RUN --mount=type=cache`). Suited for single-process containers.

**v2 (Dockerfile.v2)**: s6-overlay v3 for process supervision (CI resolves the latest non-draft, non-prerelease `v3.*` release from GitHub; `Dockerfile.v2` verifies `.sha256` checksums and extracts `s6-overlay-symlinks-noarch.tar.xz`; default is currently `v3.2.1.0`). OCI labels. Requires BuildKit. Production multi-process workloads.

Both delegate extension build/runtime library dependencies and cleanup to `install-php-extensions` (with `retry 3`), install image optimization tools (gifsicle, jpegoptim, optipng, pngquant, etc.), include Composer, and omit `mcrypt` on PHP 8.6+ (kept on 8.3–8.5).

## s6-overlay (v2 only)

- `s6-overlay/cont-init.d/10-php-config` — uses `#!/command/with-contenv sh`, applies PHP config from `PHP_*` env vars (with defaults), and skips gracefully when `/usr/local/etc/php/conf.d` is not writable (so `--user 1000:1000` works on `cli-v2`)
- `s6-overlay/services.d/php/run` — uses `#!/command/with-contenv sh`, auto-detects and starts `php-fpm -F`, `apache2-foreground`, or `exec sleep infinity` for cli with full container env preserved
- `s6-overlay/services.d/php/finish` — preserves clean exits (`0`) and normal `SIGTERM`/`SIGQUIT` stops, and calls `/run/s6/basedir/bin/halt` with the daemon exit code on unexpected crashes

## Platform-Specific Gotchas

- ARM/v7: GD built without AVIF support (`IPE_GD_WITHOUTAVIF=1`, no AV1 on armv7)
- BuildKit cache mounts: both Dockerfiles temporarily move `/etc/apt/apt.conf.d/docker-clean` aside during the cached `RUN` and restore it afterwards so `.deb` caching works; Alpine skips `apk update` and uses `--no-cache` directly
- CI pulls base images through `mirror.gcr.io`, configured as a BuildKit registry mirror for `docker.io` in `docker-ci.yml`. Docker Hub and ECR Public both return 429s to the matrix's anonymous pull burst. Don't put `mirror.gcr.io` in `FROM` directly: it lazily caches blobs and returns "not found" on a miss, and only the mirror config falls back to Docker Hub
- `install-php-extensions` download and execution both use `retry 3` with backoff
- `php:8.6+` omits PEAR/PECL; both Dockerfiles pre-bootstrap it and fall back to `pear/pearweb_phars` on GitHub if `pear.php.net/install-pear-nozlib.phar` serves an empty response
- `vips` PECL C extension (`php-vips-ext` 1.x) is archived and fails to build against Alpine 3.25+'s `libvips` (removed `vips_snprintf`); images ship PHP's bundled `ffi` extension + OS `libvips` (`jcupitt/vips` v2+ stack) instead

## Documentation Checks

`docs-ci.yml` validates markdown links on changes to `**.md` or `docs/**`. Config in `.github/markdown-link-check-config.json`.
