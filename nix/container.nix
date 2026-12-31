# The production OCI image: the mix release (nix/release.nix), a busybox with
# a fixed applet list, the git program and the CA certificates.
#
# hexpm-ops depends on these paths. Its Tetragon policy lets the BEAM start
# only /usr/bin/git and programs under /app/erts-*, and lets only programs
# under /app/erts-* open connections. Tetragon sees the resolved path of a
# program, so these must be regular files and not links into /nix/store.
# copyToRoot copies the content of a package into the image root.
{ pkgs, nix2container, release, gitSha, gitAuthor }:

let
  # OTP's :pubkey_os_cacerts looks in a fixed list of paths and ignores
  # SSL_CERT_FILE. /etc/ssl/certs/ca-bundle.crt of nixpkgs is not in the list,
  # so this adds the Debian name, which OTP looks for first. The link is
  # relative because copyToRoot does not ship the store path of cacert.
  otpCacerts = pkgs.runCommand "otp-cacerts" { } ''
    mkdir -p $out/etc/ssl/certs
    ln -s ca-bundle.crt $out/etc/ssl/certs/ca-certificates.crt
  '';

  # The release writes its runtime config and unpacks tarballs in /app/tmp,
  # and Plug stores uploads in /tmp. hexpm-ops mounts a volume on each. The
  # directories exist here so that the image also runs without the volumes.
  # `perms` below sets the mode, because the store makes all files read-only.
  tmpDirs = pkgs.runCommand "tmp-dirs" { } "mkdir -p $out/tmp $out/app/tmp";

  # Hexpm.Diff.Generator runs `git diff --no-index`, which is in the git
  # program itself. The helper programs, the templates and the shell scripts
  # of the git package stay out of the image, and so does the shell that git
  # starts for hooks and aliases.
  git = pkgs.runCommand "git-program" { nativeBuildInputs = [ pkgs.removeReferencesTo ]; } ''
    install -D ${pkgs.gitMinimal}/bin/git $out/usr/bin/git
    remove-references-to -t ${pkgs.gitMinimal} -t ${pkgs.runtimeShellPackage} $out/usr/bin/git
  '';

  # busybox has about 400 applets by default. `enableMinimal` starts with
  # none, so the list below is all that the image can run.
  busybox = pkgs.busybox.override {
    enableMinimal = true;
    # nixpkgs puts this text in a shell heredoc, so the shell expands it.
    extraConfig = ''
      CONFIG_ASH y
      CONFIG_ASH_OPTIMIZE_FOR_SIZE y
      CONFIG_ASH_ALIAS y
      CONFIG_ASH_CMDCMD y
      CONFIG_ASH_ECHO y
      CONFIG_ASH_GETOPTS y
      CONFIG_ASH_INTERNAL_GLOB y
      CONFIG_ASH_JOB_CONTROL y
      CONFIG_ASH_PRINTF y
      CONFIG_ASH_TEST y
      CONFIG_FEATURE_FANCY_ECHO y
      CONFIG_FEATURE_SH_MATH y
      CONFIG_FEATURE_SH_MATH_64 y
      CONFIG_FEATURE_TEST_64 y

      # bin/hexpm, releases/*/env.sh and erts/bin/erl call these.
      CONFIG_AWK y
      CONFIG_BASENAME y
      CONFIG_CAT y
      CONFIG_CUT y
      CONFIG_DATE y
      CONFIG_DIRNAME y
      CONFIG_ENV y
      CONFIG_GREP y
      CONFIG_MKDIR y
      CONFIG_OD y
      CONFIG_PWD y
      CONFIG_READLINK y
      CONFIG_FEATURE_READLINK_FOLLOW y
      CONFIG_SED y

      # The hexpm-jobs pod of hexpm-ops runs sleep, and kubectl cp runs tar
      # in the container.
      CONFIG_SLEEP y
      CONFIG_FEATURE_FANCY_SLEEP y
      CONFIG_FEATURE_FLOAT_SLEEP y
      CONFIG_TAR y
      CONFIG_FEATURE_TAR_CREATE y

      # For a person who opens a shell in the container.
      CONFIG_HEAD y
      CONFIG_LS y
      CONFIG_PS y
      CONFIG_RM y
      CONFIG_TAIL y
      CONFIG_WC y
    '';
  };
in
nix2container.buildImage {
  name = "gcr.io/hexpm-prod/hexpm";

  # The release brings the libraries of ERTS and the NIFs through its
  # references. fakeNss supplies /etc/passwd and /etc/group with the `nobody`
  # entry of the User below.
  copyToRoot = [ release git busybox pkgs.cacert otpCacerts pkgs.dockerTools.fakeNss tmpDirs ];

  # Many layers let a pull reuse glibc, ERTS and the dependencies, and fetch
  # only the layers with changed code.
  maxLayers = 100;

  perms = [
    {
      path = tmpDirs;
      regex = "(/app)?/tmp";
      mode = "1777";
    }
  ];

  config = {
    Cmd = [ "/app/bin/hexpm" "start" ];
    WorkingDir = "/app";

    User = "65534:65534";

    Env = [
      "PATH=/bin:/usr/bin"
      "LANG=C.UTF-8"
      "HOME=/var/empty"
      "GIT_SHA=${gitSha}"
      "GIT_AUTHOR=${gitAuthor}"
    ];
  };
}
