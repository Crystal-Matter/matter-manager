#!/bin/sh
# Installs, upgrades or restores matter-manager on a Debian or Ubuntu server, or a Mac.
#
#   curl -fsSLO https://raw.githubusercontent.com/Crystal-Matter/matter-manager/main/scripts/install.sh
#   sh install.sh                         # install, or upgrade an installed manager
#   sh install.sh --restore backup.zip    # set up this server from a backup, a .zip
#                                         # from the manager or a .tar.gz from backup.sh
#   sh install.sh --password              # on a Mac, change the password to sign in with
#
# Run it as the user who'll look after the manager, not root: the manager and its
# bridges run as that user. It installs Docker when it's missing. Running it again
# upgrades the manager and keeps the settings in .env.
#
# On a Mac, Docker runs in a virtual machine. Matter needs that machine to be on your
# network itself, which Docker Desktop can't do, so this sets one up with Colima.
#
# Environment:
#   INSTALL_DIR    where docker-compose.yml and .env go (default ~/matter-manager)
#   MANAGER_HOME   where bridges and the manager's state live (default
#                  /opt/matter-manager, or where the backup's server kept them. On a
#                  Mac INSTALL_DIR/home, and it has to be in your home folder)
#   LAN_INTERFACE  on a Mac, the network interface to use, like en0 (default: the one
#                  that reaches the internet). Only used when first installing
#   COMPOSE_URL    the compose file to install (default: the main branch's)
set -eu

INSTALL_DIR=${INSTALL_DIR:-"$HOME/matter-manager"}
MANAGER_HOME_GIVEN=${MANAGER_HOME:-}
COMPOSE_URL=${COMPOSE_URL:-https://raw.githubusercontent.com/Crystal-Matter/matter-manager/main/docker-compose.yml}
MIN_COMPOSE=2.24.4
# the Colima virtual machine on a Mac, apart from any other the person has
VM=matter

mac=false
[ "$(uname -s)" != Darwin ] || mac=true
if [ "$mac" = true ]; then
  MANAGER_HOME=${MANAGER_HOME:-"$INSTALL_DIR/home"}
else
  MANAGER_HOME=${MANAGER_HOME:-/opt/matter-manager}
fi

say() { printf '%s\n' "$*"; }
fail() {
  printf 'install.sh: %s\n' "$*" >&2
  exit 1
}

# true when version $1 is at least $2
at_least() {
  [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n 1)" = "$2" ]
}

# a value quoted for sh -c
quote() {
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

# edits a file with sed. sed -i takes different arguments on Linux and macOS
edit() {
  edited=$1
  shift
  (umask 077 && sed "$@" "$edited" >"$edited.edit") || fail "couldn't edit $edited"
  # written over rather than moved, so the file keeps its owner and permissions
  cat "$edited.edit" >"$edited"
  rm -f "$edited.edit"
}

restore=""
new_password=false
while [ $# -gt 0 ]; do
  case "$1" in
    --restore)
      [ $# -ge 2 ] || fail "--restore needs the backup file"
      restore=$2
      shift 2
      ;;
    --password)
      [ "$mac" = true ] || fail "--password is for a Mac, here people sign in with their account on this server"
      new_password=true
      shift
      ;;
    -h | --help)
      sed -n '2,/^set /p' "$0" | sed -n 's/^# \{0,1\}//p'
      exit 0
      ;;
    *) fail "unknown option $1, see --help" ;;
  esac
done
if [ -n "$restore" ]; then
  [ -f "$restore" ] || fail "there's no backup at $restore"
  restore=$(cd "$(dirname "$restore")" && pwd)/$(basename "$restore")
fi

# -- this server --

user=$(id -un)
# the account's own ids: after joining the docker group below, id -g alone gives docker's
uid=$(id -u "$user")
gid=$(id -g "$user")
[ "$uid" -ne 0 ] || fail "run this as your own user, not root. The manager and its bridges run as the user who installs them"

debian_like() {
  [ -r /etc/os-release ] && grep -qiE '^(ID|ID_LIKE)=.*(debian|ubuntu)' /etc/os-release
}

# Docker, and the groups and time zone of a Linux server
prepare_linux() {
  if ! command -v curl >/dev/null 2>&1; then
    debian_like || fail "curl is missing, install it and run this again"
    say "Installing curl, sudo may ask for your password"
    sudo apt-get update -qq
    sudo apt-get install -y -qq curl ca-certificates >/dev/null
  fi

  if ! command -v docker >/dev/null 2>&1; then
    debian_like || fail "Docker is missing. This script installs it on Debian and Ubuntu, elsewhere install Docker first"
    say "Installing Docker with Docker's install script, sudo may ask for your password"
    curl -fsSL https://get.docker.com | sudo sh
  fi

  if ! getent group docker | cut -d: -f4 | tr ',' '\n' | grep -qx "$user"; then
    say "Adding $user to the docker group"
    sudo usermod -aG docker "$user"
  fi

  # A group added since this login session started doesn't apply to it. Run the rest
  # of the script in the docker group rather than asking to log out and back in.
  docker_gid=$(getent group docker | cut -d: -f3)
  [ -n "$docker_gid" ] || fail "there's no docker group on this server"
  if ! id -G | tr ' ' '\n' | grep -qx "$docker_gid"; then
    [ -z "${MM_INSTALL_REEXEC:-}" ] || fail "couldn't join the docker group, log out and back in, then run this again"
    script=$(cd "$(dirname "$0")" && pwd)/$(basename "$0")
    [ -f "$script" ] || fail "log out and back in so the docker group applies, then run this again"
    command="MM_INSTALL_REEXEC=1 INSTALL_DIR=$(quote "$INSTALL_DIR") COMPOSE_URL=$(quote "$COMPOSE_URL")"
    [ -z "$MANAGER_HOME_GIVEN" ] || command="$command MANAGER_HOME=$(quote "$MANAGER_HOME_GIVEN")"
    command="$command sh $(quote "$script")"
    [ -z "$restore" ] || command="$command --restore $(quote "$restore")"
    exec sg docker -c "$command"
  fi

  if ! docker info >/dev/null 2>&1; then
    say "Starting Docker"
    sudo systemctl enable --now docker >/dev/null 2>&1 || sudo service docker start >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      docker info >/dev/null 2>&1 && break
      sleep 1
    done
    docker info >/dev/null 2>&1 || fail "Docker isn't answering: sudo systemctl status docker shows why"
  fi

  shadow_gid=$(getent group shadow | cut -d: -f3 || true)
  if [ -z "$shadow_gid" ]; then
    say "Note: there's no shadow group, so signing in with this server's accounts won't be available. Set up a sign in provider instead, see the README"
  fi

  if ! ip -6 addr show scope link 2>/dev/null | grep -q 'inet6 fe80'; then
    say "Note: this server has no IPv6 link-local address. Matter needs IPv6, check it isn't turned off"
  fi

  timezone=$(timedatectl show -p Timezone --value 2>/dev/null || true)
  [ -n "$timezone" ] || timezone=$(cat /etc/timezone 2>/dev/null || echo UTC)
}

# -- a Mac's virtual machine --

in_vm() { colima ssh --profile "$VM" -- "$@" 2>/dev/null </dev/null; }

# the virtual machine's own address on the network, empty when it has none
vm_address() { in_vm ip -4 -o addr show dev col0 | awk '{sub(/\/.*/, "", $4); print $4; exit}'; }

vm_running() { colima status --profile "$VM" >/dev/null 2>&1; }

# Has macOS start the virtual machine when the Mac does, before anyone logs in. It's
# handed over straight away: started from here it would belong to this login session.
start_at_boot() {
  label=com.crystal-matter.matter-manager
  daemon="/Library/LaunchDaemons/$label.plist"
  log="$HOME/Library/Logs/matter-manager.log"
  # launchd's own PATH doesn't include Homebrew
  tools=$(dirname "$(command -v colima)"):$(dirname "$(command -v limactl)"):$(dirname "$(command -v docker)")
  mkdir -p "$HOME/Library/Logs"
  # made here so it's this user's, not root's
  touch "$log"
  plist=$(mktemp "${TMPDIR:-/tmp}/matter-manager.XXXXXX")
  # AbandonProcessGroup: the virtual machine outlives the command that starts it
  cat >"$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>UserName</key><string>$user</string>
  <key>ProgramArguments</key>
  <array>
    <string>$(command -v colima)</string>
    <string>start</string>
    <string>--profile</string>
    <string>$VM</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>HOME</key><string>$HOME</string>
    <key>USER</key><string>$user</string>
    <key>PATH</key><string>$tools:/usr/bin:/bin:/usr/sbin:/sbin</string>
  </dict>
  <key>WorkingDirectory</key><string>$HOME</string>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>60</integer>
  <key>AbandonProcessGroup</key><true/>
  <key>StandardErrorPath</key><string>$log</string>
</dict>
</plist>
PLIST

  if ! cmp -s "$plist" "$daemon" || ! launchctl print "system/$label" >/dev/null 2>&1; then
    say "Setting the virtual machine to start with this Mac, sudo may ask for your password"
    say "It restarts once now, which takes about a minute"
    sudo install -o root -g wheel -m 644 "$plist" "$daemon"
    sudo launchctl bootout "system/$label" >/dev/null 2>&1 || true
    if vm_running; then
      colima stop --profile "$VM" || fail "Colima couldn't stop the virtual machine, its output is above"
    fi
    # launchd can take a moment to let go of the previous one
    loaded=false
    for _ in 1 2 3 4 5; do
      if sudo launchctl bootstrap system "$daemon"; then
        loaded=true
        break
      fi
      sleep 2
    done
    [ "$loaded" = true ] || fail "macOS didn't accept $daemon, its output is above"
  elif ! vm_running; then
    say "Starting the virtual machine, sudo may ask for your password"
    sudo launchctl kickstart "system/$label"
  fi
  rm -f "$plist"

  # earlier versions started it at login instead
  agent="$HOME/Library/LaunchAgents/$label.plist"
  if [ -f "$agent" ]; then
    launchctl bootout "gui/$uid/$label" >/dev/null 2>&1 || true
    rm -f "$agent"
  fi

  for _ in $(seq 1 90); do
    ! vm_running || ! docker info >/dev/null 2>&1 || return 0
    sleep 2
  done
  fail "the virtual machine didn't start, $log shows why"
}

# Colima, and a virtual machine with its own address on the network
prepare_mac() {
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 13 ] || fail "this needs macOS 13 or newer"
  # the only folder the virtual machine shares with the Mac
  for folder in "$INSTALL_DIR" "$MANAGER_HOME"; do
    case "$folder" in
      "$HOME"/*) ;;
      *) fail "$folder has to be in your home folder, $HOME, on a Mac" ;;
    esac
  done

  missing=""
  command -v colima >/dev/null 2>&1 || missing="colima"
  command -v docker >/dev/null 2>&1 || missing="$missing docker"
  docker compose version >/dev/null 2>&1 || missing="$missing docker-compose"
  if [ -n "$missing" ]; then
    command -v brew >/dev/null 2>&1 || fail "Homebrew is missing, install it from https://brew.sh and run this again"
    say "Installing with Homebrew: $missing"
    # shellcheck disable=SC2086 # one formula per word
    brew install $missing
    # Homebrew's compose isn't where docker looks for plugins
    if ! docker compose version >/dev/null 2>&1; then
      plugins="${DOCKER_CONFIG:-$HOME/.docker}/cli-plugins"
      mkdir -p "$plugins"
      ln -sf "$(brew --prefix)/opt/docker-compose/bin/docker-compose" "$plugins/docker-compose"
    fi
  fi

  if ! colima list --json 2>/dev/null | grep -q "\"name\":\"$VM\""; then
    interface=${LAN_INTERFACE:-$(route -n get default 2>/dev/null | awk '/interface:/ {print $2}')}
    case "$interface" in
      en*) ;;
      *) fail "couldn't tell which network interface to use, a VPN may be on. Set it, like LAN_INTERFACE=en0 sh install.sh" ;;
    esac
    if networksetup -listallhardwareports | grep -A1 'Wi-Fi' | grep -q "Device: $interface\$"; then
      say "Note: this Mac is on Wi-Fi. Many Wi-Fi networks refuse a second address from one computer, use Ethernet if this doesn't work"
    fi
    say "Creating a virtual machine on $interface, sudo may ask for your password"
    # --port-forwarder none: forwarded connections would all seem to come from
    # 127.0.0.1, which the manager trusts as a proxy.
    # --network-preferred-route: Matter's IPv4 multicast uses the default route
    colima start --profile "$VM" --vm-type vz --mount-type virtiofs --cpu 2 --memory 2 --disk 20 \
      --network-address --network-mode bridged --network-interface "$interface" --network-preferred-route \
      --port-forwarder none --activate=false || fail "Colima couldn't start the virtual machine, its output is above"
  fi

  # this script's docker commands go to the virtual machine, others are unaffected
  unset DOCKER_HOST
  export DOCKER_CONTEXT="colima-$VM"
  start_at_boot

  address=""
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    address=$(vm_address)
    [ -z "$address" ] || break
    sleep 1
  done
  [ -n "$address" ] || fail "the virtual machine got no address on your network. If this Mac is on Wi-Fi, connect it with Ethernet. To create the machine again: colima delete --data $VM, then run this again"
  if ! in_vm ip -6 addr show dev col0 scope link | grep -q 'inet6 fe80'; then
    say "Note: the virtual machine has no IPv6 link-local address. Matter needs IPv6, check it isn't turned off"
  fi

  docker_gid=$(in_vm stat -c %g /var/run/docker.sock) || docker_gid=""
  [ -n "$docker_gid" ] || fail "couldn't read the Docker socket's group in the virtual machine"
  # accounts of the Mac can't be checked from Linux, see write_account
  shadow_gid=""
  timezone=$(readlink /etc/localtime | sed 's,.*/zoneinfo/,,')
  [ -n "$timezone" ] || timezone=UTC
}

# Asks for a password to sign in to the manager with. The manager checks it against
# passwd, shadow and group files like a Linux server's: macOS keeps its own
# passwords where only macOS can check them.
write_account() {
  say "Choose a password to sign in to the manager with, as $user. It's separate from your Mac's:"
  terminal=false
  if [ -t 0 ]; then
    terminal=true
    trap 'stty echo; exit 130' INT TERM
    stty -echo
  fi
  printf 'Password: '
  IFS= read -r password || true
  printf '\nAgain: '
  IFS= read -r again || true
  printf '\n'
  if [ "$terminal" = true ]; then
    stty echo
    trap - INT TERM
  fi
  [ "$password" = "$again" ] || fail "the passwords aren't the same, run this again"
  [ "${#password}" -ge 8 ] || fail "the password needs at least 8 characters, run this again"
  hash=$(printf '%s' "$password" | docker run --rm -i --network none --entrypoint mkpasswd "$(docker compose config --images | head -n 1)" -m sha512 -P 0)
  # shellcheck disable=SC2016 # the start of a SHA-512 hash, not a variable
  case "$hash" in '$6$'*) ;; *) fail "couldn't hash the password" ;; esac
  # a uid people's accounts have on Linux, macOS starts at 501
  (
    umask 077
    mkdir -p accounts
    printf '%s:x:1000:1000:%s:/:/bin/sh\n' "$user" "$(id -F | tr -d ':,')" >accounts/passwd
    printf '%s:x:1000:\n' "$user" >accounts/group
    printf '%s:%s:::::::\n' "$user" "$hash" >accounts/shadow
  )
}

if [ "$mac" = true ]; then prepare_mac; else prepare_linux; fi

compose=$(docker compose version --short 2>/dev/null | sed 's/^v//') || compose=""
if [ -z "$compose" ] || ! at_least "$compose" "$MIN_COMPOSE"; then
  [ "$mac" = false ] || fail "Docker compose ${compose:-is missing or} is too old, the manager needs $MIN_COMPOSE or newer. Update Docker Desktop, or run brew upgrade docker-compose"
  if dpkg -s docker.io >/dev/null 2>&1; then
    fail "this server has Debian's docker.io package, which is too old. Remove it with sudo apt remove docker.io docker-compose, then run this again to install Docker's own"
  fi
  [ -n "$compose" ] || fail "the Docker compose plugin is missing. Docker's install script includes it: curl -fsSL https://get.docker.com | sudo sh"
  fail "Docker compose $compose is too old, the manager needs $MIN_COMPOSE or newer. Update Docker: curl -fsSL https://get.docker.com | sudo sh"
fi

# -- a backup to restore --

running=""
if [ -n "$restore" ]; then
  # on disk rather than in /tmp, which can be small
  unpacked=$(mktemp -d "${TMPDIR:-/var/tmp}/matter-restore.XXXXXX")
  trap 'rm -rf "$unpacked"' EXIT
  if [ "$(head -c 2 "$restore")" = PK ]; then
    if ! command -v unzip >/dev/null 2>&1; then
      debian_like || fail "unzip is missing, install it and run this again"
      say "Installing unzip, sudo may ask for your password"
      sudo apt-get install -y -qq unzip >/dev/null
    fi
    unzip -q "$restore" -d "$unpacked" || fail "couldn't unpack $restore"
  else
    tar -xzf "$restore" -C "$unpacked" 2>/dev/null || fail "$restore isn't a matter-manager backup"
  fi
  info="$unpacked/matter-backup/backup-info"
  [ -f "$info" ] || fail "$restore isn't a matter-manager backup"
  value() { sed -n "s/^$1=//p" "$info"; }
  [ "$(value format)" = 1 ] || fail "$restore was made by a newer backup.sh, use the newest install.sh"
  if [ "$mac" = false ] && [ -z "$MANAGER_HOME_GIVEN" ]; then
    # a Mac's folders don't exist on a server
    case "$(value manager_home)" in /Users/*) ;; *) MANAGER_HOME=$(value manager_home) ;; esac
  fi
  running=$(value running)
  say "Restoring the backup of $(value hostname) from $(value created)"

  [ ! -f "$INSTALL_DIR/.env" ] || fail "$INSTALL_DIR already has a manager, restore into another INSTALL_DIR or remove it first"
  if [ -d "$MANAGER_HOME" ] && [ -n "$(ls -A "$MANAGER_HOME" 2>/dev/null)" ]; then
    fail "$MANAGER_HOME isn't empty, restore into another MANAGER_HOME or remove it first"
  fi
fi

# -- files --

mkdir -p "$MANAGER_HOME" 2>/dev/null || true
if [ ! -d "$MANAGER_HOME" ] || [ ! -w "$MANAGER_HOME" ]; then
  say "Creating $MANAGER_HOME, sudo may ask for your password"
  sudo mkdir -p "$MANAGER_HOME"
  sudo chown "$uid:$gid" "$MANAGER_HOME"
fi

mkdir -p "$INSTALL_DIR"
cd "$INSTALL_DIR"

if [ -n "$restore" ] && [ -f "$unpacked/matter-backup/install/.env" ]; then
  cp "$unpacked/matter-backup/install/.env" .env
fi
if [ -n "$restore" ] && [ -f "$unpacked/matter-backup/install/docker-compose.yml" ]; then
  cp "$unpacked/matter-backup/install/docker-compose.yml" docker-compose.yml
else
  say "Downloading docker-compose.yml to $INSTALL_DIR"
  curl -fsSL "$COMPOSE_URL" -o docker-compose.yml.new || fail "couldn't download $COMPOSE_URL"
  if [ -f docker-compose.yml ] && ! cmp -s docker-compose.yml docker-compose.yml.new; then
    cp docker-compose.yml docker-compose.yml.previous
    say "The compose file changed, the previous one is in docker-compose.yml.previous"
  fi
  mv docker-compose.yml.new docker-compose.yml
fi

if [ -n "$restore" ]; then
  say "Restoring bridges and the manager's state to $MANAGER_HOME"
  cp -a "$unpacked/matter-backup/home/." "$MANAGER_HOME/"
fi

# adds a setting to .env unless it's already there, so changes made by hand stay
setting() {
  if ! grep -q "^$1=" .env 2>/dev/null; then
    printf '%s=%s\n' "$1" "$2" >>.env
    say "  $1=$2"
  fi
}

# sets a setting that belongs to this server, replacing the backup's
server_setting() {
  if grep -q "^$1=" .env; then
    edit .env "s|^$1=.*|$1=$2|"
  else
    printf '%s=%s\n' "$1" "$2" >>.env
  fi
  say "  $1=$2"
}

upgrading=false
if [ -n "$restore" ]; then
  if [ -f .env ]; then
    say "Updating the backup's settings for this server:"
  else
    say "The backup has no .env, it was made before the manager could read it. Writing a new one:"
    touch .env
  fi
  server_setting MANAGER_HOME "$MANAGER_HOME"
  server_setting MATTER_UID "$uid"
  server_setting MATTER_GID "$gid"
  server_setting DOCKER_GID "$docker_gid"
  if [ -n "$shadow_gid" ]; then server_setting SHADOW_GID "$shadow_gid"; else edit .env '/^SHADOW_GID=/d'; fi
  # written again below on a Mac, a server uses its own accounts
  edit .env '/^ACCOUNTS_PATH=/d'
  setting TZ "$timezone"
elif [ -f .env ]; then
  upgrading=true
  say "Keeping the settings in $INSTALL_DIR/.env, adding any that are missing:"
else
  say "Writing $INSTALL_DIR/.env:"
fi
setting MANAGER_HOME "$MANAGER_HOME"
setting MATTER_UID "$uid"
setting MATTER_GID "$gid"
setting DOCKER_GID "$docker_gid"
[ -z "$shadow_gid" ] || setting SHADOW_GID "$shadow_gid"
setting TZ "$timezone"
[ "$mac" = false ] || setting ACCOUNTS_PATH "$INSTALL_DIR/accounts"
chmod 600 .env

# -- start --

say "Starting the manager"
docker compose pull --quiet
if [ "$mac" = true ]; then
  if [ "$new_password" = true ] || [ ! -f accounts/shadow ]; then write_account; fi
fi
docker compose up -d --remove-orphans

container=$(docker compose ps -q matter-manager)
printf 'Waiting for it to answer'
status=""
for _ in $(seq 1 60); do
  status=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$container" 2>/dev/null || true)
  [ "$status" = "healthy" ] && break
  [ "$status" = "exited" ] && break
  printf '.'
  sleep 2
done
printf '\n'

if [ "$status" != "healthy" ]; then
  docker compose logs --tail 30 matter-manager >&2 || true
  fail "the manager didn't start (it's $status), its output is above"
fi

# Bridges that were running when the backup was made start again, the way the
# manager starts them: their compose file, then the manager's override for it
for id in $running; do
  directory="$MANAGER_HOME/bridges/$id"
  [ -d "$directory" ] || continue
  file=$(sed -n 's/^compose:[[:space:]]*//p' "$directory/matter-bridge.yml" 2>/dev/null | tr -d "\"'" | head -n 1)
  set -- -f "$directory/${file:-docker-compose.yml}"
  override="$MANAGER_HOME/manager/compose/$id.yml"
  [ ! -f "$override" ] || set -- "$@" -f "$override"
  if [ -f "$directory/.env" ]; then
    edit "$directory/.env" -e "s|^MATTER_UID=.*|MATTER_UID=$uid|" -e "s|^MATTER_GID=.*|MATTER_GID=$gid|"
  fi
  say "Starting $id"
  env -i PATH="$PATH" HOME="$HOME" DOCKER_CONFIG="${DOCKER_CONFIG:-$HOME/.docker}" DOCKER_CONTEXT="${DOCKER_CONTEXT:-}" \
    docker compose --project-directory "$directory" "$@" \
    up -d --no-build --pull missing --quiet-pull --remove-orphans ||
    say "Couldn't start $id, start it from the manager"
done

port=$(grep '^MANAGER_PORT=' .env 2>/dev/null | cut -d= -f2)
[ "$mac" = true ] || address=$(hostname -I 2>/dev/null | awk '{print $1}')
say ""
if [ -n "$restore" ]; then
  say "matter-manager is restored and running at http://${address:-<this server>}:${port:-8540}"
  if [ "$mac" = true ]; then say "Sign in as $user with the password you chose"; else say "Sign in as before"; fi
  say "Home controllers find the bridges at the new address by themselves"
elif [ "$upgrading" = true ]; then
  say "matter-manager is upgraded and running at http://${address:-<this server>}:${port:-8540}"
else
  say "matter-manager is running. Open http://${address:-<this server>}:${port:-8540}"
  if [ "$mac" = true ]; then
    say "and sign in as $user with the password you chose. The first person to sign in becomes the admin"
  else
    say "and sign in with your username and password on this server. The first person to sign in becomes the admin"
  fi
fi
if [ "$mac" = true ]; then
  say ""
  say "That's the virtual machine's own address, reserve it in your router so it doesn't change."
  say "The manager starts with this Mac, nobody needs to be logged in"
  if fdesetup status 2>/dev/null | grep -q 'FileVault is On'; then
    say "Note: FileVault is on, so after a restart nothing runs until someone unlocks the disk with their password"
  fi
  if pmset -g | awk '$1 == "sleep" && $2 != 0 {found = 1} END {exit !found}'; then
    say "Note: this Mac is set to sleep, and bridges stop responding while it does. To keep it awake: sudo pmset -a sleep 0"
  fi
  if pmset -g | awk '$1 == "autorestart" && $2 == 0 {found = 1} END {exit !found}'; then
    say "Note: this Mac stays off after a power cut. To have it start again: sudo pmset -a autorestart 1"
  fi
fi
