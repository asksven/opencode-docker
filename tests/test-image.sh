#!/usr/bin/env bash
# Smoke test for the built image: proves the expected opencode release is
# installed and runnable, that the toolchain the Dockerfile promises is
# actually present and usable at runtime (as the unprivileged runtime user),
# that the image metadata matches the contract, and that the server CMD
# actually starts and answers HTTP.
#
# usage: test-image.sh <image> [expected_version] [dockerfile]
# expected_version: when non-empty and not "latest", compare against it;
# otherwise read the pinned ARG OPENCODE_VERSION from the Dockerfile.
set -Eeuo pipefail

IMAGE="${1:?usage: test-image.sh <image> [expected_version] [dockerfile]}"
EXPECTED_ARG="${2:-}"
DOCKERFILE="${3:-Dockerfile}"

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

dockerfile_arg() {
    sed -n "s/^ARG ${1}=\([0-9][0-9A-Za-z._-]*\).*/\1/p" "${DOCKERFILE}" | head -1
}

if [ -n "${EXPECTED_ARG}" ] && [ "${EXPECTED_ARG}" != "latest" ]; then
    expected="${EXPECTED_ARG}"
else
    expected="$(dockerfile_arg OPENCODE_VERSION)"
fi
if [ -z "${expected}" ]; then
    fail "No expected OPENCODE_VERSION (arg or pinned in ${DOCKERFILE})"
fi

run() {
    docker run --rm --entrypoint /bin/sh "${IMAGE}" -c "$1"
}

# Run as the runtime identity through the real entrypoint (PUID/PGID remap).
run_user() {
    docker run --rm -e PUID=12345 -e PGID=12345 \
        --entrypoint /usr/local/bin/entrypoint.sh "${IMAGE}" /bin/sh -c "$1"
}

# --- 1. pinned versions -----------------------------------------------------
actual="$(run 'opencode --version' | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
if [ "${actual}" != "${expected}" ]; then
    fail "opencode version mismatch: image=${actual} expected=${expected}"
fi
echo "opencode ${actual} matches expected pin"

run 'opencode --help >/dev/null 2>&1'
run 'opencode serve --help >/dev/null 2>&1'
echo "opencode --help / serve --help ok"

node_expected="$(sed -n 's/^FROM node:\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)[-A-Za-z0-9._]*.*/\1/p' "${DOCKERFILE}" | head -1)"
if [ -n "${node_expected}" ]; then
    node_actual="$(run 'node --version' | tr -d 'v[:space:]')"
    [ "${node_actual}" = "${node_expected}" ] || fail "node version mismatch: image=${node_actual} expected=${node_expected}"
    echo "node ${node_actual} matches base image tag"
fi

uv_expected="$(dockerfile_arg UV_VERSION)"
if [ -n "${uv_expected}" ]; then
    run "uv --version | grep -qF 'uv ${uv_expected}'" || fail "uv version mismatch (expected ${uv_expected})"
    echo "uv ${uv_expected} matches ARG UV_VERSION"
fi

py_expected="$(dockerfile_arg PYTHON_VERSION)"
if [ -n "${py_expected}" ]; then
    py_bin="$(run "uv python find '${py_expected}'")"
    [ -n "${py_bin}" ] || fail "python ${py_expected} not installed"
    run "\"${py_bin}\" -V | grep -q 'Python ${py_expected}'" || fail "python ${py_expected} version check failed"
    echo "python ${py_expected} installed at ${py_bin}"
fi

hadolint_expected="$(dockerfile_arg HADOLINT_VERSION)"
if [ -n "${hadolint_expected}" ]; then
    run "hadolint --version | grep -qF '${hadolint_expected}'" || fail "hadolint version mismatch (expected ${hadolint_expected})"
    echo "hadolint ${hadolint_expected} ok"
fi

glab_expected="$(dockerfile_arg GLAB_VERSION)"
if [ -n "${glab_expected}" ]; then
    run "glab --version 2>&1 | grep -qF '${glab_expected}'" || fail "glab version mismatch (expected ${glab_expected})"
    echo "glab ${glab_expected} ok"
fi

herdr_expected="$(dockerfile_arg HERDR_CORE_VERSION)"
if [ -n "${herdr_expected}" ]; then
    run "hc --version | grep -qF 'hc ${herdr_expected}'" || fail "herdr-core version mismatch (expected ${herdr_expected})"
    run_user "hc --version | grep -qF 'hc ${herdr_expected}'" || fail "herdr-core not usable by the runtime user"
    echo "herdr-core ${herdr_expected} ok (root + runtime user)"
fi

# --- 2. toolchain present and usable ----------------------------------------
for cmd in \
    'node --version' \
    'npm --version' \
    'uv --version' \
    'git --version' \
    'jq --version' \
    'rg --version' \
    'fd --version' \
    'make --version' \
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

run "node -e 'console.log(1+1)' | grep -qx 2"
run "uv tool list | grep -q '^ruff'"
echo "node execution + uv tool list ok"

# --- 3. same toolchain as the unprivileged runtime user ---------------------
run_user 'set -e
    test "$(id -u)" = 12345
    test -d /workspace
    test -w "${UV_CACHE_DIR}"
    test -r /opt/uv
    node -e "console.log(1+1)" >/dev/null
    npm --version >/dev/null
    uv --version >/dev/null
    uv tool list >/dev/null
    ruff --version >/dev/null
    git --version >/dev/null
    docker --version >/dev/null
    docker compose version >/dev/null
    gh --version >/dev/null
    glab --version >/dev/null
    shellcheck --version >/dev/null
    hadolint --version >/dev/null
    jq --version >/dev/null
    rg --version >/dev/null'
echo "runtime user (uid 12345) can use the toolchain"

if [ -n "${py_expected}" ]; then
    run_user "uv python find '${py_expected}' >/dev/null"
    echo "runtime user can find python ${py_expected}"
fi

# --- 4. image metadata contract ---------------------------------------------
inspect() {
    docker image inspect --format "$1" "${IMAGE}"
}
[ "$(inspect '{{json .Config.Entrypoint}}')" = '["/usr/local/bin/entrypoint.sh"]' ] || fail "unexpected ENTRYPOINT"
[ "$(inspect '{{json .Config.Cmd}}')" = '["opencode","serve","--hostname","0.0.0.0","--port","4096"]' ] || fail "unexpected CMD"
[ "$(inspect '{{.Config.WorkingDir}}')" = "/workspace" ] || fail "unexpected WORKDIR"
echo "image metadata (ENTRYPOINT/CMD/WORKDIR) ok"

# --- 5. the server CMD actually serves HTTP ---------------------------------
cid="$(docker run -d --rm -e PUID=12345 -e PGID=12345 -p 14096:4096 "${IMAGE}")"
cleanup() {
    docker rm -f "${cid}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

code=""
for _ in $(seq 1 60); do
    code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:14096/" || true)"
    [ "${code}" != "000" ] && break
    if ! docker inspect -f '{{.State.Running}}' "${cid}" 2>/dev/null | grep -q true; then
        echo "container exited before serving HTTP; logs:" >&2
        docker logs "${cid}" >&2 || true
        fail "opencode serve did not stay up"
    fi
    sleep 1
done
if [ "${code}" = "000" ] || [ -z "${code}" ]; then
    echo "opencode serve did not answer HTTP within 60s; logs:" >&2
    docker logs "${cid}" >&2 || true
    fail "opencode serve did not respond"
fi
echo "opencode serve answered HTTP ${code}"

docker stop -t 20 "${cid}" >/dev/null
[ "$(docker inspect -f '{{.State.OOMKilled}}' "${cid}" 2>/dev/null || echo false)" != "true" ] || fail "container OOMKilled"
echo "opencode serve stopped cleanly"

echo "ALL SMOKE TESTS PASSED"
