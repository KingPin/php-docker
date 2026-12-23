# CI/CD & Publishing

Information about the automated build, test, and publishing pipeline.

## Overview

This repository uses GitHub Actions to build, test, scan, and publish multi-architecture Docker images.

### Pipeline Behavior

- **Pull requests**: Build and smoke-test `amd64` only for newest + oldest PHP (`8.5` and `8.3`); no publishing.
- **`workflow_dispatch` (default `publish: false`)**: Build and smoke-test native `amd64` + `arm64` across all active versions (`8.5`, `8.4`, `8.3`); no publishing.
- **`push` to `main`, weekly schedule (Tuesday 03:00 UTC), or `workflow_dispatch` with `publish: true` on `main`**: Build `amd64`, `arm64`, and `arm/v7`, smoke-test native runners (`amd64` + `arm64`), scan `amd64` with Trivy, stage per-arch digests on GHCR, and assemble final multi-arch manifests on all three registries.

## Workflow: `docker-ci.yml`

The unified workflow handles both v1 and v2 variants across three jobs: `setup`, `build`, and `publish-merge`.

### 1. `setup`

- Emits two flat JSON matrices (`build_matrix` and `publish_matrix`) from `FULL_VERSIONS` (`["8.5","8.4","8.3"]`), skipping `apache` on `alpine` and `v2` on `bookworm`, plus explicit `v2`/`trixie` rows.
- Computes `should_publish` (`true` only on `refs/heads/main` for `push`, `schedule`, or `workflow_dispatch` with `publish: true`).
- Resolves the latest non-draft, non-prerelease `s6-overlay` `v3.*` release tag from GitHub.

### 2. `build`

Runs with `strategy.fail-fast: false` across every `(variant, php-version, php-type, php-base, arch)` combination:

- `amd64` runs on `ubuntu-latest`, `arm64` runs natively on `ubuntu-24.04-arm`, and `arm/v7` runs on `ubuntu-latest` with QEMU.
- Configures `mirror.gcr.io` as a BuildKit mirror for `docker.io` (with automatic per-blob fallback to Docker Hub on cache misses).
- On native runners (`!matrix.qemu`, i.e., `amd64` and `arm64`), builds with `load: true` and runs smoke tests:
  - PHP version check and clean startup (fails on any `stderr` / `PHP Startup` warning).
  - Exact check for all 32 core extensions (`json` + 31 installed + `Zend OPcache`), `mcrypt` present on `8.3`–`8.5` and omitted on `8.6+`, `composer --version`, and `extras/php_test.php`.
  - Writable directory checks (`/tmp`, `/var/www`, `/var/www/html`).
  - v2 runtime checks: `s6-overlay` files, `PHP_MEMORY_LIMIT=512M` applied via `cont-init`, `--user 1000:1000` on `cli-v2`, and detached `fpm`/`apache` daemon check verifying the process starts under s6 and inherits container env vars (`APP_ENV_CHECK`).
  - `php-fpm --version` (for FPM) and `apache2 -v` (for Apache).
- On `amd64`, runs a **report-only** Trivy scan (`aquasecurity/trivy-action@v0.36.0`, `exit-code: '0'`, `ignore-unfixed: true`) and uploads SARIF results to the GitHub Security tab.
- When `should_publish == 'true'`, pushes the per-arch image by digest to GHCR staging (`ghcr.io/kingpin/php-docker`) with provenance and SBOM, and uploads the digest as an artifact.

### 3. `publish-merge`

Runs when `should_publish == 'true'` with `!cancelled() && needs.setup.result == 'success'`, so a single flaky build leg does not block unrelated tuples:

- Downloads per-arch digest artifacts for each tuple and refuses to publish unless `DIGEST_COUNT >= arch_count` (preventing partial-arch manifests).
- Uses `docker buildx imagetools create` to publish final multi-arch manifests (plus `:bookworm-v2` compatibility aliases for `v2`/`trixie`) to:
  - Docker Hub: `docker.io/kingpin/php-docker`
  - GitHub Container Registry: `ghcr.io/kingpin/php-docker`
  - Quay.io: `quay.io/kingpinx1/php-docker`
- Runs `docker buildx imagetools inspect` on every published `(registry, tag)` pair.

## Supporting Workflows

- **`auto-rerun-flakes.yml`**: Triggers via `workflow_run` when `Docker CI (v1 + v2)` finishes with `failure` and `run_attempt < 3`. Skips auto-rerun when more than 10 jobs failed (systemic outage guard); otherwise calls `gh run rerun --failed` to retry only failed jobs.
- **`ghcr-prune.yml`**: Weekly (Wednesday 05:00 UTC) cleanup of untagged GHCR staging digests older than 28 days via `dataaxiom/ghcr-cleanup-action@v1` (supports `workflow_dispatch` `dry-run`).
- **`docs-ci.yml`**: Runs `markdownlint-cli2-action` (blocking) and `markdown-link-check` (`continue-on-error: true`, non-blocking) on Markdown changes.

## Required Secrets

To enable publishing, configure these GitHub repository secrets:

| Secret               | Description                 | Used For                  |
|----------------------|-----------------------------|---------------------------|
| `DOCKERHUB_USERNAME` | Docker Hub username         | Docker Hub login          |
| `DOCKERHUB_TOKEN`    | Docker Hub access token     | Docker Hub authentication |
| `QUAY_USERNAME`      | Quay.io username            | Quay.io login             |
| `QUAY_ROBOT_TOKEN`   | Quay.io robot account token | Quay.io authentication    |

**Note:** `GITHUB_TOKEN` is automatically provided by GitHub Actions for GHCR.

## Branch Protection

**Recommended settings for `main` branch:**

1. **Require pull request reviews**: At least 1 approval.
2. **Require status checks**: Require the `setup` job (and note that matrix `build` job names include variant/version/type/base/arch — do **not** require a nonexistent `build-and-test` check).
3. **Require branches to be up to date**: Enable.
4. **Restrict who can push**: Limit to maintainers.

## Tag Management

Published tags follow this format:

**v1:** `{php-version}-{type}-{os}`  
**v2:** `{php-version}-{type}-{os}-v2` (with `{php-version}-{type}-bookworm-v2` aliased to the Trixie-built manifest)

Examples:
- `8.5-fpm-alpine` (v1)
- `8.5-fpm-alpine-v2` (v2)
- `8.3-cli-bookworm` (v1)
- `8.3-cli-bookworm-v2` (v2)

No `:latest` tag is currently published to avoid ambiguity.

## Cache Strategy

The workflow uses per-arch BuildKit GitHub Actions cache scopes:

```yaml
cache-from: type=gha,scope=${{ steps.vars.outputs.CACHE_SCOPE }}
cache-to: type=gha,mode=max,scope=${{ steps.vars.outputs.CACHE_SCOPE }}
```

## Security Scanning

`amd64` images are scanned with Trivy (report-only; does not block PRs or publishing):

```yaml
- uses: aquasecurity/trivy-action@v0.36.0
  with:
    scan-type: image
    format: 'sarif'
    severity: 'CRITICAL,HIGH'
    ignore-unfixed: true
    exit-code: '0'
```

Results appear in the GitHub **Security** tab under Code scanning alerts.

## Monitoring Builds

- View workflow runs under the repository **Actions** tab → **Docker CI (v1 + v2)**.
- README badge: `https://img.shields.io/github/actions/workflow/status/kingpin/php-docker/docker-ci.yml?branch=main`.

## Additional Resources

- [GitHub Actions documentation](https://docs.github.com/en/actions)
- [Docker build-push-action](https://github.com/docker/build-push-action)
- [Trivy scanner](https://github.com/aquasecurity/trivy)
- [GitHub SARIF support](https://docs.github.com/en/code-security/code-scanning/integrating-with-code-scanning/sarif-support-for-code-scanning)
