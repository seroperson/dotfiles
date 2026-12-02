<# : cmd.exe hands this file to PowerShell, which reads these batch lines as a comment
@echo off
setlocal
set "RESTORE_SELF=%~f0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "iex ([IO.File]::ReadAllText($env:RESTORE_SELF))"
set "restore_rc=%errorlevel%"
pause
exit /b %restore_rc%
#>

# Logical recovery of a trusted home snapshot, not an image restore
$Distro = 'archlinux-home-recovery'
$User = 'seroperson'
$ProxyPort = 10808

$Bash = @'
set -euo pipefail
home=/home/$RESTORE_USER
state=/var/lib/wsl-home-recovery
repo=${RESTORE_REPO:-$state/unpacked/repo}

if [ -n "${RESTORE_PROXY:-}" ]; then
  export http_proxy=$RESTORE_PROXY https_proxy=$RESTORE_PROXY HTTP_PROXY=$RESTORE_PROXY HTTPS_PROXY=$RESTORE_PROXY
fi

restore_home_snapshot() {
  local repo=$1 home=$2 target=$3 snapshot=${RESTORE_SNAPSHOT:-} size budget available filesystem
  if [[ -n $snapshot ]]; then
    [[ $snapshot =~ ^[0-9a-f]{64}$ ]] || { echo 'Expected a full snapshot ID' >&2; return 1; }
    restic -r "$repo" --no-lock cat snapshot "$snapshot" |
      jq -e --arg home "$home" '.paths | index($home) != null' >/dev/null || return 1
  else
    snapshot=$(restic -r "$repo" --no-lock snapshots --path "$home" --tag wsl-home-complete --latest 1 --group-by '' --json |
      jq -er 'if length == 1 then .[0].id else error("no complete home snapshot") end') || return 1
  fi
  size=$(restic -r "$repo" --no-lock stats --mode restore-size --json "$snapshot" | jq -er '.total_size | numbers | select(. >= 0)') || return 1
  if [[ $target == / ]]; then
    case $(findmnt -nro FSTYPE -T "${RESTORE_LOCATION:?missing Windows install location}") in
      9p|drvfs) ;;
      *) echo 'Cannot verify the backing Windows filesystem' >&2; return 1 ;;
    esac
  fi
  budget=$((size + (size + 19) / 20 + 4 * 1024 ** 3))
  for filesystem in "$target" "${RESTORE_LOCATION:-$target}"; do
    while [[ ! -e $filesystem ]]; do filesystem=$(dirname -- "$filesystem"); done
    available=$(df -B1 --output=avail -- "$filesystem" | tail -1) || return 1
    (( available >= budget )) || { echo "Need $budget bytes on $filesystem; $available available" >&2; return 1; }
  done
  printf 'Verified capacity for snapshot %s: %s restore bytes plus headroom\n' "$snapshot" "$size"
  restic -r "$repo" --no-lock restore "$snapshot" --include "$home" --target "$target" --verify
}

case "$1" in
system)
  pacman-key --init
  pacman-key --populate archlinux
  pacman -Syu --noconfirm --needed base-devel git nix openssh sudo vim restic jq
  sed -i 's/^#en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
  locale-gen
  getent group docker >/dev/null || groupadd -g 1001 docker
  useradd -m -u 1000 -U -G wheel,docker -s /bin/bash "$RESTORE_USER"
  echo '%wheel ALL=(ALL:ALL) NOPASSWD: ALL' > /etc/sudoers.d/wheel
  chmod 440 /etc/sudoers.d/wheel
  cat > /etc/wsl.conf <<EOF
[boot]
systemd=true
[user]
default=$RESTORE_USER
[interop]
appendWindowsPath=false
EOF

  # Restored units may predate the guards in nix/backup.nix
  runuser -u "$RESTORE_USER" -- mkdir -p "$home/.local/state"
  runuser -u "$RESTORE_USER" -- touch "$home/.local/state/wsl-backup.paused"
  touch /etc/wsl-backup-recovery.paused
  for unit in {restic-backups-local,restic-check-local,wsl-backup-archive}.{timer,service}; do
    dropin=/etc/systemd/user/$unit.d
    mkdir -p "$dropin"
    cat > "$dropin/99-restore-destination.conf" <<EOF
[Unit]
ConditionPathExists=!%h/.local/state/wsl-backup.paused
ConditionPathExists=!/etc/wsl-backup-recovery.paused
AssertPathExists=!%h/.config/systemd/user/restic-backups-local.service.d/95-tier-a-excludes.conf
EOF
  done
  systemctl enable nix-daemon.service
  if [ -n "${RESTORE_PROXY:-}" ]; then
    mkdir -p /etc/systemd/system/nix-daemon.service.d
    printf '[Service]\n' > /etc/systemd/system/nix-daemon.service.d/proxy.conf
    for v in https_proxy http_proxy HTTPS_PROXY HTTP_PROXY; do
      printf 'Environment="%s=%s"\n' "$v" "$RESTORE_PROXY" >> /etc/systemd/system/nix-daemon.service.d/proxy.conf
    done
  fi
  install -d -m700 "$state"
  ;;
unpack)
  if [ -n "${RESTORE_ARCHIVE:-}" ]; then
    mkdir "$state/unpacked"
    tar -xf "$RESTORE_ARCHIVE" -C "$state/unpacked" repo
  fi
  ;;
checkpw)
  restic -r "$repo" --no-lock snapshots --path "$home" --group-by '' --latest 10 --json |
    jq -r '.[] | [.time, .id, ((.tags // []) | join(","))] | @tsv'
  ;;
restore)
  restore_home_snapshot "$repo" "$home" /
  # Do not pass the repository password to package installation hooks.
  unset RESTIC_PASSWORD
  test -f "$home/.dotfiles/flake.nix"
  if [ -n "${RESTORE_ARCHIVE:-}" ]; then rm -rf -- "$state/unpacked"; fi
  runuser -u "$RESTORE_USER" -- mkdir -p "$home/.local/state/nix/profiles"
  pkgs=$home/.local/state/wsl-restore
  if [ -s "$pkgs/pacman-native.txt" ]; then
    sort -u "$pkgs/pacman-native.txt" > "$state/native.sorted"
    pacman -Slq | sort -u > "$state/available.sorted"
    comm -12 "$state/native.sorted" "$state/available.sorted" | xargs -r pacman -S --noconfirm --needed
  fi
  if [ -s "$pkgs/pacman-foreign.txt" ]; then
    echo "AUR packages to reinstall by hand: $(tr '\n' ' ' < "$pkgs/pacman-foreign.txt")"
  fi
  ;;
home)
  export USER=$RESTORE_USER HOME=$home
  export NIX_CONFIG="extra-experimental-features = nix-command flakes"
  mkdir -p "$home/.local/state/wsl-restore"
  nix build --impure --out-link "$home/.local/state/wsl-restore/activation" "$home/.dotfiles#homeConfigurations.$RESTORE_USER.activationPackage"
  ;;
*) echo "unknown restore stage: $1" >&2; exit 1 ;;
esac
'@

$ErrorActionPreference = 'Stop'
$env:WSL_UTF8 = '1'
[Console]::OutputEncoding = [Text.Encoding]::UTF8

function Invoke-Wsl {
  & wsl.exe @args
  if ($LASTEXITCODE -ne 0) { throw "wsl.exe $args failed with exit code $LASTEXITCODE" }
}

function Invoke-Stage([string]$Stage, [string]$As) {
  Write-Host "`n==> $Stage" -ForegroundColor Cyan
  $scriptPath = Invoke-Wsl -d $Distro -u root --exec wslpath -a $ScriptFile
  # Stdout is progress, not a return value: @('output', $false) is truthy
  & wsl.exe -d $Distro -u $As --exec bash $scriptPath $Stage | Out-Host
  if ($Stage -eq 'checkpw' -and $LASTEXITCODE -eq 12) { return $false }
  if ($LASTEXITCODE -ne 0) { throw "$Stage failed with exit code $LASTEXITCODE" }
  if ($Stage -eq 'checkpw') { return $true }
}

function Read-Password([string]$Prompt) {
  $secure = Read-Host $Prompt -AsSecureString
  $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
  try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
  finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
}

function Assert-FreshTarget {
  # wsl -l can fail on an empty host. Check registrations without starting
  # any guest or relying on a localized 'no distributions' message
  $registry = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss'
  if (Test-Path -LiteralPath $registry) {
    $registered = @(Get-ChildItem -LiteralPath $registry | Where-Object { $_.PSChildName -as [guid] })
    if ($registered.Count) { throw 'Use a clean WSL account with no registered distros. No in-place restore or resume.' }
  }
}

function Invoke-RecoveryStages {
  Invoke-Stage system root
  Invoke-Stage unpack root
  $env:RESTIC_PASSWORD = Read-Password 'restic password (from your password manager)'
  while (-not (Invoke-Stage checkpw root)) {
    $env:RESTIC_PASSWORD = Read-Password 'Wrong password, try again'
  }
  $env:RESTORE_SNAPSHOT = Read-Host 'Enter for newest wsl-home-complete snapshot; for untagged legacy media enter a FULL reviewed snapshot ID (recent IDs above)'
  Invoke-Stage restore root
  $env:RESTIC_PASSWORD = $null
  Invoke-Wsl --terminate $Distro
  Invoke-Stage home $User
}

$ScriptFile = $null
try {
  $BackupDir = Split-Path -Parent $env:RESTORE_SELF
  $Repo = Join-Path $BackupDir 'restic'
  $Archive = Join-Path $BackupDir 'wsl-backup.tar'
  $env:RESTORE_REPO = $null
  $env:RESTORE_ARCHIVE = $null
  $env:RESTORE_PROXY = $null
  $env:RESTIC_PASSWORD = $null
  # Archive mode needs both the restored home and a guest-side copy of the repo
  $NeededGiB = 8
  if (Test-Path -LiteralPath (Join-Path $Repo 'config') -PathType Leaf) {
    $env:RESTORE_REPO = $Repo
  } elseif (Test-Path -LiteralPath $Archive -PathType Leaf) {
    $env:RESTORE_ARCHIVE = $Archive
    $NeededGiB += [Math]::Ceiling((Get-Item -LiteralPath $Archive).Length / 1GB)
  } else {
    throw "No logical restore payload: neither restic/config nor wsl-backup.tar next to this file."
  }
  & wsl.exe --status | Out-Host
  if ($LASTEXITCODE -ne 0) { throw 'Install WSL, reboot if required, then run this launcher on the recovery host.' }
  Assert-FreshTarget
  $location = Join-Path $env:LOCALAPPDATA "wsl\$Distro"
  while ($true) {
    if (-not [IO.Path]::IsPathRooted($location) -or $location -notmatch '^[a-z]:[\\/]') {
      throw 'Select an absolute folder path on a local drive.'
    }
    $free = (Get-PSDrive $location.Substring(0, 1)).Free / 1GB
    if ($free -ge $NeededGiB) { break }
    $location = Read-Host ("{0:N0} GiB free for {1}, ~{2} GiB needed. New empty folder on another drive" -f $free, $location, $NeededGiB)
  }
  if (Test-Path -LiteralPath $location) { throw "Install location already exists: $location. Refusing to reuse it." }
  New-Item -ItemType Directory -Path $location -ErrorAction Stop | Out-Null
  Invoke-Wsl --install archlinux --name $Distro --location $location --no-launch --web-download

  if (Get-NetTCPConnection -State Listen -LocalPort $ProxyPort -ErrorAction SilentlyContinue) {
    $proxyHost = (Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway } | Select-Object -First 1).IPv4Address.IPAddress
    $env:RESTORE_PROXY = "http://${proxyHost}:$ProxyPort"
  }
  $env:RESTORE_USER = $User
  $env:RESTORE_LOCATION = $location
  $env:WSLENV = 'RESTIC_PASSWORD/u:RESTORE_REPO/p:RESTORE_ARCHIVE/p:RESTORE_USER/u:RESTORE_PROXY/u:RESTORE_SNAPSHOT/u:RESTORE_LOCATION/p'
  $ScriptFile = [IO.Path]::GetTempFileName()
  [IO.File]::WriteAllText($ScriptFile, ($Bash -replace "`r", ''), (New-Object Text.UTF8Encoding $false))

  Invoke-RecoveryStages
  Write-Host "Logical home recovery complete in $Distro. Home Manager was built, NOT activated." -ForegroundColor Green
  Write-Host "Review the restored checkout and its activation hooks (including Windows files/tasks), private modules and backup destination before manually running HOME_MANAGER_BACKUP_EXT=pre-restore ~/.local/state/wsl-restore/activation/activate in $Distro."
  Write-Host 'Backups remain paused. Install and inspect current guarded backup units, independently verify the destination, password, repository ID and write budget, and retire any legacy 95-tier-a-excludes.conf before considering removal of /etc/wsl-backup-recovery.paused and ~/.local/state/wsl-backup.paused.'
  Write-Host 'Windows settings, other filesystems, Docker volumes and machine services are not restored by this home backup.'
} catch {
  Write-Host "`nLogical restore failed: $_" -ForegroundColor Red
  Write-Host 'Inspect any partial recovery separately. This launcher never resumes or removes an existing distro.'
  exit 1
} finally {
  $env:RESTIC_PASSWORD = $null
  if ($ScriptFile) { Remove-Item -LiteralPath $ScriptFile -Force }
}
