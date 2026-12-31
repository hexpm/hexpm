# Builds the production mix release with the Erlang and Elixir of the dev
# shell. Each stage is a derivation that depends only on the files that affect
# it, so Nix builds again only the stages whose inputs changed:
#
#   mix.exs + mix.lock            ->  depsFetch     (mix deps.get)
#   ... + config/{config,prod}    ->  depsCompiled  (mix deps.compile,
#                                                    esbuild and tailwind)
#   lib, priv, assets, config, rel ->  the release  (assets, compile, geoip,
#                                                    release)
#
# The stages that use the network opt out of the Nix sandbox (__noChroot)
# and have no fixed-output hashes. Nix controls the toolchain, and the content
# comes from the network. The builder needs `sandbox = relaxed`.
{ lib
, stdenv
, git
, cacert
, removeReferencesTo
, runtimeShellPackage
, ncurses
, zlib
, openssl
, src
, erlang
, elixir
}:

let
  # Erlang, Hex and curl read SSL_CERT_FILE. git reads only GIT_SSL_CAINFO.
  caBundle = "${cacert}/etc/ssl/certs/ca-bundle.crt";

  commonEnv = {
    MIX_ENV = "prod";
    LC_ALL = "C.UTF-8";
    SSL_CERT_FILE = caBundle;
    GIT_SSL_CAINFO = caBundle;
  };

  # A source that contains only the given files and directories, so that a
  # change to another file does not invalidate the stage.
  srcSubset = name: paths:
    lib.cleanSourceWith {
      inherit name src;
      filter = path: type:
        let rel = lib.removePrefix (toString src + "/") (toString path);
        in
        lib.any
          (p:
            rel == p
            || lib.hasPrefix "${p}/" rel
            # An ancestor directory of a listed path.
            || (type == "directory" && lib.hasPrefix "${rel}/" p))
          paths;
    };

  useDeps = ''
    export HOME="$TMPDIR"
    cp -r ${depsFetch}/.mix "$HOME/.mix"
    cp -r ${depsFetch}/deps .
    chmod -R u+w "$HOME/.mix" deps
  '';

  # The fetched dependencies, with Hex and Rebar.
  depsFetch = stdenv.mkDerivation {
    name = "hexpm-deps";
    src = srcSubset "hexpm-deps-src" [ "mix.exs" "mix.lock" ];

    __noChroot = true;
    nativeBuildInputs = [ elixir git ];
    env = commonEnv;
    dontConfigure = true;
    dontFixup = true;

    buildPhase = ''
      runHook preBuild
      export HOME="$TMPDIR"
      mix local.hex --force
      mix local.rebar --force
      mix deps.get --only prod
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      mkdir -p "$out"
      cp -r deps "$out/"
      cp -r "$HOME/.mix" "$out/.mix"
      runHook postInstall
    '';
  };

  # The compiled dependencies and the esbuild and tailwind binaries, whose
  # versions config/config.exs sets. runtime.exs is not an input, so a change
  # to it does not compile the dependencies again. The output has deps/ too:
  # bcrypt_elixir writes its NIF into the dependency source tree, and _build
  # links to it relatively.
  depsCompiled = stdenv.mkDerivation {
    name = "hexpm-deps-compiled";
    src = srcSubset "hexpm-deps-compile-src" [
      "mix.exs"
      "mix.lock"
      "config/config.exs"
      "config/prod.exs"
    ];

    __noChroot = true;
    nativeBuildInputs = [ elixir git ];
    env = commonEnv;
    dontConfigure = true;
    dontFixup = true;

    buildPhase = ''
      runHook preBuild

      ${useDeps}

      # Mix compiles dependencies in several OS processes.
      # https://mix.hexdocs.pm/Mix.Tasks.Deps.Compile.html#module-compiling-dependencies-across-multiple-os-processes
      partitions=$(( NIX_BUILD_CORES / 2 ))
      [ "$partitions" -lt 1 ] && partitions=1
      [ "$partitions" -gt 4 ] && partitions=4
      MIX_OS_DEPS_COMPILE_PARTITION_COUNT=$partitions mix deps.compile

      mix do esbuild.install --if-missing + tailwind.install --if-missing

      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall

      # The install tasks compile the app, and this source tree has no lib/.
      # All store files have the same mtime, so the release build would see
      # that manifest as current and ship an empty app.
      rm -rf _build/prod/lib/hexpm

      mkdir -p "$out"
      cp -r deps _build "$out/"

      runHook postInstall
    '';
  };

  # A CycloneDX SBOM of the Hex dependencies. mix_sbom is installed here as an
  # escript and is not a project dependency, because it would list itself.
  # The workflow generates the SBOM of the image closure, because sbomnix
  # needs the store database, and merges the two.
  depsSbom = stdenv.mkDerivation {
    name = "hexpm-deps-sbom";
    src = srcSubset "hexpm-sbom-src" [ "mix.exs" "mix.lock" "config/config.exs" "config/prod.exs" ];

    __noChroot = true;
    # The escript starts with `/usr/bin/env escript`.
    nativeBuildInputs = [ elixir erlang git ];
    env = commonEnv;
    dontConfigure = true;
    dontFixup = true;

    buildPhase = ''
      runHook preBuild

      ${useDeps}

      mix escript.install hex sbom 0.12.1 --force
      "$HOME/.mix/escripts/mix_sbom" cyclonedx \
        --output=mix.cdx.json --format=json --only prod --no-vulnerabilities .

      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      install -D -t "$out" mix.cdx.json
      runHook postInstall
    '';
  };
in
stdenv.mkDerivation {
  name = "hexpm-release";
  src = srcSubset "hexpm-release-src" [
    "mix.exs"
    "mix.lock"
    "config"
    "lib"
    "priv"
    "assets"
    "rel"
  ];

  __noChroot = true;

  nativeBuildInputs = [ elixir git removeReferencesTo ];

  # The release may depend only on the libraries that ERTS and the NIFs link,
  # and on itself. The build fails for any other reference, such as the
  # Erlang and Elixir toolchain or a build stage, so the image content changes
  # only on purpose.
  allowedReferences = [
    "out"
    (lib.getLib stdenv.cc.libc)
    stdenv.cc.cc.lib
    (lib.getLib ncurses)
    (lib.getLib zlib)
    (lib.getLib openssl)
  ];

  env = commonEnv;

  dontConfigure = true;

  buildPhase = ''
    runHook preBuild

    export HOME="$TMPDIR"
    # Plain cp keeps the execute bits of the esbuild and tailwind binaries in
    # _build. The store copies are read-only.
    cp -r ${depsFetch}/.mix "$HOME/.mix"
    cp -r ${depsCompiled}/deps ${depsCompiled}/_build .
    chmod -R u+w "$HOME/.mix" deps _build

    mix assets.deploy
    mix compile

    # The download fails the build if it fails. If DB-IP has not published the
    # file of the current month, the task uses the previous month.
    mix download_geoip

    mix sentry.package_source_code

    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall

    # The image copies this output to its root, so the release is at /app.
    mix release --path "$out/app"
    rel="$out/app"

    # The legacy embedded-system boot script and the *.src templates are the
    # only files that reference the full erlang package. A mix release does
    # not use them.
    rm "$rel"/erts-*/bin/start "$rel"/erts-*/bin/*.src

    # bin/hexpm starts erlexec, which starts beam.smp. beam.smp starts
    # erl_child_setup and inet_gethost, and epmd serves distribution. The
    # other programs are build and operator tools.
    rm "$rel"/erts-*/bin/{ct_run,dialyzer,erlc,escript,typer,yielding_c_fun,run_erl,to_erl,heart,erl_call}

    # nixpkgs set the shebang of these POSIX sh scripts to its bash. The
    # /bin/sh of the image is busybox ash.
    chmod u+w "$rel"/releases/*/{elixir,iex}
    sed -i '1s|^#!.*/bin/sh$|#!/bin/sh|' "$rel"/releases/*/{elixir,iex}

    # The debug info of a NIF that the deps stage compiled has gcc and
    # glibc-dev paths. OTP copies its .so files read-only.
    find "$rel"/lib -name '*.so' -exec chmod u+w {} + -exec strip --strip-debug {} +

    # Parsers that yecc generated contain the path of erlang's yeccpre.hrl,
    # and the NIFs have an rpath to the lib/ of the deps stage. Nothing reads
    # these paths, but Nix would add the toolchain to the image for them.
    # remove-references-to keeps the length, so the .beam chunks stay valid.
    find "$rel"/lib -type f \( -name '*.beam' -o -name '*.so' \) \
      -exec remove-references-to -t ${erlang} -t ${elixir} -t ${depsCompiled} {} +

    # nixpkgs sets the shell that os_mon's disksup starts to its bash, which
    # the image does not have. config/prod.exs turns disksup off.
    remove-references-to -t ${runtimeShellPackage} "$rel"/lib/os_mon-*/ebin/disksup.beam

    # allowedReferences fails without file names, so this check prints them.
    # It matches the store hash only, as the reference scanner of Nix does.
    for pkg in ${erlang} ${elixir} ${depsFetch} ${depsCompiled} ${runtimeShellPackage}; do
      hash=$(basename "$pkg" | cut -c1-32)
      if grep -rl --binary-files=text "$hash" "$out"; then
        echo "error: release references $pkg (files above)" >&2
        exit 1
      fi
    done

    runHook postInstall
  '';

  # The strip and the reference removal above are the only post-processing.
  dontFixup = true;

  passthru = { inherit depsFetch depsCompiled depsSbom; };
}
