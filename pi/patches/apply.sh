#!/usr/bin/env bash
# Re-applies local patches to pi's self-managed extension tree
# (~/.pi/agent/npm/node_modules, written by `pi install`/`pi update`, so the
# files cannot be home.file targets). Run on every home-manager switch
# (home.nix applyPiPatches) and from the ~/.local/share/bin/pi wrapper right
# after tree-rewriting pi subcommands
#
# Every patch here is named <package>--<description>.patch, where <package> is
# the npm package directory under the extension root; scoped packages keep
# their @ and use - as the scope separator: @foo--bar--desc.patch targets
# @foo/bar. Patches apply with -p1 relative to the package directory
#
# Usage: apply.sh <extension-root> [patches-dir] [patch-bindir]

set -u
root="${1:?usage: apply.sh <extension-root> [patches-dir] [patch-bindir]}"
patches="${2:-$(cd "$(dirname "$0")" && pwd)}"
[ -n "${3:-}" ] && PATH="$3:$PATH"

status=0
for patch_file in "$patches"/*.patch; do
  [ -e "$patch_file" ] || continue
  name="$(basename "$patch_file")"
  pkg="${name%%--*}"
  case "$pkg" in
  @*)
    package="${name#*--}"
    pkg="$pkg/${package%%--*}"
    ;;
  esac
  dir="$root/$pkg"
  if [ ! -d "$dir" ]; then
    echo "pi-patches: $pkg is not installed, skipping $name" >&2
    continue
  fi
  if patch -d "$dir" -p1 --no-backup-if-mismatch --forward --dry-run --silent < "$patch_file" >/dev/null 2>&1; then
    patch -d "$dir" -p1 --no-backup-if-mismatch --forward --silent < "$patch_file" >/dev/null
    echo "pi-patches: applied $name to $pkg"
  elif patch -d "$dir" -p1 --no-backup-if-mismatch --reverse --dry-run --silent < "$patch_file" >/dev/null 2>&1; then
    : # already applied
  else
    echo "pi-patches: $name did NOT apply to $pkg (source changed? rebase the patch)" >&2
    status=1
  fi
done
exit $status
