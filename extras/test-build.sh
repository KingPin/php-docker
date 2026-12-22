#!/usr/bin/env bash
set -euo pipefail

# Usage: ./test-build.sh {v1|v2|both} <tag>
# Example: ./test-build.sh v1 8.5-fpm-alpine
# Example: ./test-build.sh v2 8.5-fpm-alpine  (builds as 8.5-fpm-alpine-v2)
# Example: ./test-build.sh both 8.5-fpm-alpine

IMAGE_NAME="php-docker"

show_usage() {
    echo "Usage: $0 {v1|v2|both} <tag>"
    echo ""
    echo "Arguments:"
    echo "  v1|v2|both  - Which Dockerfile variant(s) to build"
    echo "  <tag>       - Base tag (e.g., 8.5-fpm-alpine or 8.3-cli-bookworm or 8.4-fpm-trixie)"
    echo ""
    echo "Examples:"
    echo "  $0 v1 8.5-fpm-alpine           # Builds ${IMAGE_NAME}:8.5-fpm-alpine"
    echo "  $0 v2 8.5-fpm-alpine           # Builds ${IMAGE_NAME}:8.5-fpm-alpine-v2"
    echo "  $0 v2 8.3-fpm-trixie           # Builds ${IMAGE_NAME}:8.3-fpm-trixie-v2"
    echo "  $0 both 8.5-fpm-alpine         # Builds both variants"
    exit 1
}

parse_tag() {
    local tag=$1

    if [[ ! "$tag" =~ ^([0-9]+(\.[0-9]+)?)-(fpm|cli|apache)-(alpine|trixie|bookworm|bullseye)$ ]]; then
        echo "Error: Invalid tag '$tag'. Expected format: <php-version>-<fpm|cli|apache>-<alpine|trixie|bookworm|bullseye>" >&2
        return 1
    fi

    local php_version="${BASH_REMATCH[1]}"
    local variant="${BASH_REMATCH[3]}"
    local baseos="${BASH_REMATCH[4]}"

    if [ "$variant" = "apache" ] && [ "$baseos" = "alpine" ]; then
        echo "Error: Apache variant is not supported on Alpine ('$tag'). Use a Debian base (bookworm/trixie)." >&2
        return 1
    fi

    echo "${php_version}-${variant}-${baseos}|${php_version}|${variant}|${baseos}"
}

build_v1() {
    local tag=$1
    local parsed version phpversion baseos
    parsed=$(parse_tag "$tag")
    IFS='|' read -r version phpversion _ baseos <<< "$parsed"

    echo "Building v1: ${IMAGE_NAME}:${tag}"
    echo "  VERSION=${version}, PHPVERSION=${phpversion}, BASEOS=${baseos}"

    DOCKER_BUILDKIT=1 docker build -f Dockerfile.v1 \
        --build-arg VERSION="${version}" \
        --build-arg PHPVERSION="${phpversion}" \
        --build-arg BASEOS="${baseos}" \
        -t "${IMAGE_NAME}:${tag}" .

    echo "✓ Built ${IMAGE_NAME}:${tag}"
}

build_v2() {
    local tag=$1
    local v2_tag="${tag}-v2"
    local parsed version phpversion php_type baseos
    parsed=$(parse_tag "$tag")
    IFS='|' read -r version phpversion php_type baseos <<< "$parsed"

    if [ "$baseos" = "bookworm" ]; then
        baseos="trixie"
        version="${phpversion}-${php_type}-trixie"
        echo "Note: v2 Debian builds on trixie; building ${v2_tag} from php:${version}"
    fi

    echo "Building v2: ${IMAGE_NAME}:${v2_tag}"
    echo "  VERSION=${version}, PHPVERSION=${phpversion}, BASEOS=${baseos}"
    echo "  Using BuildKit for v2 build"

    DOCKER_BUILDKIT=1 docker build -f Dockerfile.v2 \
        --build-arg VERSION="${version}" \
        --build-arg PHPVERSION="${phpversion}" \
        --build-arg BASEOS="${baseos}" \
        -t "${IMAGE_NAME}:${v2_tag}" .

    echo "✓ Built ${IMAGE_NAME}:${v2_tag}"
}

# Only run CLI dispatch when executed directly (allows sourcing helpers in tests)
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    if [ $# -lt 2 ]; then
        show_usage
    fi

    VARIANT=$1
    TAG=$2

    case "$VARIANT" in
        v1)
            build_v1 "$TAG"
            ;;
        v2)
            build_v2 "$TAG"
            ;;
        both)
            build_v1 "$TAG"
            build_v2 "$TAG"
            ;;
        *)
            echo "Error: Invalid variant '$VARIANT'"
            echo ""
            show_usage
            ;;
    esac

    echo ""
    echo "Build complete!"
fi
