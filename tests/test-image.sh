#!/usr/bin/env bash
# Smoke test for the built image: proves the expected opencode release is
# installed and runnable, and that the toolchain the Dockerfile promises is
# actually present at runtime.
#
# usage: test-image.sh <image> [expected_version] [dockerfile]
# expected_version: when non-empty and not "latest", compare against it;
# otherwise read the pinned ARG OPENCODE_VERSION from the Dockerfile.
set -Eeuo pipefail

IMAGE="${1:?usage: test-image.sh <image> [expected_version] [dockerfile]}"
EXPECTED_ARG="${2:-}"
DOCKERFILE="${3:-Dockerfile}"

if [ -n "${EXPECTED_ARG}" ] && [ "${EXPECTED_ARG}" != "latest" ]; then
    expected="${EXPECTED_ARG}"
else
    expected="$(sed -n 's/^ARG OPENCODE_VERSION=\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\).*/\1/p' "${DOCKERFILE}" | head -1)"
fi
if [ -z "${expected}" ]; then
    echo "No expected OPENCODE_VERSION (arg or pinned in ${DOCKERFILE})" >&2
    exit 1
fi

run() {
    docker run --rm --entrypoint /bin/sh "${IMAGE}" -c "$1"
}

actual="$(run 'opencode --version' | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
if [ "${actual}" != "${expected}" ]; then
    echo "opencode version mismatch: image=${actual} expected=${expected}" >&2
    exit 1
fi
echo "opencode ${actual} matches expected pin"

run 'opencode --help >/dev/null'
echo "opencode --help ok"

for cmd in \
    'node --version' \
    'uv --version' \
    'git --version' \
    'jq --version' \
    'rg --version' \
    'hadolint --version' \
    'shellcheck --version' \
    'docker --version' \
    'docker compose version' \
    'gh --version' \
    'glab --version' \
    'ruff --version'; do
    run "${cmd} >/dev/null"
    echo "${cmd} ok"
done
