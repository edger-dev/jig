# Rust jig — crane + fenix + bacon + sccache
#
# Returns: { packages, checks, devPackages, mkDevShell }

{ nixpkgs, crane, fenix }:

{ pname, src, system, jigConfig }:

let
  pkgs = nixpkgs.legacyPackages.${system};

  buildPackages = jigConfig.buildPackages or [];
  wasm = jigConfig.wasm or false;
  extraChecks = jigConfig.extraChecks or (_: {});
  # implements: jig::spec::rust-extra-src@9a173066789397a78800fa525baf3b602ce1c5a70ef59638e8ee91c2e4981fce
  extraSrc = jigConfig.extraSrc or [];
  isAarch64Darwin = system == "aarch64-darwin";
  stableRustc = fenix.packages.${system}.stable.rustc;

  toolchain = fenix.packages.${system}.combine ([
    stableRustc
    fenix.packages.${system}.stable.cargo
    fenix.packages.${system}.stable.clippy
    fenix.packages.${system}.stable.rustfmt
  ] ++ pkgs.lib.optionals wasm [
    fenix.packages.${system}.targets.wasm32-unknown-unknown.stable.rust-std
  ]);

  craneLib = (crane.mkLib pkgs).overrideToolchain toolchain;

  # Onboarding scaffold — fresh workspaces often lack a Cargo.lock or a declared
  # `version`, both of which crane needs to evaluate cleanly. We patch these in
  # a Nix-store copy of src only; the user's working tree is never touched.
  cargoTomlPath = src + "/Cargo.toml";
  cargoTomlExists = builtins.pathExists cargoTomlPath;
  cargoToml =
    if cargoTomlExists
    then builtins.fromTOML (builtins.readFile cargoTomlPath)
    else {};

  workspaceMembers = (cargoToml.workspace or {}).members or null;
  isEmptyWorkspace = workspaceMembers != null && workspaceMembers == [];

  hasVersion =
    ((cargoToml.package or {}).version or null) != null ||
    (((cargoToml.workspace or {}).package or {}).version or null) != null;

  needsLock = !builtins.pathExists (src + "/Cargo.lock");
  needsVersionInject = cargoTomlExists && !hasVersion;
  needsScaffold = needsLock || needsVersionInject;

  scaffoldedSrc =
    if !needsScaffold then src
    else pkgs.runCommand "${pname}-scaffolded-src" {} ''
      cp -r ${src} $out
      chmod -R u+w $out
      ${pkgs.lib.optionalString needsLock ''
        touch $out/Cargo.lock
      ''}
      ${pkgs.lib.optionalString needsVersionInject ''
        # Silence crane's "version cannot be found" warning by injecting a
        # fallback workspace.package.version into the scaffolded Cargo.toml.
        # (A synthetic placeholder crate would require regenerating Cargo.lock,
        # which conflicts with crane's `--locked` invocation.)
        if grep -q '^\[workspace\.package\]' $out/Cargo.toml; then
          sed -i '/^\[workspace\.package\]/a version = "0.0.0"' $out/Cargo.toml
        else
          printf '\n[workspace.package]\nversion = "0.0.0"\n' >> $out/Cargo.toml
        fi
      ''}
    '';

  extraSrcRoots = map (path: toString (scaffoldedSrc + "/${path}")) extraSrc;
  cleanSrc =
    if extraSrc == [] then craneLib.cleanCargoSource scaffoldedSrc
    else pkgs.lib.cleanSourceWith {
      src = pkgs.lib.cleanSource scaffoldedSrc;
      name = "source";
      filter = path: type:
        craneLib.filterCargoSources path type || builtins.any (root:
          path == root || pkgs.lib.hasPrefix "${root}/" path
        ) extraSrcRoots;
    };

  cargoExtraArgs =
    if buildPackages != []
    then builtins.concatStringsSep " " (map (p: "--package ${p}") buildPackages)
    else "";

  # implements: jig::spec::darwin-rustc-shim@28a4341349addbe05d9185816ea4191d116826f481d74925dad119607aa9b89f
  rustcShim = pkgs.writeShellScriptBin "rustc" ''
    if [ "$#" -gt 0 ]; then
      case "$1" in
        +*)
          shift
          export RUSTC_BOOTSTRAP=1
          ;;
      esac
    fi
    exec ${stableRustc}/bin/rustc "$@"
  '';

  commonArgs = {
    src = cleanSrc;
    inherit pname;
    strictDeps = true;
  } // pkgs.lib.optionalAttrs isAarch64Darwin {
    nativeBuildInputs = [ rustcShim ];
    buildInputs = [ pkgs.libiconv ];
    preBuild = ''
      export PATH=${rustcShim}/bin:$PATH
    '';
  } // pkgs.lib.optionalAttrs (cargoExtraArgs != "") {
    inherit cargoExtraArgs;
  };

  cargoArtifacts = craneLib.buildDepsOnly commonArgs;

  package = craneLib.buildPackage (commonArgs // {
    inherit cargoArtifacts;
  });

  clippy = craneLib.cargoClippy (commonArgs // {
    inherit cargoArtifacts;
    cargoClippyExtraArgs =
      (if cargoExtraArgs != "" then cargoExtraArgs else "--all-targets")
      + " -- --deny warnings";
  });

  fmt = craneLib.cargoFmt { inherit pname; src = cleanSrc; };

  # Empty workspaces (`members = []`) have no targets for cargo fmt/clippy/build
  # to operate on, so we skip these checks during onboarding. They come back
  # automatically once the user registers their first real crate.
  rustChecks =
    if isEmptyWorkspace then {}
    else {
      build = package;
      inherit clippy fmt;
    };
  rustPackages =
    if isEmptyWorkspace then {}
    else {
      ${pname} = package;
      default = package;
    };

in
{
  packages = rustPackages;

  checks = rustChecks
    // (extraChecks { inherit craneLib commonArgs cargoArtifacts; });

  devPackages = [
    pkgs.sccache
    pkgs.bacon
  ];

  # Expose crane's devShell builder so mkWorkspace can use it
  mkDevShell = { checks, packages, shellHook ? "" }: craneLib.devShell {
    inherit checks packages shellHook;
  };
}
