#!/bin/sh
# Installs, upgrades or restores matter-manager on a Debian or Ubuntu server.
#
#   curl -fsSLO https://raw.githubusercontent.com/Crystal-Matter/matter-manager/main/scripts/install.sh
#   sh install.sh                         # install, or upgrade an installed manager
#   sh install.sh --restore backup.zip    # set up this server from a backup, a .zip
#                                         # from the manager or a .tar.gz from backup.sh
#
# Run it as the user who'll look after the manager, not root: the manager and its
# bridges run as that user. It installs Docker when it's missing. Running it again
# upgrades the manager and keeps the settings in .env.
#
# Environment:
#   INSTALL_DIR    where docker-compose.yml and .env go (default ~/matter-manager)
#   MANAGER_HOME   where bridges and the manager's state live (default
#                  /opt/matter-manager, or where the backup's server kept them)
#   COMPOSE_URL    the compose file to install (default: the main branch's)
set -eu

INSTALL_DIR=${INSTALL_DIR:-"$HOME/matter-manager"}
MANAGER_HOME_GIVEN=${MANAGER_HOME:-}
MANAGER_HOME=${MANAGER_HOME:-/opt/matter-manager}
COMPOSE_URL=${COMPOSE_URL:-https://raw.githubusercontent.com/Crystal-Matter/matter-manager/main/docker-compose.yml}
MIN_COMPOSE=2.24.4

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

restore=""
while [ $# -gt 0 ]; do
  case "$1" in
    --restore)
      [ $# -ge 2 ] || fail "--restore needs the backup file"
      restore=$2
      shift 2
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

compose=$(docker compose version --short 2>/dev/null | sed 's/^v//') || compose=""
if [ -z "$compose" ] || ! at_least "$compose" "$MIN_COMPOSE"; then
  if dpkg -s docker.io >/dev/null 2>&1; then
    fail "this server has Debian's docker.io package, which is too old. Remove it with sudo apt remove docker.io docker-compose, then run this again to install Docker's own"
  fi
  [ -n "$compose" ] || fail "the Docker compose plugin is missing. Docker's install script includes it: curl -fsSL https://get.docker.com | sudo sh"
  fail "Docker compose $compose is too old, the manager needs $MIN_COMPOSE or newer. Update Docker: curl -fsSL https://get.docker.com | sudo sh"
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
  [ -n "$MANAGER_HOME_GIVEN" ] || MANAGER_HOME=$(value manager_home)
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
    sed -i "s|^$1=.*|$1=$2|" .env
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
  if [ -n "$shadow_gid" ]; then server_setting SHADOW_GID "$shadow_gid"; else sed -i '/^SHADOW_GID=/d' .env; fi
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
chmod 600 .env

# -- start --

say "Starting the manager"
docker compose pull --quiet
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
    sed -i -e "s|^MATTER_UID=.*|MATTER_UID=$uid|" -e "s|^MATTER_GID=.*|MATTER_GID=$gid|" "$directory/.env"
  fi
  say "Starting $id"
  env -i PATH="$PATH" HOME="$HOME" docker compose --project-directory "$directory" "$@" \
    up -d --no-build --pull missing --quiet-pull --remove-orphans ||
    say "Couldn't start $id, start it from the manager"
done

port=$(grep '^MANAGER_PORT=' .env 2>/dev/null | cut -d= -f2)
address=$(hostname -I 2>/dev/null | awk '{print $1}')
say ""
if [ -n "$restore" ]; then
  say "matter-manager is restored and running at http://${address:-<this server>}:${port:-8540}"
  say "Sign in as before. Home controllers find the bridges at this server's address by themselves"
elif [ "$upgrading" = true ]; then
  say "matter-manager is upgraded and running at http://${address:-<this server>}:${port:-8540}"
else
  say "matter-manager is running. Open http://${address:-<this server>}:${port:-8540}"
  say "and sign in with your username and password on this server. The first person to sign in becomes the admin"
fi
