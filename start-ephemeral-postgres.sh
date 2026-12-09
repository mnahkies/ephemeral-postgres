#!/usr/bin/env bash

set -eo pipefail

__dir="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
pushd "$__dir"
trap popd EXIT

source ./ephemeral-postgres-config.sh

is_podman() {
  local docker_version

  docker_version="$(docker --version 2>/dev/null)" || return 1
  [[ "${docker_version,,}" == *podman* ]]
}

is_rootless_podman() {
  is_podman &&
    [[ "$(docker info --format '{{.Host.Security.Rootless}}')" == "true" ]]
}

is_btrfs() {
  [[ "$OSTYPE" =~ ^linux ]] &&
    [[ "$(stat -f -c %T "$1")" == "btrfs" ]]
}

has_no_cow() {
  [[ "$(lsattr -d "$1" 2>/dev/null | awk '{print $1}')" == *C* ]]
}

disable_cow() {
  local dir="$1"

  if has_no_cow "$dir"; then
    echo "Skipping $dir: already has No_COW attribute"
    return
  fi

  if [[ -n "$(ls -A "$dir")" ]]; then
    echo "Warning: $dir is not empty. Skipping No_COW conversion."
    return
  fi

  echo "Disabling CoW in data directory $dir"
  chattr +C "$dir"
}

if [[ "${EPHEMERAL_POSTGRES_AUTO_UPDATE}" -eq 1 ]]; then
  if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    if [ -z "$(git status --porcelain)" ]; then
      echo "Repository is clean. Pulling latest changes..."
      git pull
    else
      echo "Repository has uncommitted changes. Skipping pull."
    fi
  else
    echo "Current directory is not a Git repository."
  fi
fi

IMAGE=docker.io/mnahkies/ephemeral-postgres:$POSTGRES_VERSION

docker stop postgres >/dev/null 2>&1 || echo 'already stopped'
docker rm postgres >/dev/null 2>&1 || echo 'already removed'

if [[ "${EPHEMERAL_POSTGRES_FORCE_BUILD}" -ne 0 ]]; then
  echo "Force build enabled. Skipping pull and building Docker image with POSTGRES_VERSION=$POSTGRES_VERSION"
  docker build --build-arg POSTGRES_VERSION="${POSTGRES_VERSION}" . -t "${IMAGE}"
else
  if ! docker pull "$IMAGE"; then
    echo "Prebuilt image '${IMAGE}' not found. Building Docker image with POSTGRES_VERSION=$POSTGRES_VERSION"
    docker build --build-arg POSTGRES_VERSION="${POSTGRES_VERSION}" . -t "${IMAGE}"
  fi
fi

DOCKER_RUN_ARGS=()

if [ -n "$EPHEMERAL_POSTGRES_DATA_DIR" ]; then
  mkdir -p "$EPHEMERAL_POSTGRES_DATA_DIR"
  EPHEMERAL_POSTGRES_DATA_DIR=$(realpath "$EPHEMERAL_POSTGRES_DATA_DIR")

  echo "Using data directory $EPHEMERAL_POSTGRES_DATA_DIR"

  if is_btrfs "$EPHEMERAL_POSTGRES_DATA_DIR"; then
    disable_cow "$EPHEMERAL_POSTGRES_DATA_DIR"
  fi

  DOCKER_RUN_ARGS+=(
    -v "$EPHEMERAL_POSTGRES_DATA_DIR:/var/lib/postgresql:Z"
  )
else
  # Postgres encounters permission issues when using the ram disk unless run as its default linux user
  EPHEMERAL_POSTGRES_LINUX_USER=''

  if [[ "$OSTYPE" =~ ^linux ]]; then
    echo "Using ram disk"
    DOCKER_RUN_ARGS+=(
      --mount "type=tmpfs,destination=/var/lib/postgresql"
    )
  else
    echo "Using default docker volume"
  fi
fi

if [ -n "$EPHEMERAL_POSTGRES_LINUX_USER" ]; then
  if is_rootless_podman; then
    # Map the host user to the requested container UID/GID.
    CONTAINER_UID="${EPHEMERAL_POSTGRES_LINUX_USER%%:*}"

    if [[ "$EPHEMERAL_POSTGRES_LINUX_USER" == *:* ]]; then
      CONTAINER_GID="${EPHEMERAL_POSTGRES_LINUX_USER#*:}"
    else
      CONTAINER_GID="$(id -g)"
    fi

    echo "Using rootless Podman with keep-id ($CONTAINER_UID:$CONTAINER_GID)"

    DOCKER_RUN_ARGS+=(
      "--userns=keep-id:uid=$CONTAINER_UID,gid=$CONTAINER_GID"
      --user "$CONTAINER_UID:$CONTAINER_GID"
    )
  else
    DOCKER_RUN_ARGS+=(
      --user "$EPHEMERAL_POSTGRES_LINUX_USER"
    )
  fi
fi

# shellcheck disable=SC2086
docker run -d --name postgres \
  "${DOCKER_RUN_ARGS[@]}" \
  $EPHEMERAL_POSTGRES_DOCKER_RUN_ARGS \
  -e POSTGRES_USER="${POSTGRES_USER}" \
  -e POSTGRES_PASSWORD="${POSTGRES_PASSWORD}" \
  -e POSTGRES_HOST_AUTH_METHOD="${POSTGRES_HOST_AUTH_METHOD}" \
  -e EPHEMERAL_POSTGRES_USER="${POSTGRES_USER}" \
  -e EPHEMERAL_POSTGRES_ROLE_ATTRIBUTES="${POSTGRES_ROLE_ATTRIBUTES}" \
  -e EPHEMERAL_POSTGRES_DATABASE_OWNER="${POSTGRES_DATABASE_OWNER}" \
  -e EPHEMERAL_POSTGRES_GRANT_PUBLIC_SCHEMA_CREATE="${POSTGRES_GRANT_PUBLIC_SCHEMA_CREATE}" \
  -p 5432:5432 "${IMAGE}" \
  -c shared_buffers=256MB \
  -c 'shared_preload_libraries=$libdir/ensure_role_and_database_exists'

WAIT_ATTEMPTS=0
PREV_LOG_LINES=0

while ! docker exec postgres psql \
  -U "$POSTGRES_USER" \
  -d "$POSTGRES_USER" \
  -c 'SELECT 1;' >/dev/null 2>&1; do

  if [[ "$(docker inspect --format '{{.State.Running}}' postgres)" != "true" ]]; then
    echo "Postgres container exited unexpectedly."
    docker logs --tail 50 postgres
    exit 1
  fi

  WAIT_ATTEMPTS=$((WAIT_ATTEMPTS + 1))

  # Clear previous output when running interactively.
  if [[ -t 1 && $WAIT_ATTEMPTS -gt 1 ]]; then
    for ((i = 0; i < PREV_LOG_LINES + 1; i++)); do
      printf '\033[1A\033[2K'
    done
  fi

  echo "Waiting for postgres to start... (attempt $WAIT_ATTEMPTS)"

  LOGS=$(docker logs --tail 10 postgres 2>&1 || true)
  PREV_LOG_LINES=$(echo "$LOGS" | wc -l)
  echo "$LOGS"

  sleep 1
done

for POSTGRES_EXTENSION in $POSTGRES_EXTENSIONS; do
  docker exec postgres psql \
    -v ON_ERROR_STOP=1 \
    -e \
    -U "$POSTGRES_USER" \
    -d template1 \
    -c "CREATE EXTENSION IF NOT EXISTS $POSTGRES_EXTENSION;"
done
