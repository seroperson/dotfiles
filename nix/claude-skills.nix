# Design skills from github:nextlevelbuilder/ui-ux-pro-max-skill, referenced
# rather than vendored: it is ~5MB of upstream content that we never edit, and
# flake.lock is already how every other external source in this repo is pinned.
#
# All four agents share one skill set through ~/.claude/skills - pi points its
# skills path there (pi/settings.json), zcode its roots (zcode/config.json) and
# codex symlinks its whole skills dir at it (home.nix), which is why this cannot
# ride on Claude Code's plugin marketplace.
#
# To add or drop a skill, edit the list below. To move to a newer upstream:
# `nix flake update ui-ux-pro-max` (or `just update`, which bumps every input),
# then `just switch-linux`
{ lib, skillsSrc, ... }:
let
  enabled = [
    "banner-design"
    "brand"
    "design"
    "design-system"
    "slides"
    "ui-styling"
    "ui-ux-pro-max"
  ];
in
{
  # one symlink per skill rather than one for the whole directory, so
  # ~/.claude/skills stays a real directory with room for hand-written skills.
  # upstream ships the same .claude/skills/<name> layout we deploy to
  home.file = lib.genAttrs
    (map (name: ".claude/skills/${name}") enabled)
    (path: { source = "${skillsSrc}/${path}"; });
}
