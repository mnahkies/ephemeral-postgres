#!/usr/bin/env bash

set -eo pipefail

__dir="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
PROJECT_DIR="$(dirname "$__dir")"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf "$TEST_DIR"' EXIT

mkdir -p "$TEST_DIR/bin" "$TEST_DIR/empty-home" "$TEST_DIR/config-home" "$TEST_DIR/failure-home"

cat >"$TEST_DIR/bin/docker" <<'EOF'
#!/usr/bin/env bash

case "$1" in
  --version)
    case "${FAKE_DOCKER_RUNTIME:-podman}" in
      podman)
        printf 'podman version 5.4.1\n'
        ;;
      podman-long)
        printf 'PoDmAn '
        printf '%65536s' '' | tr ' ' x
        printf '\n'
        ;;
      podman-fail)
        printf 'podman version command failed\n'
        exit 1
        ;;
      *)
        printf 'Docker version 27.0.0\n'
        ;;
    esac
    ;;
  info)
    printf '%s\n' "${FAKE_ROOTLESS:-true}"
    ;;
  inspect)
    if [[ "${FAKE_INSPECT_FAIL:-0}" == "1" ]]; then
      exit 1
    fi
    printf '%s\n' 'docker.io/mnahkies/ephemeral-postgres:19'
    ;;
  run)
    printf '%s\n' "$@" > "$DOCKER_LOG"
    ;;
  *)
    printf 'Unexpected docker command: %s\n' "$1" >&2
    exit 1
    ;;
esac
EOF
chmod +x "$TEST_DIR/bin/docker"

assert_log_contains() {
  if ! grep -Fqx -- "$1" "$DOCKER_LOG"; then
    printf 'Expected docker argument not found: %s\n' "$1" >&2
    exit 1
  fi
}

run_connect() {
  HOME="$1" \
    PATH="$TEST_DIR/bin:$PATH" \
    DOCKER_LOG="$DOCKER_LOG" \
    "$PROJECT_DIR/connect-ephemeral-postgres.sh" >/dev/null
}

DOCKER_LOG="$TEST_DIR/docker-args"
run_connect "$TEST_DIR/empty-home"

HISTORY_FILE="$TEST_DIR/empty-home/.psql_history"
[[ -f "$HISTORY_FILE" ]]
[[ "$(stat -c '%a' "$HISTORY_FILE")" == "600" ]]
assert_log_contains "--network"
assert_log_contains "container:postgres"
assert_log_contains "--userns=keep-id:uid=$(id -u),gid=$(id -g)"
assert_log_contains "--user"
assert_log_contains "$(id -u):$(id -g)"
assert_log_contains "--security-opt"
assert_log_contains "label=disable"
assert_log_contains "docker.io/mnahkies/ephemeral-postgres:19"
assert_log_contains "type=bind,src=$HISTORY_FILE,dst=/tmp/.psql_history"
assert_log_contains "--entrypoint"
assert_log_contains "psql"
assert_log_contains "-h"
assert_log_contains "localhost"

printf 'existing history\n' >"$TEST_DIR/config-home/.psql_history"
chmod 640 "$TEST_DIR/config-home/.psql_history"
printf '\\set PROMPT1 test>\n' >"$TEST_DIR/config-home/.psqlrc"
printf '\\set PROMPT1 test19>\n' >"$TEST_DIR/config-home/.psqlrc-19"
printf 'localhost:5432:*:postgres:secret\n' >"$TEST_DIR/config-home/.pgpass"
printf '[test]\nhost=localhost\n' >"$TEST_DIR/config-home/.pg_service.conf"
DOCKER_LOG="$TEST_DIR/config-docker-args"
run_connect "$TEST_DIR/config-home"

[[ "$(<"$TEST_DIR/config-home/.psql_history")" == "existing history" ]]
[[ "$(stat -c '%a' "$TEST_DIR/config-home/.psql_history")" == "640" ]]

assert_log_contains "type=bind,src=$TEST_DIR/config-home/.psql_history,dst=/tmp/.psql_history"
assert_log_contains "type=bind,src=$TEST_DIR/config-home/.psqlrc,dst=/tmp/.psqlrc,readonly"
assert_log_contains "type=bind,src=$TEST_DIR/config-home/.psqlrc-19,dst=/tmp/.psqlrc-19,readonly"
assert_log_contains "type=bind,src=$TEST_DIR/config-home/.pgpass,dst=/tmp/.pgpass,readonly"
assert_log_contains "type=bind,src=$TEST_DIR/config-home/.pg_service.conf,dst=/tmp/.pg_service.conf,readonly"

[[ "$(grep -c '^type=bind,' "$DOCKER_LOG")" == "5" ]]

DOCKER_LOG="$TEST_DIR/docker-args"

if HOME="$TEST_DIR/failure-home" \
  PATH="$TEST_DIR/bin:$PATH" \
  DOCKER_LOG="$DOCKER_LOG" \
  FAKE_INSPECT_FAIL=1 \
  "$PROJECT_DIR/connect-ephemeral-postgres.sh" >/dev/null 2>&1; then
  printf 'Connection unexpectedly succeeded when container inspection failed.\n' >&2
  exit 1
fi

[[ ! -e "$TEST_DIR/failure-home/.psql_history" ]]

DOCKER_LOG="$TEST_DIR/docker-runtime-args"

HOME="$TEST_DIR/empty-home" \
  PATH="$TEST_DIR/bin:$PATH" \
  DOCKER_LOG="$DOCKER_LOG" \
  FAKE_DOCKER_RUNTIME=docker \
  "$PROJECT_DIR/connect-ephemeral-postgres.sh" >/dev/null

if grep -Fq -- '--userns=keep-id:' "$DOCKER_LOG"; then
  printf 'Docker invocation unexpectedly included Podman user namespace options.\n' >&2
  exit 1
fi

DOCKER_LOG="$TEST_DIR/docker-long-version-args"
HOME="$TEST_DIR/empty-home" \
  PATH="$TEST_DIR/bin:$PATH" \
  DOCKER_LOG="$DOCKER_LOG" \
  FAKE_DOCKER_RUNTIME=podman-long \
  "$PROJECT_DIR/connect-ephemeral-postgres.sh" >/dev/null
assert_log_contains "--userns=keep-id:uid=$(id -u),gid=$(id -g)"

DOCKER_LOG="$TEST_DIR/docker-failed-version-args"
HOME="$TEST_DIR/empty-home" \
  PATH="$TEST_DIR/bin:$PATH" \
  DOCKER_LOG="$DOCKER_LOG" \
  FAKE_DOCKER_RUNTIME=podman-fail \
  "$PROJECT_DIR/connect-ephemeral-postgres.sh" >/dev/null
if grep -Fq -- '--userns=keep-id:' "$DOCKER_LOG"; then
  printf 'Failed Docker version command was unexpectedly treated as Podman.\n' >&2
  exit 1
fi

printf 'connect script tests passed\n'
