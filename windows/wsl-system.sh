#!/usr/bin/env bash
# Root-owned distro tuning home-manager cannot write; idempotent, nix/wsl.nix runs it on every switch
set -euo pipefail

if [ "$#" -ne 1 ]; then
  printf 'usage: %s {EARLYOOM_BINARY|--trim-guard-only}\n' "$0" >&2
  exit 1
fi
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
# docker and gitlab-runner are pacman packages a fresh distro may not have yet
has_unit() { systemctl cat "$1" >/dev/null 2>&1; }

windows=$(dirname "$(readlink -f "$0")")
legacy_disk=false
if /usr/bin/bash "$windows/wsl-trim-guard.sh" legacy-eligible; then
  legacy_disk=true
else
  echo 'wsl-system: leaving root storage configuration and timers untouched' >&2
fi

install_trim_guard() {
  install -d -o root -g root -m 0755 /usr/local/libexec
  install -C -o root -g root -m 0644 "$windows/wsl-disk-layout.ps1" /usr/local/libexec/wsl-disk-layout.ps1
  install -C -o root -g root -m 0755 "$windows/wsl-trim-guard.sh" /usr/local/libexec/wsl-trim-guard
  put /etc/systemd/system/fstrim.service.d/override.conf <<'EOF'
[Service]
ExecStart=
ExecStart=/usr/local/libexec/wsl-trim-guard scheduled
EOF
}

if [ "$1" = --trim-guard-only ]; then
  "$legacy_disk" || exit 1
  install_trim_guard
  systemctl daemon-reload
  exit
fi

if ! earlyoom=$(readlink -e "$1") || [ ! -x "$earlyoom" ]; then
  printf 'earlyoom: executable not found: %s\n' "$1" >&2
  exit 1
fi
"$earlyoom" -v
earlyoom_help=$("$earlyoom" --help 2>&1)
for option in --sort-by-rss --dryrun; do
  if ! grep -Fq -- "$option" <<<"$earlyoom_help"; then
    printf 'earlyoom: required option not supported: %s\n' "$option" >&2
    exit 1
  fi
done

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

put /etc/systemd/system/earlyoom.service <<EOF
[Unit]
Description=Early memory exhaustion guard

[Service]
ExecStart=$earlyoom -m 15,10 -s 100,100 --sort-by-rss -r 60
Restart=always
RestartSec=1s
DynamicUser=true
AmbientCapabilities=CAP_KILL CAP_IPC_LOCK
CapabilityBoundingSet=CAP_KILL CAP_IPC_LOCK
Nice=-20
OOMScoreAdjust=-100
ProtectSystem=strict
ProtectHome=true
PrivateDevices=true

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

# pekingese-showdown's local CI gate builds through the daemon and needs a full share, only CI job containers yield
put /etc/systemd/system/nix-daemon.service.d/background.conf <<'EOF'
[Service]
Slice=system.slice
EOF

if "$legacy_disk"; then
  # systemd counts WSL as a container and fstrim skips containers, yet / here is a real ext4.vhdx
  for unit in fstrim.timer fstrim.service; do
    put /etc/systemd/system/$unit.d/wsl.conf <<'EOF'
[Unit]
ConditionVirtualization=
EOF
  done
  # nothing caps Linux free space at D:'s, so deleted data must not hold D: space for a week;
  # three trims a day hand freed blocks back to Windows sooner (owner, 2026-11-20)
  rm -f /etc/systemd/system/fstrim.timer.d/daily.conf
  put /etc/systemd/system/fstrim.timer.d/thrice-daily.conf <<'EOF'
[Timer]
OnCalendar=
OnCalendar=*-*-* 00,08,16:00:00
EOF
  install_trim_guard

  # continuous discard would punch a hole per freed block into the vhdx, so the three-times-a-day fstrim batches it instead
  # WSL reads it at distro start, a change applies after `wsl --terminate archlinux`
  put /etc/wsl.conf <<'EOF'
[boot]
command="mount -o remount,nodiscard /"
systemd=true
[user]
default=seroperson
[interop]
appendWindowsPath=false
EOF
fi

private="$(dirname "$(readlink -f "$0")")/../private"

# the user is not in trusted-users, so only the daemon's own config can add a substituter
# it names a private project, so it lives in the untracked private/ repo
substituter="$private/nix-local.conf"
if [ -f "$substituter" ]; then
  put /etc/nix/local.conf <"$substituter"
  grep -qxF '!include local.conf' /etc/nix/nix.conf || {
    echo '!include local.conf' >> /etc/nix/nix.conf
    changed+=(/etc/nix/nix.conf)
  }
fi

put /etc/nix/agents.conf <<'EOF'
extra-substituters = https://cache.numtide.com
extra-trusted-public-keys = niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g=
EOF
grep -qxF '!include agents.conf' /etc/nix/nix.conf || {
  printf '%s\n' '!include agents.conf' >> /etc/nix/nix.conf
  changed+=(/etc/nix/nix.conf)
}

# each nix client reads it on startup, so unlike the daemon settings it needs no restart and stays out of changed
printf 'warn-large-path-threshold = 2G\n' > /etc/nix/client.conf
grep -qxF '!include client.conf' /etc/nix/nix.conf || echo '!include client.conf' >> /etc/nix/nix.conf

# json-file, the default, never rotates container logs
# the runner's cgroup_parent covers only CI jobs, this moves compose containers into background.slice too
put /etc/docker/daemon.json <<'EOF'
{
  "log-driver": "local",
  "cgroup-parent": "background.slice"
}
EOF

# it carries the runner token, so it lives in private/ too; put keeps the mode of the packaged file
runner="$private/gitlab-runner.toml"
if [ -f "$runner" ] && has_unit gitlab-runner.service; then
  chmod 600 /etc/gitlab-runner/config.toml
  put /etc/gitlab-runner/config.toml <"$runner"
fi

sysctl -q -p /etc/sysctl.d/90-wsl.conf
systemctl daemon-reload
systemctl enable -q earlyoom.service
if touched earlyoom.service; then
  systemctl restart earlyoom.service
else
  systemctl start earlyoom.service
fi
systemctl is-enabled --quiet earlyoom.service
systemctl is-active --quiet earlyoom.service
systemctl enable -q zram-swap.service
if "$legacy_disk"; then
  if [[ -f /etc/systemd/system/arch-retain-blocks.service ]]; then
    systemctl enable -q --now arch-retain-blocks.service
    systemctl disable -q --now fstrim.timer
  else
    systemctl enable -q --now fstrim.timer
    touched fstrim.timer.d/ && systemctl restart fstrim.timer
  fi
fi
# the Arch WSL image masks it to spare WSLg's /tmp/.X11-unix, but guiApplications=false and /tmp sits on the vhdx
systemctl unmask -q systemd-tmpfiles-clean.service
systemctl start systemd-tmpfiles-clean.timer
# a restart pulls swapped pages back into RAM or kills running builds, so only on a change
touched zram-swap && systemctl restart zram-swap.service
touched -e /etc/nix/ -e nix-daemon -e background.slice && systemctl restart nix-daemon.service
if has_unit docker.service; then
  touched /etc/docker/ && systemctl try-restart docker.service
  systemctl enable -q --now docker.service
fi
# the runner reloads config.toml by itself
[ -f "$runner" ] && has_unit gitlab-runner.service && systemctl enable -q --now gitlab-runner.service

printf 'changed: %s\n' "${changed[@]:-nothing}"
