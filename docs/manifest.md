# The bridge manifest

A repository is a matter-manager bridge when it has a `matter-bridge.yml` at its root. The manager reads the manifest when it installs or updates a bridge, and refuses to install a repository whose manifest has problems.

```yaml
# Describes the bridge to matter-manager, https://github.com/Crystal-Matter/matter-manager
name: daikin_ac-matter            # required: the bridge's ID, lower case letters, digits, '.', '_' or '-'
title: Daikin air conditioners    # shown in the UI
description: Daikin air conditioners with BRP069 or BRP072C Wi-Fi adapters, controlled over their local HTTP API
image: stakach/daikin_ac-matter:latest   # required: the pre-built multi-architecture image
compose: docker-compose.yml       # default docker-compose.yml
service: daikin_ac-matter         # required: the compose service that runs the bridge
config:                           # optional: a configuration file the bridge reads
  file: config.yaml               # where the bridge reads it, relative to the repository root
  example: config.example.yaml    # copied to `file` when the bridge is installed
  schema: config.schema.json      # a JSON Schema for the file, it drives the settings form
env:                              # optional: settings passed as environment variables, through .env
  - name: ECONET_EMAIL
    description: The email address of the EcoNet account
    required: true
  - name: ECONET_PASSWORD
    secret: true                  # hidden from people who can only view
    required: true
  - name: TZ
    default: UTC
storage: matter-data              # a directory the bridge keeps its Matter state in, created before the first start
matter:
  port_env: MATTER_PORT           # the variable the compose file reads the Matter UDP port from
  default_port: 5541              # the port the manager prefers, the next free one is used if it's taken
```

## What the manager does with it

- It clones the repository into `<MANAGER_HOME>/bridges/<name>`, copies `config.example` to `config.file` and creates the `storage` directory.
- It writes `.env` next to the compose file, with these settings:
  - `COMPOSE_PROJECT_NAME=mm-<name>`
  - the Matter port under `port_env`
  - `MATTER_UID`, `MATTER_GID` and `LOG_LEVEL`
  - every `env` setting
- It runs `docker compose up --detach --no-build --pull missing` from the checkout. Anything in the compose file that needs building fails.
- The settings form is generated from the JSON Schema. The manager validates the file against the schema before saving it, and before every start.
- An update fetches the configured branch, resets the checkout to it, pulls the image and recreates the container. The configuration file, `.env` and the storage directory aren't tracked by git, so they survive updates.

## The JSON Schema

The manager supports this subset of JSON Schema:
- `type`, `properties`, `required`, `additionalProperties`, `items`
- `enum`, `const`, `pattern`, `minLength`, `maxLength`, `minimum`, `maximum`, `minItems`, `maxItems`, `oneOf` and `anyOf`
- `title`, `description` and `default`, which label the form

Add `"x-secret": true` to fields like device keys and passwords. They're masked for viewers and shown as password fields. Lists of objects work best with a `name`, `host` or `id` field, because the form uses it to title each entry.

## Checklist

- `.gitignore` lists `config.yaml`, `.env` and the storage directory, so nothing the manager writes is committed.
- The compose service uses `image:` and `network_mode: host`. It reads the port from `${MATTER_PORT:-...}` and the user from `${MATTER_UID:-1000}:${MATTER_GID:-1000}`. It bind mounts `./config.yaml` read only and `./matter-data` to `/data`, with no named volumes.
- The compose service caps its logs with `logging: {driver: local, options: {max-size: "2500k", max-file: "2"}}`.
- The image is published for linux/amd64 and linux/arm64, and every release bumps the `shard.yml` version that SoftwareVersion comes from.
