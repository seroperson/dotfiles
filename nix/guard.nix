{ pkgs, binaryPackages, ... }:
{
  home.packages = [ binaryPackages.dcg ] ++ pkgs.lib.optional pkgs.stdenv.isLinux pkgs.unstable.bubblewrap;

  home.file.".config/dcg/config.toml".text = ''
    [general]
    fail_closed = true
    unverified_decision = "deny"
    # every hook run otherwise re-registers dcg in claude/settings.json under a
    # raw store path, which a later nix GC breaks; the hook is declared there
    self_heal_hook = false
  '';

  # force: `dcg allow` rewrites this file in place, which would make the next switch abort on a clobber
  home.file.".config/dcg/allowlist.toml" = {
    force = true;
    text = ''
      [[allow]]
      rule = "heredoc.posix:inline-launcher-unverified"
      reason = "inline code run through a variable or substituted interpreter is routine agent work here; destructive embedded code still blocks under its refined rule id"
    '';
  };
}
