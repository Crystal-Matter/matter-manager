# matter-manager

Runs [Crystal-Matter](https://github.com/Crystal-Matter) bridges on a home server. It pairs them with home controllers and shows whether every device answers.

- **Install bridges** from git repositories that have a [`matter-bridge.yml`](docs/manifest.md) manifest. The manager clones each one, gives it its own Matter port and runs it with `docker compose`. It only pulls pre-built images, so nothing is compiled on the server.
- **Configure bridges** with a form generated from each bridge's JSON Schema, or as YAML. Secrets are hidden from people who can only view.
- **See status and logs.** For each bridge you get its container state, which controllers it's paired with, and how many of its devices respond. Logs stream live from Docker.
- **Pair with home controllers.**
  - The manager pairs with each new bridge by itself, using the code the bridge prints.
  - It then opens a pairing window with a QR code for Apple Home, Google Home or Alexa.
  - It uses Matter's multi-admin feature, so the manager and your home app each control the bridge as separate admins.
- **Control devices** through standard Matter clusters: on/off, level, thermostat, fan, media playback and remote control keys. Doorbells, motion and contact sensors and batteries are shown too, and a device's grouped controls are laid out from its Matter position tags or arranged by hand.
- **MCP.** An AI agent can build, install and test new bridges through the manager's MCP server at `/mcp`. The server's instructions and the [bridge development guide](docs/bridge-development.md) explain how a bridge is structured.

<img width="1115" height="581" alt="screenshot" src="https://github.com/user-attachments/assets/0aca0ced-24f6-4570-92e7-21cd50ee3215" />

## Install on Debian or Ubuntu

To install on a Mac instead, see [Install on a Mac](#install-on-a-mac).

### What you need

- **A 64-bit server** running Debian 12 or newer, Ubuntu 22.04 or newer, or 64-bit Raspberry Pi OS. Images are published for amd64 and arm64, so 32-bit Raspberry Pi OS won't run them. A Raspberry Pi 4 or 5 is plenty.
- **The same network as your home controllers.** Matter finds devices with multicast DNS and talks over IPv6, so the server needs to be on the same LAN, and on the same Wi-Fi network if it's wireless, with IPv6 turned on. Most home routers do both by default.
- **A home hub for Apple Home.** Apple Home only adds Matter accessories when the home has a HomePod or Apple TV set up as its home hub.
- **An account on the server** to sign in to the manager with, the one you log in to it with.

### 1. Check the network

The server needs an IPv6 link-local address, starting `fe80::`, on its network interface:

```sh
ip -6 addr show scope link
```

If the server runs a firewall, open the web UI, multicast DNS and the Matter ports. Bridges get UDP ports from 5540 upward, one each. With ufw:

```sh
sudo ufw allow 8540/tcp
sudo ufw allow 5353/udp
sudo ufw allow 5540:5560/udp
```

### 2. Install

Run the install script as your own user, not root. The manager and its bridges run as the user who installs them.

```sh
curl -fsSLO https://raw.githubusercontent.com/Crystal-Matter/matter-manager/main/scripts/install.sh
sh install.sh
```

`sudo` asks for your password when the script needs it. The script:

1. Installs Docker Engine and the compose plugin from Docker's own repository if they're missing, and adds you to the `docker` group. The `docker.io` packages in Debian and older Ubuntu releases are too old, the script says so if it finds them.
2. Downloads `docker-compose.yml` to `~/matter-manager`.
3. Creates `/opt/matter-manager` for bridges and the manager's state.
4. Writes `~/matter-manager/.env` with your user, the `docker` and `shadow` groups, and your time zone.
5. Starts the manager and waits until it answers, then prints its address.

Set `INSTALL_DIR` or `MANAGER_HOME` to use other directories, like `MANAGER_HOME=/srv/matter sh install.sh`.

<details>
<summary>Doing it by hand</summary>

```sh
curl -fsSL https://get.docker.com | sudo sh
sudo usermod -aG docker "$USER"
# log out and back in so the docker group applies
mkdir ~/matter-manager && cd ~/matter-manager
curl -O https://raw.githubusercontent.com/Crystal-Matter/matter-manager/main/docker-compose.yml
sudo mkdir -p /opt/matter-manager && sudo chown "$(id -u):$(id -g)" /opt/matter-manager
cat > .env <<ENV
MANAGER_HOME=/opt/matter-manager
MATTER_UID=$(id -u)
MATTER_GID=$(id -g)
DOCKER_GID=$(getent group docker | cut -d: -f3)
SHADOW_GID=$(getent group shadow | cut -d: -f3)
TZ=$(timedatectl show -p Timezone --value)
ENV
docker compose up -d
```

</details>

See [Configuration](#configuration) for the other settings `.env` can hold.

### 3. Sign in and add a bridge

1. Open `http://<server>:8540` and sign in with your username and password on the server. The first person to sign in becomes the admin. Everyone after that sees nothing until an admin makes them a viewer or an admin under People.
2. Choose **Add a bridge** and enter its repository, like `Crystal-Matter/daikin_ac-matter`.
3. Fill in its settings, then **Start** it. The manager pairs with the bridge by itself.
4. Open **Pairing**, then scan the QR code in the Home app: **+**, **Add Accessory**.

### Upgrading the manager

The **Updates** page shows when the manager has a newer image, and an admin can update it there. The manager downloads the image, then a short-lived helper container named `matter-manager-update` runs `docker compose up` for the manager's own project, which recreates its container. The page reloads when the manager is back, and bridges keep running throughout. Turn on **Update the manager too** under automatic updates to have it done on the schedule, after the bridges.

This uses the compose file already on the server. To get the newest compose file as well, or when the manager wasn't started with docker compose, download the install script again and run it:

```sh
curl -fsSLO https://raw.githubusercontent.com/Crystal-Matter/matter-manager/main/scripts/install.sh
sh install.sh
```

It downloads the latest compose file, keeping the previous one as `docker-compose.yml.previous` if it changed, and pulls the latest image. It keeps your settings in `.env` and only adds ones that are missing. Bridges keep running while the manager restarts.

## Install on a Mac

Docker on a Mac runs in a Linux virtual machine. Matter's multicast DNS has to reach that machine from your network, and Docker Desktop doesn't pass it on, so home controllers would never find the bridges. The install script uses [Colima](https://github.com/abiosoft/colima) instead, to create a virtual machine that joins your network with its own address. It sits beside Docker Desktop and doesn't change it.

You need:

- **macOS 13 or newer**, on Apple silicon or Intel, and [Homebrew](https://brew.sh).
- **Ethernet, preferably.** Many Wi-Fi networks refuse a second address from one computer.
- **A Mac that stays on.** Bridges stop responding while it sleeps. `sudo pmset -a sleep 0` keeps it awake, and `sudo pmset -a autorestart 1` starts it again after a power cut.

Run the same script as your own user:

```sh
curl -fsSLO https://raw.githubusercontent.com/Crystal-Matter/matter-manager/main/scripts/install.sh
sh install.sh
```

It installs what's missing with Homebrew, creates the virtual machine, named `matter`, and asks you to choose a password for the manager. Then it prints the manager's address. What differs from a Linux server:

- **The address is the virtual machine's**, not the Mac's or `localhost`. Reserve it in your router so it doesn't change.
- **You sign in with your Mac username and the password you chose**, as Linux can't check a Mac's own passwords. `sh install.sh --password` changes it, and upgrades the manager too.
- **Everything is in `~/matter-manager`**, with bridges and the manager's state in its `home` folder. The virtual machine only sees your home folder, so `MANAGER_HOME` has to be inside it.
- **It starts with the Mac**, with nobody logged in, from a LaunchDaemon that runs as you. With FileVault on, someone has to unlock the disk after a restart first. If it doesn't start, `~/Library/Logs/matter-manager.log` shows why.
- **The script picks the network interface** that reaches the internet. Set another when first installing, like `LAN_INTERFACE=en1 sh install.sh`.

Docker commands need to be pointed at the virtual machine:

```sh
export DOCKER_CONTEXT=colima-matter
cd ~/matter-manager && docker compose logs
```

Colima lets members of the Mac's `staff` group, which is every user, start its network helper without a password, in `/etc/sudoers.d/colima`.

To check that multicast DNS reaches the virtual machine, this should list other devices on your network:

```sh
docker --context colima-matter run --rm --network host alpine \
  sh -c 'apk add -q tcpdump && timeout 20 tcpdump -ni col0 -c 20 udp port 5353'
```

See [Uninstalling](#uninstalling) to remove it.

## Backups and moving to a new server

A backup holds everything needed to bring the manager back, on this server or another, in one file:

- the manager's database: people, roles, API tokens, bridges and settings
- the manager's Matter fabric, so it stays paired with every bridge
- each bridge's checkout, configuration and Matter state, so home controllers stay paired with it
- `docker-compose.yml` and `.env`, including sign in provider secrets

Images aren't included, they're downloaded again. A backup holds device keys and other secrets, so keep it somewhere private.

### In the manager

Open **Backups** in the sidebar. Admins can:

- **Back up now.** Bridges keep running while it's made.
- **Download** a backup as a zip file. Backups are kept on the server's own disk, so download copies to somewhere else too: they won't help if the disk or SD card fails.
- **Restore** a backup from the list, or **Restore from file** with a zip from this page or a `.tar.gz` from `backup.sh`. People, settings and bridges are replaced with the backup's, and bridges that aren't in it are removed. The current state is backed up first, then the manager restarts to finish, and starts the bridges that were running when the backup was made.
- **Back up automatically** on a cron schedule, keeping the newest 5 automatic backups or another number. Backups made by hand, uploaded or made before a restore stay until they're deleted.

Backups go in `backups` in `MANAGER_HOME`. If the page says backups don't include `.env`, run `install.sh` again: older compose files didn't let the manager read it.

### From the command line

`backup.sh` makes the same backup as a `.tar.gz`, for when the manager isn't running or to copy backups off the server with cron:

```sh
curl -fsSLO https://raw.githubusercontent.com/Crystal-Matter/matter-manager/main/scripts/backup.sh
sh backup.sh
```

The manager and its bridges stop for the few seconds it takes, then start again. Give a file name to choose where it goes, like `sh backup.sh /mnt/usb/matter.tar.gz`. For a nightly copy on a USB drive, add a line to `crontab -e`:

```
30 3 * * * sh ~/backup.sh /mnt/usb/matter-$(date +\%a).tar.gz
```

This keeps a week of backups, one for each weekday. backup.sh replaces last week's file only once the new backup is complete, so a failed backup never loses the previous one.

### Moving to a new server

1. On the old server, back up and leave everything stopped, so two servers never answer for the same bridges:

   ```sh
   sh backup.sh --stop matter-backup.tar.gz
   ```

   A backup downloaded from the Backups page works too, but then stop the old server's manager and bridges yourself, or turn the server off.

2. Copy the backup to the new server, like `scp matter-backup.tar.gz newserver:`.
3. On the new server, download the install script and restore:

   ```sh
   curl -fsSLO https://raw.githubusercontent.com/Crystal-Matter/matter-manager/main/scripts/install.sh
   sh install.sh --restore matter-backup.tar.gz
   ```

   It takes a `.tar.gz` from `backup.sh` or a zip from the Backups page. It installs Docker if needed, restores the files and starts the manager and the bridges that were running. The settings that belong to the server, your user and its groups, are updated for the new one.

Home controllers find the bridges at the new server's address by themselves, nothing needs pairing again. On the old server, the manager and bridges stay stopped, even after a restart, so it can go back into service by running `cd ~/matter-manager && docker compose up -d` and starting the bridges in the manager.

## Uninstalling

Remove the bridges from your home apps first, as they can't be reached afterwards. Then, on the server or Mac:

```sh
curl -fsSLO https://raw.githubusercontent.com/Crystal-Matter/matter-manager/main/scripts/uninstall.sh
sh uninstall.sh
```

It lists what it will delete and asks before it does: the manager, its bridges, their images, settings and pairings, and the backups on that computer. On a Mac it deletes the virtual machine and the startup service too. `--keep-data` keeps the settings, bridges, pairings and backups, for `install.sh` to pick up again. Docker stays installed, and so does Colima on a Mac.

## Configuration

Settings go in `.env` next to `docker-compose.yml`. Run `docker compose up -d` after changing them.

| Variable | Purpose | Default |
| --- | --- | --- |
| `MANAGER_HOME` | Bridges, their configuration and the manager's state. Mounted at the same path inside the container, because bridge compose files bind mount from it | `/opt/matter-manager` |
| `DOCKER_GID` | The group that owns `/var/run/docker.sock` | `999` |
| `SHADOW_GID` | The server's `shadow` group, which can read `/etc/shadow`, for signing in with the server's accounts | `42` |
| `ACCOUNTS_PATH` | The folder with the `passwd`, `shadow` and `group` files people sign in with. `install.sh` sets it on a Mac | `/etc` |
| `LOCAL_SIGN_IN` | `false` turns off signing in with the server's accounts | `true` |
| `LOCAL_SIGN_IN_GROUP` | Only members of this group on the server can sign in with their account, like `matter` | anyone with a login account |
| `MATTER_UID`, `MATTER_GID` | The user the manager and its bridges run as | `1000` |
| `MANAGER_PORT` | The web UI and API port | `8540` |
| `SG_SERVER_HOST` | One address to listen on, like `192.168.4.47` | every IPv4 and IPv6 address |
| `PUBLIC_URL` | The address people open, like `https://matter.home.example`, used in sign in redirects. An `https` address makes session cookies secure and turns on HSTS | the request's host |
| `TRUSTED_PROXIES` | Reverse proxies whose `X-Forwarded-For` and `X-Forwarded-Host` headers are believed, as addresses or CIDR ranges like `172.18.0.0/16` | `127.0.0.1, ::1`, a proxy on the server itself |
| `SESSION_DAYS` | Days a browser stays signed in | `30` |
| `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET` | Google sign in | |
| `GITHUB_CLIENT_ID`, `GITHUB_CLIENT_SECRET` | GitHub sign in | |
| `MICROSOFT_CLIENT_ID`, `MICROSOFT_CLIENT_SECRET`, `MICROSOFT_TENANT` | Microsoft sign in, `common` allows any account | |
| `BRIDGE_LOG_DRIVER` | Replaces every bridge's logging driver, like `journald` to keep logs in RAM, see below | unset: each bridge's own logging settings, or a 5 MB `local` cap for a bridge that has none |
| `BRIDGE_LOG_OPTIONS` | Options for `BRIDGE_LOG_DRIVER`, like `max-size=1m,max-file=2`. Ignored without it | 5 MB cap for `local` and `json-file`, `tag=<bridge>` for `journald` and `syslog` |
| `TZ` | The time zone auto-update schedules run in, like `Australia/Sydney` | `UTC` |
| `UPDATE_CHECK_INTERVAL` | Minutes between checks for newer bridge images and commits | `360` |
| `DEVELOPER_SIGN_IN` | `true` lets anyone sign in as anyone, the admin included, with just a name. Only for development, never on a server others can reach | `false` |

### IPv6 and domain names

The manager listens on every IPv4 and IPv6 address the server has, so it can be opened by an IPv6 address, like `http://[2406:db8::10]:8540`, or by a domain name that only has an IPv6 (AAAA) record. A server with IPv6 turned off gets IPv4 only. Set `SG_SERVER_HOST` to listen on one address instead.

- **Use a stable address.** Servers often have both a temporary IPv6 address, which changes every day or so, and a stable one. `ip -6 addr show scope global` marks the temporary ones `temporary`. Point the domain at the other one.
- **Every IPv6 address is public.** Whether the internet can reach the manager is up to your router's firewall, which blocks incoming IPv6 connections by default on most home routers. Keep it that way unless you put the manager behind HTTPS. Without HTTPS, passwords cross the network in the clear, and the manager controls Docker, which is the same as root on the server.
- **Sign in providers need the domain.** Google and Microsoft refuse plain IP addresses as redirect addresses, but accept a domain over HTTPS. Set `PUBLIC_URL` to the address people open, like `https://matter.home.example`.

### Signing in with the server's accounts

By default people sign in with their account on the server. The manager mounts the server's `/etc` read only and checks passwords against `/etc/shadow`. It reads yescrypt hashes, the default on Debian, Ubuntu and Raspberry Pi OS, as well as SHA-512 and older formats. It never changes these files.

- Accounts with a uid from 1000 and a login shell can sign in. root, system accounts, locked accounts and accounts without a password can't.
- To narrow it down, create a group and set `LOCAL_SIGN_IN_GROUP`, for example `sudo groupadd matter && sudo usermod -aG matter steve`.
- After five wrong passwords from one address, or for one username, sign in is refused for 15 minutes.
- `/etc/shadow` must be readable by the `shadow` group, as it is on Debian, Ubuntu and Raspberry Pi OS. On distributions where only root can read it, like Fedora and Arch, the sign in page says so. Use a sign in provider there instead.

The manager can read every password hash on the server. It already controls Docker on the server, which is the same as root access, so this adds nothing an attacker who took over the manager couldn't already do.

### Two-factor sign in

Anyone can add a second step to their own sign in under **Two-factor sign in**: scan the QR code with an authenticator app such as Google Authenticator, 1Password or Authy, and confirm a code. From then on the manager asks for the app's six digit code after their password or sign in provider. It's off until a person turns it on, and needs no configuration.

- Turning it on shows eight recovery codes, once. Each signs in a single time in place of a code, for when the phone is lost.
- An admin can turn it off for someone else under People. The only admin turns their own off on the server:

  ```bash
  docker exec matter-manager matter-manager --reset-two-factor=<username, name or email>
  ```

- Codes are guessed at like passwords: five wrong ones lock that person's codes for 15 minutes.
- Tokens for MCP clients and scripts aren't asked for a code.
- The secrets are kept in the manager's database, so backups hold them.

### Sign in providers

Google, GitHub and Microsoft are optional, set their client ID and secret to offer them next to the server's accounts. Each provider redirects back to `<PUBLIC_URL>/auth/<provider>/callback`. The providers never connect to that address themselves, only your browser does, so the manager doesn't need to be reachable from the internet.

- **GitHub** accepts a plain `http://192.168.x.x:8540` address. It's the simplest to set up.
- **Microsoft** needs `https`, but any hostname works, including `https://matter.local`.
- **Google** needs `https` and a hostname under a public domain. It refuses IP addresses and `.local` names, and a public CNAME to a `.local` name won't resolve in browsers. Use a subdomain of a domain you own, like `matter.home.example.com`. Point it at the server's LAN address with a public A record, or with a DNS override on your router. Some routers drop DNS answers that contain private addresses; if the name doesn't resolve at home, allow the domain in the router's DNS rebinding setting.

For `https`, put a reverse proxy such as Caddy or Traefik in front of the manager. Get a certificate with Let's Encrypt's DNS-01 challenge, which works for a server only reachable on your network. Then set `PUBLIC_URL` to the `https` address, which also makes session cookies secure.

The manager is meant for a home network. Anyone can sign in with a provider you've set up, with any Google account for example, but they see nothing until an admin lets them in under People. Admins control Docker on the server.

### Reaching it from the internet

An admin of the manager is root on the server, because the manager controls Docker. The safest way to reach it from outside is a VPN into your home network, such as WireGuard or Tailscale, which leaves nothing for strangers to try. If you publish it instead:

1. **Sign in first.** The first person to sign in becomes the admin, so do it on your network before the manager is reachable from outside.
2. **Put it behind HTTPS.** The manager speaks plain HTTP. Run a reverse proxy such as Caddy on the server, and forward only its port 443 from your router, never 8540.
3. **Listen for the proxy only.** Set `SG_SERVER_HOST=127.0.0.1` so the manager can't be reached around the proxy, and `PUBLIC_URL` to the `https` address.
4. **Keep the proxy's headers.** The proxy must pass the `Host` header on and add the client's address to `X-Forwarded-For`, as Caddy does by default. They're believed from the server itself. For a proxy elsewhere, like one in a Docker network, set `TRUSTED_PROXIES` to its address. Sign in attempts are counted per client address, which the manager can't tell apart without it.
5. **Use strong passwords, or a provider.** Server accounts are guessed at by anyone who finds the page. Five wrong passwords lock a username out for 15 minutes, which also lets a stranger keep your username locked: set `LOCAL_SIGN_IN_GROUP` to a group only you are in, or `LOCAL_SIGN_IN=false` and sign in with a provider that has two-factor authentication.
6. **Leave `DEVELOPER_SIGN_IN` off.**

A Caddyfile for it:

```
matter.home.example.com {
    reverse_proxy 127.0.0.1:8540
}
```

Signing out ends every session you have, on every device. Tokens for MCP clients and scripts keep working until you revoke them under Tokens and MCP, and act with your role, so keep an admin's tokens as safe as its password.

### The Docker socket

The manager controls Docker to run bridges, the way Watchtower does. Mounting the socket read only stops the file from being replaced, but it doesn't limit the Docker API. Anyone who is an admin in the manager can run containers on the server.

### Keeping logs off the SD card

Each bridge keeps at most 5 MB of output on disk. Bridges set this in their compose files, and the manager adds the same cap to any bridge that doesn't, rather than leave it to Docker's unbounded default. To keep bridge logs in RAM instead, use journald with volatile storage. Logs then live in `/run` and are lost on reboot. In `/etc/systemd/journald.conf`:

```ini
[Journal]
Storage=volatile
RuntimeMaxUse=32M
```

Run `sudo systemctl restart systemd-journald`, then add `BRIDGE_LOG_DRIVER=journald` to the manager's `.env` and run `docker compose up -d`. Running bridges are recreated once with the new driver. The Logs tab still works, and `journalctl -t <bridge>` shows the same output. If the host's Docker can't use journald, bridges fail to start with `journald is not enabled on this host`, shown on each bridge. Remove the setting and run `docker compose up -d` again to go back to each bridge's own logging.

The manager writes the override to `<MANAGER_HOME>/manager/compose/<bridge>.yml` and passes it to every `docker compose` command after the bridge's own file.

## Updates

The manager checks every bridge for a newer image and new commits when it starts and every `UPDATE_CHECK_INTERVAL` minutes. Bridges with an update say so on their card, and **Updates** in the sidebar lists them all. Updating a bridge fetches its repository, downloads its image with progress shown, recreates the container if it was running, then removes the image it replaced.

An image counts as newer when the registry's digest for its tag differs from the one the host pulled. A downloaded image the container doesn't run yet, and new commits on the bridge's branch, count too.

Turn on **Update automatically** on the Updates page to update every bridge with an update on a cron schedule, like `0 3 * * *` for 3 am every day, in the `TZ` time zone. Bridges update one at a time. Changing the schedule replaces the previous one. Schedules that run more often than every 15 minutes are refused, so the manager stays within registry rate limits.

Checks and downloads go through the Docker daemon, which reads public images without credentials. For an image in a private registry, the daemon needs access to the registry, or the download falls back to `docker compose pull` without progress.

## Pairing

1. Add a bridge, configure it and start it. Within about 15 seconds the manager reads the pairing code from the bridge's output and pairs with it.
2. The manager then opens a 15 minute pairing window. Open the bridge's Pairing tab and scan the QR code in your home app.
3. Open another window whenever you want to add another controller.

If a bridge was paired with a home app before the manager could pair with it, open a pairing window for it in that app, then enter the code on the bridge's Pairing tab.

## Development

```sh
shards install
crystal spec
DEVELOPER_SIGN_IN=true MANAGER_HOME=$PWD/data crystal run src/app.cr

cd frontend
npm install
npm run dev     # proxies the API to localhost:8540
```

Publish both architectures with `scripts/publish-image.sh`.

## Building bridges

See [docs/bridge-development.md](docs/bridge-development.md) and [docs/manifest.md](docs/manifest.md). To let Claude Code build and install one, create a token under Tokens and MCP, then run:

```sh
claude mcp add --transport http matter-manager http://<server>:8540/mcp --header "Authorization: Bearer <token>"
```
