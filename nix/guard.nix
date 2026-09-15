{ pkgs, dcgSrc, ... }:
let
  # tags lag the manifest badly upstream (newest tag v0.9.4 vs Cargo.toml
  # 0.14.3), so the flake input pins a commit and the version comes from there
  dcg = pkgs.unstable.rustPlatform.buildRustPackage {
    pname = "dcg";
    version = "0.14.3";
    src = dcgSrc;
    cargoLock.lockFile = "${dcgSrc}/Cargo.lock";
    # build.rs reads git metadata through vergen_gix, which a flake source
    # tarball does not carry; these are its documented override
    env = {
      DSR_RELEASE_GIT_SHA = "061426c8b0885fd2d65349c1d411c41ee419ba70";
      # build.rs asserts this equals v<Cargo version>, not a real upstream tag
      DSR_RELEASE_GIT_REF = "v0.14.3";
    };
    doCheck = false;
  };
in
{
  home.packages = [ dcg ] ++ pkgs.lib.optional pkgs.stdenv.isLinux pkgs.unstable.bubblewrap;

  home.file.".config/dcg/config.toml".text = ''
    [general]
    fail_closed = true
    unverified_decision = "deny"
    # every hook run otherwise re-registers dcg in claude/settings.json under a
    # raw store path, which a later nix GC breaks; the hook is declared there
    self_heal_hook = false
  '';
}
