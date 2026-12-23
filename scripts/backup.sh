#!/bin/sh
# Backs up matter-manager: its settings, database and Matter fabric, and every
# bridge with its configuration and Matter state, so a restored server keeps its
# pairings with home controllers.
#
#   sh backup.sh [--stop] [FILE]
#
# FILE defaults to matter-manager-backup-<date>-<time>.tar.gz here. An existing
# FILE is replaced once the new backup is complete.
#
# The manager and its bridges stop for the few seconds the backup takes, so their
# files are consistent, then start again. --stop leaves them stopped, for moving
# to a new server: restore there with sh install.sh --restore FILE, and two
# servers never answer for the same bridges.
#
# The backup holds secrets, like device keys and sign in provider secrets, keep
# it somewhere only you can read.
#
# Environment:
#   INSTALL_DIR    where the manager's docker-compose.yml and .env are (default ~/matter-manager)
set -eu

INSTALL_DIR=${INSTALL_DIR:-"$HOME/matter-manager"}

say() { printf '%s\n' "$*"; }
fail() {
  printf 'backup.sh: %s\n' "$*" >&2
  exit 1
}

stop=false
file=""
while [ $# -gt 0 ]; do
  case "$1" in
    --stop) stop=true ;;
    -h | --help)
      sed -n '2,/^set /p' "$0" | sed -n 's/^# \{0,1\}//p'
      exit 0
      ;;
    -*) fail "unknown option $1, see --help" ;;
    *) file=$1 ;;
  esac
  shift
done
file=${file:-"$PWD/matter-manager-backup-$(date +%Y%m%d-%H%M).tar.gz"}
case "$file" in /*) ;; *) file="$PWD/$file" ;; esac

[ -f "$INSTALL_DIR/.env" ] || fail "there's no manager in $INSTALL_DIR, set INSTALL_DIR to where its .env is"
# on a Mac the manager runs in the Colima virtual machine install.sh created
if [ "$(uname -s)" = Darwin ]; then
  unset DOCKER_HOST
  export DOCKER_CONTEXT=colima-matter
fi
docker info >/dev/null 2>&1 || fail "you can't use Docker, run this as the user who installed the manager"
MANAGER_HOME=$(sed -n 's/^MANAGER_HOME=//p' "$INSTALL_DIR/.env" | tail -n 1)
MANAGER_HOME=${MANAGER_HOME:-/opt/matter-manager}
[ -d "$MANAGER_HOME/manager" ] || fail "$MANAGER_HOME doesn't look like the manager's home"
[ -d "$(dirname "$file")" ] || fail "there's no directory $(dirname "$file")"
partial="$file.partial"

# the manager runs each bridge as the compose project mm-<bridge>
bridge_containers=$(docker ps --filter label=com.docker.compose.project --format '{{.ID}} {{.Label "com.docker.compose.project"}}' | awk '$2 ~ /^mm-/ {print $1}')
running=$(docker ps --filter label=com.docker.compose.project --format '{{.Label "com.docker.compose.project"}}' | sed -n 's/^mm-//p' | sort -u | tr '\n' ' ' | sed 's/ $//')
manager=$(cd "$INSTALL_DIR" && docker compose ps -q matter-manager 2>/dev/null || true)

start_again() {
  [ "$stop" = false ] || return 0
  # shellcheck disable=SC2086 # one container ID per word
  [ -z "$bridge_containers" ] || docker start $bridge_containers >/dev/null
  [ -z "$manager" ] || docker start "$manager" >/dev/null
}

stage=$(mktemp -d)
cleanup() {
  status=$?
  rm -rf "$stage"
  if [ $status -ne 0 ]; then
    rm -f "$partial"
    start_again || true
  fi
}
trap cleanup EXIT

if [ -n "$running" ]; then
  say "Stopping the manager and its running bridges ($running) for the backup"
else
  say "Stopping the manager for the backup"
fi
[ -z "$manager" ] || docker stop "$manager" >/dev/null
# shellcheck disable=SC2086
[ -z "$bridge_containers" ] || docker stop $bridge_containers >/dev/null

mkdir -p "$stage/matter-backup/install"
cp "$INSTALL_DIR/docker-compose.yml" "$INSTALL_DIR/.env" "$stage/matter-backup/install/"
cat >"$stage/matter-backup/backup-info" <<INFO
format=1
created=$(date -u +%Y-%m-%dT%H:%M:%SZ)
hostname=$(hostname)
manager_home=$MANAGER_HOME
running=$running
INFO

say "Writing $file"
umask 077
# the home directory goes in as matter-backup/home, symlink targets stay as they are
set -- --exclude=./backups --exclude=./.restore --transform='s,^\.,matter-backup/home,S'
if tar --version | grep -q bsdtar; then
  # macOS's tar, without the ._ files it adds for extended attributes. The ^ keeps
  # it from leaving out folders of the same name inside bridges
  export COPYFILE_DISABLE=1
  set -- --no-xattrs --exclude='^./backups' --exclude='^./.restore' -s ',^\.,matter-backup/home,S'
fi
tar -czf "$partial" -C "$stage" "$@" matter-backup -C "$MANAGER_HOME" . ||
  fail "couldn't read every file in $MANAGER_HOME, run it with sudo -E sh backup.sh to read files bridges wrote as other users"
# replaces an earlier backup with the same name only once this one is complete
mv "$partial" "$file"

if [ "$stop" = true ]; then
  say "The manager and its bridges are stopped. Restore the backup on the new server with:"
  say "  sh install.sh --restore $(basename "$file")"
  say "To start them here again instead: cd $INSTALL_DIR && docker compose up -d, then start each bridge in the manager"
else
  start_again
  say "The manager and its bridges are running again"
fi
say "Backup: $file ($(du -h "$file" | cut -f1)). It holds device keys and other secrets, keep it private"
