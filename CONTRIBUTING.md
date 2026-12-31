# Contributing to Hexpm

## Requirements

[Nix](https://nixos.org/download/) with flakes enabled supplies all tools: Erlang/OTP, Elixir and PostgreSQL. [`flake.nix`](flake.nix) sets the versions, and CI and the production image use the same ones.

[direnv](https://direnv.net/) loads the development shell when you enter the directory. Without direnv, run `nix develop --no-pure-eval` in each terminal.

Assets are built with esbuild and Tailwind, which `mix setup` downloads. Node.js isn't needed.

## Setup

Allow direnv to load the shell:

```shell
direnv allow
```

Start PostgreSQL in a second terminal. [`devenv.nix`](devenv.nix) configures it with the user, password and databases Hexpm expects:

```shell
devenv up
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

## Production image

[`nix/release.nix`](nix/release.nix) builds the mix release and [`nix/container.nix`](nix/container.nix) builds the image. Both need a Linux builder with `sandbox = relaxed`, because the release build fetches dependencies from the network:

```shell
nix build .#packages.aarch64-linux.container
```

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
