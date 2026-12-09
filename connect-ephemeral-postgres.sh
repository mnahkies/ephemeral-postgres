#!/usr/bin/env bash

set -eo pipefail

__dir="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
pushd "$__dir"
trap popd EXIT

source ./ephemeral-postgres-config.sh

HOME_DIR="$(realpath "${HOME:?HOME must be set}")"
HOST_UID="$(id -u)"
HOST_GID="$(id -g)"
IMAGE="$(docker inspect --format '{{.Config.Image}}' postgres)"

if [[ -z "$IMAGE" ]]; then
  echo "Could not determine the image used by the postgres container." >&2
  exit 1
fi

DOCKER_ARGS=(
  run
  --rm
  -it
  --network container:postgres
  --user "$HOST_UID:$HOST_GID"
  --security-opt label=disable
  --env HOME=/tmp
  --env PSQL_HISTORY=/tmp/.psql_history
)

if DOCKER_VERSION="$(docker --version 2>/dev/null)" && [[ "${DOCKER_VERSION,,}" == *podman* ]]; then
  ROOTLESS="$(docker info --format '{{.Host.Security.Rootless}}')"

  if [[ "$ROOTLESS" == "true" ]]; then
    DOCKER_ARGS+=("--userns=keep-id:uid=$HOST_UID,gid=$HOST_GID")
  fi
fi

HISTORY_FILE="$HOME_DIR/.psql_history"

if [[ ! -e "$HISTORY_FILE" && ! -L "$HISTORY_FILE" ]]; then
  (
    umask 077
    : >"$HISTORY_FILE"
  )
fi

if [[ ! -f "$HISTORY_FILE" ]]; then
  echo "The psql history path is not a regular file: $HISTORY_FILE" >&2
  exit 1
fi

HISTORY_FILE="$(realpath "$HISTORY_FILE")"
DOCKER_ARGS+=(
  --mount "type=bind,src=$HISTORY_FILE,dst=/tmp/.psql_history"
)

for CONFIG_FILE in \
  "$HOME_DIR/.psqlrc" \
  "$HOME_DIR"/.psqlrc-* \
  "$HOME_DIR/.pgpass" \
  "$HOME_DIR/.pg_service.conf"; do
  if [[ -f "$CONFIG_FILE" ]]; then
    CONFIG_NAME="${CONFIG_FILE##*/}"
    CONFIG_FILE="$(realpath "$CONFIG_FILE")"
    DOCKER_ARGS+=(
      --mount "type=bind,src=$CONFIG_FILE,dst=/tmp/$CONFIG_NAME,readonly"
    )
  fi
done

DOCKER_ARGS+=(--entrypoint psql "$IMAGE" -h localhost -U postgres)
docker "${DOCKER_ARGS[@]}"
