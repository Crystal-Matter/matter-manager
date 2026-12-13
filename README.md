# matter-manager

Runs [Crystal-Matter](https://github.com/Crystal-Matter) bridges on a home server. It pairs them with home controllers and shows whether every device answers.

- **Install bridges** from git repositories that have a [`matter-bridge.yml`](docs/manifest.md) manifest. The manager clones each one, gives it its own Matter port and runs it with `docker compose`. It only pulls pre-built images, so nothing is compiled on the server.
- **Configure bridges** with a form generated from each bridge's JSON Schema, or as YAML. Secrets are hidden from people who can only view.
- **See status and logs.** For each bridge you get its container state, which controllers it's paired with, and how many of its devices respond. Logs stream live from Docker.
- **Pair with home controllers.**
  - The manager pairs with each new bridge by itself, using the code the bridge prints.
  - It then opens a pairing window with a QR code for Apple Home, Google Home or Alexa.
  - It uses Matter's multi-admin feature, so the manager and your home app each control the bridge as separate admins.
- **Control devices** through standard Matter clusters: on/off, level, thermostat and fan.
- **MCP.** An AI agent can build, install and test new bridges through the manager's MCP server at `/mcp`. The server's instructions and the [bridge development guide](docs/bridge-development.md) explain how a bridge is structured.

## Running it

On the server, in an empty directory:

```sh
curl -O https://raw.githubusercontent.com/Crystal-Matter/matter-manager/main/docker-compose.yml
sudo mkdir -p /opt/matter-manager && sudo chown 1000:1000 /opt/matter-manager
cat > .env <<ENV
MANAGER_HOME=/opt/matter-manager
DOCKER_GID=$(getent group docker | cut -d: -f3)
SHADOW_GID=$(getent group shadow | cut -d: -f3)
ENV
docker compose up -d
```

Open `http://<server>:8540` and sign in with your username and password on the server. The first person to sign in becomes the admin. Everyone after that can only view until an admin changes their role under People.

| Variable | Purpose | Default |
| --- | --- | --- |
| `MANAGER_HOME` | Bridges, their configuration and the manager's state. Mounted at the same path inside the container, because bridge compose files bind mount from it | `/opt/matter-manager` |
| `DOCKER_GID` | The group that owns `/var/run/docker.sock` | `999` |
| `SHADOW_GID` | The server's `shadow` group, which can read `/etc/shadow`, for signing in with the server's accounts | `42` |
| `LOCAL_SIGN_IN` | `false` turns off signing in with the server's accounts | `true` |
| `LOCAL_SIGN_IN_GROUP` | Only members of this group on the server can sign in with their account, like `matter` | anyone with a login account |
| `MATTER_UID`, `MATTER_GID` | The user the manager and its bridges run as | `1000` |
| `MANAGER_PORT` | The web UI and API port | `8540` |
| `PUBLIC_URL` | The address people open, like `https://matter.home.example`, used in sign in redirects | the request's host |
| `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET` | Google sign in | |
| `GITHUB_CLIENT_ID`, `GITHUB_CLIENT_SECRET` | GitHub sign in | |
| `MICROSOFT_CLIENT_ID`, `MICROSOFT_CLIENT_SECRET`, `MICROSOFT_TENANT` | Microsoft sign in, `common` allows any account | |
| `BRIDGE_LOG_DRIVER` | Replaces every bridge's logging driver, like `journald` to keep logs in RAM, see below | unset: each bridge's own logging settings, or a 5 MB `local` cap for a bridge that has none |
| `BRIDGE_LOG_OPTIONS` | Options for `BRIDGE_LOG_DRIVER`, like `max-size=1m,max-file=2`. Ignored without it | 5 MB cap for `local` and `json-file`, `tag=<bridge>` for `journald` and `syslog` |
| `TZ` | The time zone auto-update schedules run in, like `Australia/Sydney` | `UTC` |
| `UPDATE_CHECK_INTERVAL` | Minutes between checks for newer bridge images and commits | `360` |
| `DEVELOPER_SIGN_IN` | `true` lets anyone sign in with just a name. Only for trying it out | `false` |

### Signing in with the server's accounts

By default people sign in with their account on the server. The manager mounts the server's `/etc` read only and checks passwords against `/etc/shadow`. It reads yescrypt hashes, the default on Debian, Ubuntu and Raspberry Pi OS, as well as SHA-512 and older formats. It never changes these files.

- Accounts with a uid from 1000 and a login shell can sign in. root, system accounts, locked accounts and accounts without a password can't.
- To narrow it down, create a group and set `LOCAL_SIGN_IN_GROUP`, for example `sudo groupadd matter && sudo usermod -aG matter steve`.
- After five wrong passwords from one address, or for one username, sign in is refused for 15 minutes.
- `/etc/shadow` must be readable by the `shadow` group, as it is on Debian, Ubuntu and Raspberry Pi OS. On distributions where only root can read it, like Fedora and Arch, the sign in page says so. Use a sign in provider there instead.

The manager can read every password hash on the server. It already controls Docker on the server, which is the same as root access, so this adds nothing an attacker who took over the manager couldn't already do.

### Sign in providers

Google, GitHub and Microsoft are optional, set their client ID and secret to offer them next to the server's accounts. Each provider redirects back to `<PUBLIC_URL>/auth/<provider>/callback`. The providers never connect to that address themselves, only your browser does, so the manager doesn't need to be reachable from the internet.

- **GitHub** accepts a plain `http://192.168.x.x:8540` address. It's the simplest to set up.
- **Microsoft** needs `https`, but any hostname works, including `https://matter.local`.
- **Google** needs `https` and a hostname under a public domain. It refuses IP addresses and `.local` names, and a public CNAME to a `.local` name won't resolve in browsers. Use a subdomain of a domain you own, like `matter.home.example.com`. Point it at the server's LAN address with a public A record, or with a DNS override on your router. Some routers drop DNS answers that contain private addresses; if the name doesn't resolve at home, allow the domain in the router's DNS rebinding setting.

For `https`, put a reverse proxy such as Caddy or Traefik in front of the manager. Get a certificate with Let's Encrypt's DNS-01 challenge, which works for a server only reachable on your network. Then set `PUBLIC_URL` to the `https` address, which also makes session cookies secure.

The manager is meant for a home network. Anyone who can reach it and sign in can see your bridges' status, and admins control Docker on the server.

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
