<# : cmd.exe hands this file to PowerShell, which reads these batch lines as a comment
@echo off
powershell -NoProfile -ExecutionPolicy Bypass -Command "$env:RESTORE_SELF='%~f0'; iex ([IO.File]::ReadAllText('%~f0'))"
pause
exit /b
#>

# Rebuilds the archlinux WSL distro from the restic repo lying next to this file

$Distro = 'archlinux'
$User = 'seroperson'
$NeededGiB = 160
$ProxyPort = 10808

$Bash = @'
set -euo pipefail

home=/home/$RESTORE_USER
marker=/var/lib/wsl-restore/restored
unpacked=/var/tmp/wsl-restore
repo=${RESTORE_REPO:-$unpacked/repo}

if [ -n "${RESTORE_PROXY:-}" ]; then
  export http_proxy=$RESTORE_PROXY https_proxy=$RESTORE_PROXY HTTP_PROXY=$RESTORE_PROXY HTTPS_PROXY=$RESTORE_PROXY
fi

case "$1" in
system)
  pacman-key --init
  pacman-key --populate archlinux
  pacman -Syu --noconfirm --needed base-devel git nix openssh sudo vim restic

  sed -i 's/^#en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
  locale-gen

  getent group docker >/dev/null || groupadd -g 1001 docker
  id "$RESTORE_USER" >/dev/null 2>&1 || useradd -u 1000 -U -G wheel,docker -s /bin/bash "$RESTORE_USER"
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

  systemctl enable nix-daemon.service
  mkdir -p /var/lib/systemd/linger
  touch "/var/lib/systemd/linger/$RESTORE_USER"

  if [ -n "${RESTORE_PROXY:-}" ]; then
    mkdir -p /etc/systemd/system/nix-daemon.service.d
    printf '[Service]\n' > /etc/systemd/system/nix-daemon.service.d/proxy.conf
    for v in https_proxy http_proxy HTTPS_PROXY HTTP_PROXY; do
      printf 'Environment="%s=%s"\n' "$v" "$RESTORE_PROXY" >> /etc/systemd/system/nix-daemon.service.d/proxy.conf
    done
  fi
  ;;

unpack)
  if [ -n "${RESTORE_ARCHIVE:-}" ] && [ ! -e "$marker" ] && [ ! -e "$unpacked/.done" ]; then
    rm -rf "$unpacked"
    mkdir -p "$unpacked"
    tar -xf "$RESTORE_ARCHIVE" -C "$unpacked"
    touch "$unpacked/.done"
  fi
  ;;

checkpw)
  [ -e "$marker" ] || restic -r "$repo" --no-lock cat config >/dev/null
  ;;

restore)
  if [ ! -e "$marker" ]; then
    # --no-lock keeps a read-only backup medium usable
    restic -r "$repo" --no-lock restore latest --target /
    mkdir -p "$(dirname "$marker")"
    touch "$marker"
  fi
  rm -rf "$unpacked"

  # ~/.local/state/nix is excluded from the backup, and home-manager refuses to
  # activate without its profiles directory
  install -d -o "$RESTORE_USER" -g "$RESTORE_USER" "$home/.local/state/nix/profiles"

  pkgs=$home/.local/state/wsl-restore
  if [ -s "$pkgs/pacman-native.txt" ]; then
    comm -12 <(sort "$pkgs/pacman-native.txt") <(pacman -Slq | sort -u) |
      xargs -r pacman -S --noconfirm --needed
  fi
  if [ -s "$pkgs/pacman-foreign.txt" ]; then
    echo "AUR packages to reinstall by hand: $(tr '\n' ' ' < "$pkgs/pacman-foreign.txt")"
  fi
  ;;

home)
  # the distro was just restarted, and nix needs nix-daemon up
  systemctl is-system-running --wait >/dev/null || true
  XDG_RUNTIME_DIR=/run/user/$(id -u)
  export USER=$RESTORE_USER HOME=$home XDG_RUNTIME_DIR
  export NIX_CONFIG="extra-experimental-features = nix-command flakes"
  activate=$(nix build --no-link --print-out-paths "$home/.dotfiles#homeConfigurations.$RESTORE_USER.activationPackage")
  HOME_MANAGER_BACKUP_EXT=pre-restore "$activate/activate"
  ;;

finish)
  zsh=$home/.nix-profile/bin/zsh
  grep -qxF "$zsh" /etc/shells || echo "$zsh" >> /etc/shells
  usermod -s "$zsh" "$RESTORE_USER"
  bash "$home/.dotfiles/windows/wsl-system.sh" "$home/.nix-profile/bin/earlyoom"
  ;;
esac
'@

$ErrorActionPreference = 'Stop'
$env:WSL_UTF8 = '1'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$BackupDir = Split-Path -Parent $env:RESTORE_SELF
$Repo = Join-Path $BackupDir 'restic'

# stderr redirection of a native command throws under 'Stop' in Windows PowerShell
function Test-Native {
  $ErrorActionPreference = 'Continue'
  & $args[0] $args[1..($args.Count - 1)] *> $null
  $LASTEXITCODE -eq 0
}

function Invoke-Wsl {
  & wsl.exe @args
  if ($LASTEXITCODE -ne 0) { throw "wsl.exe $args failed with exit code $LASTEXITCODE" }
}

function Invoke-Stage([string]$Stage, [string]$As) {
  Write-Host "`n==> $Stage" -ForegroundColor Cyan
  $script = & wsl.exe -d $Distro -u root --exec wslpath -a $ScriptFile
  & wsl.exe -d $Distro -u $As --exec bash $script $Stage
  $LASTEXITCODE -eq 0
}

function Read-Password([string]$Prompt) {
  $secure = Read-Host $Prompt -AsSecureString
  [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure))
}

try {
  $Archive = Join-Path $BackupDir 'wsl-backup.tar'
  if (Test-Path (Join-Path $Repo 'config')) {
    $env:RESTORE_REPO = $Repo
  } elseif (Test-Path $Archive) {
    $env:RESTORE_ARCHIVE = $Archive
  } else {
    throw "neither a 'restic' folder nor wsl-backup.tar next to this file"
  }

  if (-not (Test-Native wsl.exe --status)) {
    Write-Host 'Installing WSL (needs admin)...'
    $p = Start-Process wsl.exe -ArgumentList '--install', '--no-distribution' -Verb RunAs -Wait -PassThru
    if ($p.ExitCode -ne 0) { throw "wsl --install --no-distribution failed with exit code $($p.ExitCode)" }
    Write-Host 'WSL installed. Reboot Windows, then run this file again.' -ForegroundColor Yellow
    return
  }

  $existing = @(& wsl.exe -l -q) | ForEach-Object { $_.Trim() }
  if ($existing -notcontains $Distro) {
    $location = Join-Path $env:LOCALAPPDATA "wsl\$Distro"
    $free = (Get-PSDrive $location.Substring(0, 1)).Free / 1GB
    while ($free -lt $NeededGiB) {
      $location = Read-Host ("{0:N0} GiB free for {1}, ~{2} GiB needed. Folder to install the distro into" -f $free, $location, $NeededGiB)
      $free = (Get-PSDrive $location.Substring(0, 1)).Free / 1GB
    }
    Write-Host "Installing $Distro into $location..."
    # wsl checks that --location exists only after downloading the whole image
    New-Item -ItemType Directory -Path $location -Force | Out-Null
    Invoke-Wsl --install $Distro --name $Distro --location $location --no-launch --web-download
    Invoke-Wsl -d $Distro -u root --exec mkdir -p /var/lib/wsl-restore
  } elseif (Test-Native wsl.exe -d $Distro -u root --exec test -d /var/lib/wsl-restore) {
    Write-Host "$Distro already exists - resuming the restore into it" -ForegroundColor Yellow
  } else {
    throw "a $Distro distro not created by this script already exists - unregister or rename it first"
  }

  $wslconfig = Join-Path $BackupDir 'wslconfig'
  if ($env:RESTORE_ARCHIVE -and -not (Test-Path $wslconfig)) {
    $wslconfig = Join-Path $env:TEMP 'wslconfig'
    Test-Native tar.exe -xqf $Archive -C $env:TEMP wslconfig | Out-Null
  }
  if ((Test-Path $wslconfig) -and (Get-Item $wslconfig).Length -gt 0 -and -not (Test-Path "$env:USERPROFILE\.wslconfig")) {
    Copy-Item $wslconfig "$env:USERPROFILE\.wslconfig"
    Write-Host "Copied .wslconfig - check its memory= against this machine's RAM" -ForegroundColor Yellow
  }

  # without the default animation mask every app reads prefers-reduced-motion
  reg add 'HKCU\Control Panel\Desktop' /v UserPreferencesMask /t REG_BINARY /d 9e3e078012000000 /f | Out-Null
  reg add 'HKCU\Control Panel\Desktop\WindowMetrics' /v MinAnimate /t REG_SZ /d 1 /f | Out-Null

  # WSL runs behind NAT, so the proxy is reached through the host's LAN address
  if (Get-NetTCPConnection -State Listen -LocalPort $ProxyPort -ErrorAction SilentlyContinue) {
    $proxyHost = (Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway } | Select-Object -First 1).IPv4Address.IPAddress
    $env:RESTORE_PROXY = "http://${proxyHost}:$ProxyPort"
    Write-Host "Using the proxy at $env:RESTORE_PROXY"
  }

  $env:RESTIC_PASSWORD = Read-Password 'restic password (from your password manager)'
  $env:RESTORE_USER = $User
  $env:WSLENV = 'RESTIC_PASSWORD/u:RESTORE_REPO/p:RESTORE_ARCHIVE/p:RESTORE_USER/u:RESTORE_PROXY/u'

  $ScriptFile = Join-Path $env:TEMP 'restore-wsl.sh'
  [IO.File]::WriteAllText($ScriptFile, ($Bash -replace "`r", ''), (New-Object Text.UTF8Encoding $false))

  if (-not (Invoke-Stage system root)) { throw 'system setup failed' }
  if (-not (Invoke-Stage unpack root)) { throw 'unpacking wsl-backup.tar failed' }
  while (-not (Invoke-Stage checkpw root)) {
    $env:RESTIC_PASSWORD = Read-Password 'Wrong password, try again'
  }
  if (-not (Invoke-Stage restore root)) { throw 'restic restore failed' }

  # systemd=true from /etc/wsl.conf only applies to a freshly started distro
  Invoke-Wsl --terminate $Distro
  if (-not (Invoke-Stage home $User)) { throw 'home-manager activation failed' }
  if (-not (Invoke-Stage finish root)) { throw 'switching the login shell or windows/wsl-system.sh failed' }
  Invoke-Wsl --set-default $Distro
  Remove-Item $ScriptFile

  if ($BackupDir -ne 'D:\wsl-backups') {
    Write-Host "Note: hourly backups keep going to D:\wsl-backups\restic (nix/backup.nix), not $BackupDir" -ForegroundColor Yellow
  }
  Write-Host "`nDone. Still manual: pi install, just virtual-desktops, docker volumes and the atticd container (~/atticd/README.md)." -ForegroundColor Green
  & wsl.exe -d $Distro --cd '~'
} catch {
  Write-Host "`nRestore failed: $_" -ForegroundColor Red
  Write-Host 'Fix the cause and run this file again - finished steps are skipped.'
}
