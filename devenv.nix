{ pkgs, lib, config, inputs, ... }:

{
  # flake.nix sets the Erlang, Elixir and PostgreSQL packages. The release
  # build uses the same Erlang and Elixir.
  languages.elixir.enable = true;
  languages.erlang.enable = true;

  # --force only suppresses the prompt. --if-missing makes the next shell
  # entry do nothing.
  enterShell = ''
    mix local.hex --force --if-missing
    mix local.rebar --force --if-missing
  '';

  services.postgres = {
    enable = true;
    listen_addresses = "*";

    initialDatabases = [
      { name = "hexpm_dev";  user = "postgres"; pass = "postgres"; }
      { name = "hexpm_test"; user = "postgres"; pass = "postgres"; }
      { name = "hexpm_hex";  user = "postgres"; pass = "postgres"; }
    ];

    initialScript = ''
      ALTER ROLE postgres WITH CREATEDB SUPERUSER;
    '';
  };
}
