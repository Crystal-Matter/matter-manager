#!/bin/sh
# Removes matter-manager and its bridges from a server or a Mac.
#
#   curl -fsSLO https://raw.githubusercontent.com/Crystal-Matter/matter-manager/main/scripts/uninstall.sh
#   sh uninstall.sh               # remove everything, after asking
#   sh uninstall.sh --keep-data   # keep settings, bridges, pairings and backups, so
#                                 # install.sh can pick up where this left off
#   sh uninstall.sh --yes         # don't ask
#
# Remove the bridges from your home apps first, they can't be reached afterwards. To
# be able to go back, make a backup with backup.sh and keep it somewhere else.
#
# Docker stays installed, and so does Colima on a Mac. Run it as the user who
# installed the manager.
#
# Environment:
#   INSTALL_DIR    where the manager's docker-compose.yml and .env are (default ~/matter-manager)
set -eu

INSTALL_DIR=${INSTALL_DIR:-"$HOME/matter-manager"}
VM=matter
LABEL=com.crystal-matter.matter-manager

say() { printf '%s\n' "$*"; }
fail() {
  printf 'uninstall.sh: %s\n' "$*" >&2
  exit 1
}

keep=false
yes=false
while [ $# -gt 0 ]; do
  case "$1" in
    --keep-data) keep=true ;;
    --yes) yes=true ;;
    -h | --help)
      sed -n '2,/^set /p' "$0" | sed -n 's/^# \{0,1\}//p'
      exit 0
      ;;
    *) fail "unknown option $1, see --help" ;;
  esac
  shift
done

mac=false
[ "$(uname -s)" != Darwin ] || mac=true
[ "$(id -u)" -ne 0 ] || fail "run this as the user who installed the manager, not root"

[ -f "$INSTALL_DIR/.env" ] || fail "there's no manager in $INSTALL_DIR, set INSTALL_DIR to where its .env is"
MANAGER_HOME=$(sed -n 's/^MANAGER_HOME=//p' "$INSTALL_DIR/.env" | tail -n 1)
MANAGER_HOME=${MANAGER_HOME:-/opt/matter-manager}

vm_exists() { command -v colima >/dev/null 2>&1 && colima list --json 2>/dev/null | grep -q "\"name\":\"$VM\""; }

if [ "$mac" = false ]; then
  docker info >/dev/null 2>&1 || fail "Docker isn't answering, or you can't use it. The manager's containers can't be removed without it"
fi

# -- ask --

say "This removes:"
if [ "$mac" = true ]; then
  say "  the $VM virtual machine, with the manager's and bridges' containers"
else
  say "  the containers and images of the manager and its bridges"
fi
if [ "$keep" = true ]; then
  say "It keeps $INSTALL_DIR and $MANAGER_HOME"
else
  say "  the settings in $INSTALL_DIR"
  say "  the manager's state, bridges, pairings and backups in $MANAGER_HOME"
  # shellcheck disable=SC2012 # bridge names are plain, see docs/manifest.md
  bridges=$(ls "$MANAGER_HOME/bridges" 2>/dev/null | tr '\n' ' ')
  [ -z "$bridges" ] || say "Bridges that will be deleted: $bridges"
  # shellcheck disable=SC2012 # only counted
  backups=$(ls "$MANAGER_HOME/backups" 2>/dev/null | wc -l | tr -d ' ')
  [ "$backups" = 0 ] || say "Backups that will be deleted: $backups. Copy any you want to keep first"
fi
if [ "$yes" = false ]; then
  printf 'Type yes to go ahead: '
  IFS= read -r answer || answer=""
  [ "$answer" = yes ] || fail "nothing was removed"
fi

# -- containers --

if [ "$mac" = true ]; then
  # first, as it starts the virtual machine again
  if [ -f "/Library/LaunchDaemons/$LABEL.plist" ]; then
    say "Removing the startup service, sudo may ask for your password"
    sudo launchctl bootout "system/$LABEL" >/dev/null 2>&1 || true
    sudo rm -f "/Library/LaunchDaemons/$LABEL.plist"
  fi
  # what earlier versions of install.sh used
  if [ -f "$HOME/Library/LaunchAgents/$LABEL.plist" ]; then
    launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
    rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
  fi
  if vm_exists; then
    say "Deleting the virtual machine"
    colima delete --profile "$VM" --data --force || fail "Colima couldn't delete the virtual machine, its output is above"
  fi
  rm -f "$HOME/Library/Logs/matter-manager.log"
else
  # the manager runs each bridge as the compose project mm-<bridge>. The manager
  # goes first, so it doesn't see its bridges disappear
  containers=$(docker ps -a --filter name='^/matter-manager(-update)?$' --format '{{.ID}}')
  containers="$containers $(docker ps -a --filter label=com.docker.compose.project --format '{{.ID}} {{.Label "com.docker.compose.project"}}' | awk '$2 ~ /^mm-/ {print $1}')"
  images=""
  for container in $containers; do
    images="$images $(docker inspect -f '{{.Image}}' "$container")"
    say "Removing $(docker inspect -f '{{.Name}}' "$container" | tr -d /)"
    docker stop "$container" >/dev/null
    docker rm "$container" >/dev/null
  done
  # shellcheck disable=SC2086 # one image per word
  for image in $(printf '%s\n' $images | sort -u); do
    # one that something else uses stays
    docker rmi "$image" >/dev/null 2>&1 || true
  done
fi

# -- files --

# removes only what the manager put there, then the folder if nothing else is in it
remove_from() {
  folder=$1
  shift
  for name in "$@"; do
    [ -e "$folder/$name" ] || continue
    # bridges can write files as other users
    rm -rf "${folder:?}/$name" 2>/dev/null || sudo rm -rf "${folder:?}/$name"
  done
  [ -d "$folder" ] || return 0
  rmdir "$folder" 2>/dev/null || {
    if [ -n "$(ls -A "$folder")" ]; then
      say "Kept $folder, it has other files in it"
    else
      sudo rmdir "$folder"
    fi
  }
}

if [ "$keep" = false ]; then
  say "Deleting its files"
  remove_from "$MANAGER_HOME" bridges manager backups .restore
  remove_from "$INSTALL_DIR" accounts docker-compose.yml docker-compose.yml.previous .env
fi

say ""
if [ "$keep" = true ]; then
  say "matter-manager is removed. install.sh brings it back, then start each bridge in the manager"
else
  say "matter-manager is removed"
fi
if [ "$mac" = true ]; then
  say "Colima is still installed. If you don't use it for anything else, remove it with:"
  say "  brew uninstall colima lima"
  say "  rm -r ~/.colima ~/Library/Caches/colima"
  say "  sudo rm -r /opt/colima /etc/sudoers.d/colima"
  say "and delete the line Include $HOME/.colima/ssh_config from ~/.ssh/config"
fi
