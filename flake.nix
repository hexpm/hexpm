{
  description = "Hexpm, the API server and website of Hex";

  inputs = {
    nixpkgs.url = "github:cachix/devenv-nixpkgs/rolling";
    # Erlang and Elixir releases reach nixos-unstable before devenv-nixpkgs.
    # The toolchain, the release and the image come from this input, so that
    # the image links one libc.
    nixpkgs-beam.url = "github:NixOS/nixpkgs/nixos-unstable";
    devenv.url = "github:cachix/devenv";
    nix2container = {
      url = "github:nlewo/nix2container";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # The workflow runs it with `nix run --inputs-from . sbomnix#sbomnix`.
    # The sbomnix in nixpkgs cannot read the derivation JSON of current Nix.
    sbomnix = {
      url = "github:tiiuae/sbomnix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, nixpkgs-beam, devenv, nix2container, ... } @ inputs:
    let
      lib = nixpkgs.lib;

      shellSystems = [ "x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin" ];
      # The image contains a Linux mix release.
      containerSystems = [ "x86_64-linux" "aarch64-linux" ];

      eachSystem = systems: f:
        builtins.listToAttrs (map (system: {
          name = system;
          value = f system;
        }) systems);

      # The dev shell, CI and the release all use this Erlang and Elixir.
      #
      # beamMinimal builds OTP without wx and without systemd.
      #
      # To use a release before it reaches nixos-unstable, add `set` below to
      # the `let` and replace the two attributes with the last two lines.
      # Keep only the block for the release you need. Enter the shell once
      # with `lib.fakeHash`, then paste the hash that Nix reports. No binary
      # cache has these builds, so OTP compiles locally and in CI. Remove the
      # override after `nix flake update nixpkgs-beam` brings in the release.
      #
      #   set = pkgs.beamMinimal29Packages.overrideScope (final: prev: {
      #     erlang = prev.erlang.overrideAttrs rec {
      #       version = "29.2.1";
      #       src = pkgs.fetchFromGitHub {
      #         owner = "erlang";
      #         repo = "otp";
      #         tag = "OTP-${version}";
      #         hash = lib.fakeHash;
      #       };
      #     };
      #     elixir_1_20 = prev.elixir_1_20.overrideAttrs rec {
      #       version = "1.20.6";
      #       src = pkgs.fetchFromGitHub {
      #         owner = "elixir-lang";
      #         repo = "elixir";
      #         rev = "v${version}";
      #         hash = lib.fakeHash;
      #       };
      #     };
      #   });
      #   erlang = set.erlang;
      #   elixir = set.elixir_1_20;
      beam = system:
        let pkgs = nixpkgs-beam.legacyPackages.${system};
        in {
          erlang = pkgs.beamMinimal29Packages.erlang;
          elixir = pkgs.beamMinimal29Packages.elixir_1_20;
        };

      # The build stages need network access (see nix/release.nix), so the
      # builder needs `sandbox = relaxed`.
      release = system:
        nixpkgs-beam.legacyPackages.${system}.callPackage ./nix/release.nix {
          src = self;
          inherit (beam system) erlang elixir;
        };

      container = system:
        import ./nix/container.nix {
          pkgs = nixpkgs-beam.legacyPackages.${system};
          nix2container = nix2container.packages.${system}.nix2container;
          release = release system;
          # PromEx and Sentry read these at runtime. A flake does not know the
          # commit author, so the workflow passes GIT_AUTHOR with --impure.
          gitSha = self.shortRev or "unknown";
          gitAuthor =
            let author = builtins.getEnv "GIT_AUTHOR";
            in if author == "" then "unknown" else author;
        };

      # CI and the dev shell use the same psql and server version.
      postgresql = system: nixpkgs.legacyPackages.${system}.postgresql_18;
    in
    {
      devShells = eachSystem shellSystems (system: {
        # CI needs the toolchain only. A plain shell evaluates purely, so the
        # flake eval cache applies.
        ci =
          let pkgs = nixpkgs.legacyPackages.${system};
          in pkgs.mkShell {
            packages = [
              (beam system).erlang
              (beam system).elixir
              (postgresql system)
              pkgs.git
            ];
            shellHook = ''
              mix local.hex --force --if-missing
              mix local.rebar --force --if-missing
            '';
          };

        default = devenv.lib.mkShell {
          inherit inputs;
          pkgs = nixpkgs.legacyPackages.${system};
          modules = [
            ./devenv.nix
            {
              languages.elixir.package = (beam system).elixir;
              languages.erlang.package = (beam system).erlang;
              services.postgres.package = postgresql system;
            }
          ];
        };
      });

      packages = eachSystem shellSystems (system:
        {
          # `devenv up` and `devenv test` start from these in flake mode.
          devenv-up = self.devShells.${system}.default.config.procfileScript;
          devenv-test = self.devShells.${system}.default.config.test;
        }
        // lib.optionalAttrs (lib.elem system containerSystems) {
          container = container system;
          release = release system;
          sbom-deps = (release system).depsSbom;
        });

      # `nix run .#copy-to -- docker://<image>:<tag> [skopeo flags]` builds the
      # image and pushes it from the store, without a tarball or a daemon.
      apps = eachSystem containerSystems (system: {
        copy-to = {
          type = "app";
          program = "${(container system).copyTo}/bin/copy-to";
          meta.description = "Push the container image to a registry (skopeo)";
        };
      });
    };
}
