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

    [packs]
    custom_paths = ["~/.config/dcg/packs/*.yaml"]
  '';

  home.file.".config/dcg/packs/wsl.yaml".text = ''
    schema_version: 1
    id: local.wsl
    name: WSL distro disk
    version: 1.0.0
    keywords: [wsl]
    destructive_patterns:
      - name: manage-vhdx
        pattern: '\bwsl(?:\.exe)?\b[^\n;&|]*\s--manage\s[^\n;&|]*\s(?:--set-sparse|-s|--resize|--move)\b'
        severity: critical
        description: wsl --manage --set-sparse, --resize and --move rewrite the distro's ext4.vhdx and broke it once
        explanation: Only the user runs these, by hand from Windows.
  '';

  # force: `dcg allow` rewrites this file in place, which would make the next switch abort on a clobber
  home.file.".config/dcg/allowlist.toml" = {
    force = true;
    text = ''
      [[allow]]
      rule = "heredoc.posix:inline-launcher-unverified"
      reason = "inline code run through a variable or substituted interpreter is routine agent work here; destructive embedded code still blocks under its refined rule id"

      [[allow]]
      rule = "core.filesystem:redirect-truncate-dynamic-path"
      reason = "redirects to loop variables and dynamic paths are routine; credential-file-write and git-internals-write still block sensitive targets"

      [[allow]]
      rule = "core.filesystem:redirect-truncate-root-home"
      reason = "overwriting existing project and log files under home with > is routine; credential-file-write and git-internals-write still block sensitive targets"

      [[allow]]
      rule = "core.filesystem:rm-recursive-general"
      reason = "removing untracked or scratch subdirectories with rm -r (without -f) is routine; rm -rf stays blocked"

      [[allow]]
      rule = "core.filesystem:rm-recursive-root-home"
      reason = "removing untracked or scratch subdirectories under home with rm -r (without -f) is routine; rm -rf stays blocked"

      [[allow]]
      rule = "core.filesystem:mv-dynamic-path"
      reason = "moving files in loops or through path variables is routine"

      [[allow]]
      rule = "core.filesystem:mv-sensitive-source-root-home"
      reason = "moving files between /tmp, /mnt and project trees under home is routine"

      [[allow]]
      rule = "core.filesystem:find-delete-general"
      reason = "scoped find -delete on relative project subdirectories is routine; find-delete-root-home stays blocked"

      [[allow]]
      rule = "heredoc.python:os_remove"
      reason = "single-file os.remove in inline python matches allowed plain rm; shutil.rmtree stays blocked"

      [[allow]]
      rule = "heredoc.python:os_unlink"
      reason = "single-file os.unlink in inline python matches allowed plain rm; shutil.rmtree stays blocked"

      [[allow]]
      rule = "heredoc.python:os_rmdir"
      reason = "empty-directory os.rmdir in inline python matches allowed plain rmdir; shutil.rmtree stays blocked"

      [[allow]]
      rule = "core.filesystem:tar-exec-unverified"
      reason = "tar with command substitution for file lists is routine snapshot work"

      [[allow]]
      rule = "core.filesystem:sed-exec-unverified"
      reason = "sed with computed line ranges is routine"

      [[allow]]
      rule = "heredoc.posix:substitution-unverified"
      reason = "inline scripts combined with shell arguments or command substitutions are routine"

      [[allow]]
      rule = "heredoc.powershell:substitution-unverified"
      reason = "C++ mangled symbols in inline python are misclassified as PowerShell substitutions"

      [[allow]]
      rule = "heredoc.shell:launcher-unverified"
      reason = "running a resolved binary path from a variable with --python is routine"

      [[allow]]
      rule = "heredoc.shell:incomplete-analysis"
      reason = "compound shell loops combined with heredocs are routine"

      [[allow]]
      rule = "windows.filesystem:windows-filesystem-semantic-unverified"
      reason = "Windows path strings inside reverse-engineering scripts on Linux are not Windows filesystem commands"
    '';
  };
}
