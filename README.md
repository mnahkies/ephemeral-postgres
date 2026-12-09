# ephemeral-postgres
[![Docker Pulls](https://img.shields.io/docker/pulls/mnahkies/ephemeral-postgres)](https://hub.docker.com/r/mnahkies/ephemeral-postgres) [![GitHub Repo stars](https://img.shields.io/github/stars/mnahkies/ephemeral-postgres)](https://github.com/mnahkies/ephemeral-postgres)

A bash script that starts an ephemeral postgres locally in docker for **development purposes**.

By default, **Data is destroyed** between runs, and on Linux the data is stored on a `tmpfs` (ramdisk)
for faster startup.

For persistent data, configure `EPHEMERAL_POSTGRES_DATA_DIR` to be a path you wish to
store the data on your host machine.

The container loads a `ClientAuthentication` hook `ensure_role_and_database_exists` that
automatically creates roles & databases that don't exist when connections are made.

This allows you to just start the container and not worry about pre-creating users or
databases for your integration test suites, etc.

By default, it will create users with `LOGIN CREATEDB` and authenticate using `TRUST` but
this can be customized with the environment variables below.

Prebuild images are pulled from dockerhub automatically for recent postgres versions.

## Installation

- Requires `docker` to be installed https://docs.docker.com/engine/install/
- Clone the repo
- (Optionally) add the repo to your `$PATH`

```shell
git clone git@github.com:mnahkies/ephemeral-postgres.git ~/.local/share/ephemeral-postgres
ln -s ~/.local/share/ephemeral-postgres/start-ephemeral-postgres.sh ~/.local/bin/start-postgres
ln -s ~/.local/share/ephemeral-postgres/connect-ephemeral-postgres.sh ~/.local/bin/connect-postgres
```

## Usage

Start the `postgres` server:

```shell
start-ephemeral-postgres.sh
```

**Options**
- `POSTGRES_VERSION=19`
- `POSTGRES_USER=postgres`
- `POSTGRES_PASSWORD=postgres`
- `POSTGRES_HOST_AUTH_METHOD=trust` - could be `scram-sha-256` / `md5` / etc
- `POSTGRES_ROLE_ATTRIBUTES='LOGIN CREATEDB'` - could be `SUPERUSER` / `CREATEROLE BYPASSRLS` / etc
- `POSTGRES_EXTENSIONS=` - could be `postgis ltree` / etc
- `POSTGRES_DATABASE_OWNER=` - leave unset to default to the connecting user
- `POSTGRES_GRANT_PUBLIC_SCHEMA_CREATE=` - set to `true` to use pre-v15 default schema privileges

- `EPHEMERAL_POSTGRES_FORCE_BUILD=0` - force building the docker image locally instead of pulling a prebuilt image
- `EPHEMERAL_POSTGRES_AUTO_UPDATE=1` - whether to automatically check for updates to `ephemeral-postgres`
- `EPHEMERAL_POSTGRES_DATA_DIR=` - when empty, use a tmpfs / ram disk, otherwise a path to bind mount to the postgres data directory
- `EPHEMERAL_POSTGRES_LINUX_USER=$(id -u)` - linux `uid` / `gid` to run postgres as, defaulting to current users
- `EPHEMERAL_POSTGRES_DOCKER_RUN_ARGS` - used internally, but you can pass arbitrary flags for `docker run` here, eg: `--network=foo`

You can also create a `.env.sh` file and this will be automatically loaded by `start-ephemeral-postgres.sh`

Connect using `psql`:

```shell
./connect-ephemeral-postgres.sh
docker exec -it postgres psql -U postgres postgres
docker exec -it postgres psql -U any_username any_database_name
```

The connection script runs a temporary `psql` client using the running server's image and network.
It mounts `~/.psql_history` read-write (creating it with private permissions if it is missing), and
mounts any available `~/.psqlrc`, `~/.psqlrc-*`, `~/.pgpass`, and `~/.pg_service.conf` files
read-only. It does not mount the rest of your home directory; files referenced from a `psqlrc`
must be available inside the client container by another means. If host authentication requires a
password, configure it in `~/.pgpass` with permissions restricted to your user (for example,
`chmod 600 ~/.pgpass`).

## Development

Install the tools with [mise](https://mise.jdx.dev/), then run `mise run lint` and
`mise run format`.

These run ShellCheck and the shell and C formatters respectively,
applying available fixes locally; in CI they only check and fail on remaining issues.
ShellCheck findings without automatic fixes must be fixed manually.

You can use [bear](https://github.com/rizsotto/Bear) to generate a `compile_commands.json` which is
understood by IDE's like CLion.

```shell
bear -- make
```

## References

See https://github.com/taminomara/psql-hooks for the unofficial documentation of Postgresql hooks

These slides are also a good reference: https://wiki.postgresql.org/images/e/e3/Hooks_in_postgresql.pdf
