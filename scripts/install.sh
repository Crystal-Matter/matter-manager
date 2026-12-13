#!/bin/sh
# Installs or upgrades matter-manager on a Debian or Ubuntu server with Docker.
#
#   curl -fsSLO https://raw.githubusercontent.com/Crystal-Matter/matter-manager/main/scripts/install.sh
#   sh install.sh
#
# Run it as the user who'll look after the manager, not root: the manager and its
# bridges run as that user. Running it again upgrades the manager and keeps the
# settings in .env.
#
# Environment:
#   INSTALL_DIR    where docker-compose.yml and .env go (default ~/matter-manager)
#   MANAGER_HOME   where bridges and the manager's state live (default /opt/matter-manager)
#   COMPOSE_URL    the compose file to install (default: the main branch's)
set -eu

INSTALL_DIR=${INSTALL_DIR:-"$HOME/matter-manager"}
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

# -- checks --

[ "$(id -u)" -ne 0 ] || fail "run this as your own user, not root. The manager and its bridges run as the user who installs them"
command -v curl >/dev/null 2>&1 || fail "curl is missing: sudo apt install -y curl"
command -v docker >/dev/null 2>&1 || fail "Docker is missing, install it first: curl -fsSL https://get.docker.com | sudo sh"

if ! docker info >/dev/null 2>&1; then
  if getent group docker | cut -d: -f4 | tr ',' '\n' | grep -qx "$(id -un)"; then
    fail "you're in the docker group, but this session started before you were added. Log out and back in, then run this again"
  fi
  fail "you can't use Docker yet: sudo usermod -aG docker \"\$USER\", then log out and back in"
fi

compose=$(docker compose version --short 2>/dev/null | sed 's/^v//') || compose=""
[ -n "$compose" ] || fail "the Docker compose plugin is missing. Docker's install script includes it: curl -fsSL https://get.docker.com | sudo sh"
at_least "$compose" "$MIN_COMPOSE" || fail "Docker compose $compose is too old, the manager needs $MIN_COMPOSE or newer. Update Docker: curl -fsSL https://get.docker.com | sudo sh"

docker_gid=$(getent group docker | cut -d: -f3)
[ -n "$docker_gid" ] || fail "there's no docker group on this server"

shadow_gid=$(getent group shadow | cut -d: -f3 || true)
if [ -z "$shadow_gid" ]; then
  say "Note: there's no shadow group, so signing in with this server's accounts won't be available. Set up a sign in provider instead, see the README"
fi

if ! ip -6 addr show scope link 2>/dev/null | grep -q 'inet6 fe80'; then
  say "Note: this server has no IPv6 link-local address. Matter needs IPv6, check it isn't turned off"
fi

timezone=$(timedatectl show -p Timezone --value 2>/dev/null || true)
[ -n "$timezone" ] || timezone=$(cat /etc/timezone 2>/dev/null || echo UTC)

# -- files --

mkdir -p "$INSTALL_DIR"
cd "$INSTALL_DIR"

say "Downloading docker-compose.yml to $INSTALL_DIR"
curl -fsSL "$COMPOSE_URL" -o docker-compose.yml.new || fail "couldn't download $COMPOSE_URL"
if [ -f docker-compose.yml ] && ! cmp -s docker-compose.yml docker-compose.yml.new; then
  cp docker-compose.yml docker-compose.yml.previous
  say "The compose file changed, the previous one is in docker-compose.yml.previous"
fi
mv docker-compose.yml.new docker-compose.yml

if [ ! -d "$MANAGER_HOME" ] || [ ! -w "$MANAGER_HOME" ]; then
  say "Creating $MANAGER_HOME, sudo may ask for your password"
  sudo mkdir -p "$MANAGER_HOME"
  sudo chown "$(id -u):$(id -g)" "$MANAGER_HOME"
fi

# adds a setting to .env unless it's already there, so changes made by hand stay
setting() {
  if ! grep -q "^$1=" .env 2>/dev/null; then
    printf '%s=%s\n' "$1" "$2" >>.env
    say "  $1=$2"
  fi
}

upgrading=false
if [ -f .env ]; then
  upgrading=true
  say "Keeping the settings in $INSTALL_DIR/.env, adding any that are missing:"
else
  say "Writing $INSTALL_DIR/.env:"
fi
setting MANAGER_HOME "$MANAGER_HOME"
setting MATTER_UID "$(id -u)"
setting MATTER_GID "$(id -g)"
setting DOCKER_GID "$docker_gid"
[ -n "$shadow_gid" ] && setting SHADOW_GID "$shadow_gid"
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

port=$(grep '^MANAGER_PORT=' .env 2>/dev/null | cut -d= -f2)
address=$(hostname -I 2>/dev/null | awk '{print $1}')
say ""
if [ "$upgrading" = true ]; then
  say "matter-manager is upgraded and running at http://${address:-<this server>}:${port:-8540}"
else
  say "matter-manager is running. Open http://${address:-<this server>}:${port:-8540}"
  say "and sign in with your username and password on this server. The first person to sign in becomes the admin"
fi
