# Contributing to Hexpm

## Requirements

- Elixir and Erlang/OTP: the versions CI uses are set in [`.github/workflows/main.yml`](.github/workflows/main.yml).
- The `psql` client, which `mix setup` runs to load the database schema.
- PostgreSQL with the `citext`, `fuzzystrmatch`, `pg_trgm`, `pgcrypto` and `uuid-ossp` extensions. They ship in the `postgresql-contrib` package on most systems (the name varies by operating system) and in the official Docker image. Loading the schema fails without them.

Assets are built with esbuild and Tailwind, which `mix setup` downloads. Node.js isn't needed.

## Setup

Start PostgreSQL. [`docker-compose.yaml`](docker-compose.yaml) runs one with the user and password Hexpm expects:

```shell
docker compose up -d db
```

Then install dependencies, create and seed the database and install the asset tools:

```shell
mix setup
```

`mix setup` runs `ecto.setup`, which drops and recreates `hexpm_dev` from `priv/repo/structure.sql`, runs migrations and loads `priv/repo/seeds.exs`. Run `mix ecto.setup` again to reset the database. The aliases are in [`mix.exs`](mix.exs).

Start the server, with or without a console:

```shell
iex -S mix phx.server
mix phx.server
```

Hexpm is available at <http://localhost:4000/>.

## Configuration

The development database is `hexpm_dev` on localhost, with user `postgres` and password `postgres` ([`config/dev.exs`](config/dev.exs)).

These environment variables change the development setup:

| Variable | Default | Effect |
| --- | --- | --- |
| `HEXPM_LOCAL_STORE_DIR` | `hexpm-dev/store` under the system temporary directory | Object storage for packages, docs and the registry. The default is shared by every checkout and worktree. |
| `HEXPM_DEV_DEBUG_ERRORS` | `true` | Set to `false` to render the production error pages. Read at compile time. |
| `HEXPM_DEV_LOG_LEVEL` | `debug` | Logger level. |
| `HEXPM_GITHUB_CLIENT_ID`, `HEXPM_GITHUB_CLIENT_SECRET` | unset | GitHub OAuth app for signing in with GitHub. |

[`.envrc`](.envrc) loads `.local/envrc` if it exists, for settings you don't want to commit.

## Tests

```shell
mix test
```

The `test` alias creates and migrates `hexpm_test` before running the suite.

The Hex client's integration tests run against Hexpm, so Hexpm has to keep working with every client version the client supports. CI runs the Hex test suite against Hexpm for each supported Hex branch (the `test-hex` job in [`.github/workflows/main.yml`](.github/workflows/main.yml)). To run it locally, from a checkout of [hexpm/hex](https://github.com/hexpm/hex):

```shell
mix deps.get
MIX_OS_CONCURRENCY_LOCK=0 HEXPM_PATH=/path/to/hexpm mix test --include integration
```

The Hex suite starts Hexpm itself with `MIX_ENV=hex`, using the `hexpm_hex` database. `MIX_OS_CONCURRENCY_LOCK=0` turns off Mix's cross-process lock, which can deadlock the suite on Elixir 1.20, as CI does.
