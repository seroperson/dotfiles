#!/usr/bin/env bash
# Root-owned distro tuning home-manager cannot write; idempotent, `just wsl-system` reapplies it
set -euo pipefail

changed=()
put() {
  local content
  content=$(cat)
  if [ "$(cat "$1" 2>/dev/null)" != "$content" ]; then
    mkdir -p "$(dirname "$1")"
    printf '%s\n' "$content" > "$1"
    changed+=("$1")
  fi
}
touched() { printf '%s\n' "${changed[@]}" | grep -q "$@"; }

put /etc/sysctl.d/90-wsl.conf <<'EOF'
# WSL boots with 0; compaction builds the free 128K blocks that page reporting hands back to Windows
vm.compaction_proactiveness = 20
# zram-swap below makes swapping cheap, so anon pages weigh the same as page cache
vm.swappiness = 100
# and swap readahead buys nothing on zram
vm.page-cluster = 0
EOF

put /etc/systemd/system/zram-swap.service <<'EOF'
[Unit]
Description=Compressed swap in RAM

[Service]
Type=oneshot
RemainAfterExit=yes
# the swap outlives a distro restart while another distro keeps the WSL VM running
ExecCondition=/bin/sh -c '! grep -q ^/dev/zram /proc/swaps'
ExecStartPre=/usr/bin/modprobe zram
# --find, since zramctl --reset also removes the device
ExecStart=/bin/sh -c 'dev=$$(zramctl --find --size 8G) && mkswap $$dev && swapon --priority 100 $$dev'
ExecStop=/bin/sh -c 'for dev in $$(swapon --show=NAME --noheadings | grep zram); do swapoff $$dev && zramctl --reset $$dev; done'

[Install]
WantedBy=multi-user.target
EOF

# root level, since WSL keeps terminals and agents in /non-systemd, a sibling of
# system.slice that a CPUWeight inside system.slice would never be weighed against
put /etc/systemd/system/background.slice <<'EOF'
[Unit]
Description=Background work that yields the CPU

[Slice]
CPUWeight=20
EOF

put /etc/systemd/system/nix-daemon.service.d/background.conf <<'EOF'
[Service]
Slice=background.slice
EOF

# the user is not in trusted-users, so only the daemon's own config can add a substituter
# it names a private project, so it lives in the untracked private/ repo
substituter="$(dirname "$(readlink -f "$0")")/../private/nix-local.conf"
if [ -f "$substituter" ]; then
  put /etc/nix/local.conf <"$substituter"
  grep -qxF '!include local.conf' /etc/nix/nix.conf || {
    echo '!include local.conf' >> /etc/nix/nix.conf
    changed+=(/etc/nix/nix.conf)
  }
fi

sysctl -q -p /etc/sysctl.d/90-wsl.conf
systemctl daemon-reload
systemctl enable -q zram-swap.service
# a restart pulls swapped pages back into RAM or kills running builds, so only on a change
touched zram-swap && systemctl restart zram-swap.service
touched -e /etc/nix/ -e nix-daemon -e background.slice && systemctl restart nix-daemon.service

printf 'changed: %s\n' "${changed[@]:-nothing}"
