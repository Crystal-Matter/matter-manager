# Building a Matter bridge for matter-manager

A bridge is a small service that exposes local devices, such as air conditioners, plugs or water heaters, to Matter home controllers. It runs as one container on the home server. The manager installs it from its git repository, configures it, starts it and pairs it with home controllers.

The reference bridges are [Crystal-Matter/daikin_ac-matter](https://github.com/Crystal-Matter/daikin_ac-matter) and [Crystal-Matter/tuya-matter](https://github.com/Crystal-Matter/tuya-matter). Copy their structure, and read their source when this guide leaves a detail open. Bridges are written in [Crystal](https://crystal-lang.org) with the [Crystal-Matter/matter](https://github.com/Crystal-Matter/matter) library.

## Ground rules

1. **Nothing is built on the server.** It is low powered, so the manager only pulls images. Build and test on your own machine, then publish a multi-architecture image (linux/amd64 and linux/arm64).
2. **Talk to devices locally.** Use the device's own LAN protocol, not a cloud API, wherever one exists. Put the protocol in its own library shard, with its own specs, like [stakach/daikin_ac](https://github.com/stakach/daikin_ac). The bridge depends on it.
3. **Never commit secrets.** Device keys and passwords are set through the manager's settings, and the schema marks them `x-secret`.
4. **One bridge, many devices.** The configuration lists every device. Each device becomes a bridged endpoint under one aggregator.

## Repository layout

```
<name>-matter/
├── matter-bridge.yml          # the manifest, see guide://manifest
├── config.example.yaml        # a working example configuration with documentation IP addresses (192.0.2.x)
├── config.schema.json         # JSON Schema for config.yaml, secrets marked "x-secret": true
├── docker-compose.yml         # image:, host network, bind mounts, MATTER_PORT from .env
├── Dockerfile                 # static, multi-architecture, FROM scratch
├── .dockerignore              # only Dockerfile, shard.yml, shard.lock and src/
├── .gitignore                 # /bin/ /lib/ /config.yaml /.env /matter-data/* !/matter-data/.keep
├── matter-data/.keep          # the bind mounted Matter state directory
├── scripts/publish-image.sh   # docker buildx build --platform linux/amd64,linux/arm64 --push
├── shard.yml                  # matter (Crystal-Matter/matter, branch develop), the device library, ameba ~> 1.7
├── src/<name>-matter.cr       # require "./<module>"; require "./<module>/cli"; exit Module::CLI.run
├── src/<module>.cr            # requires the library and the bridge's files
├── src/<module>/cli.cr        # environment variables, storage, start and shutdown
├── src/<module>/config.cr     # YAML::Serializable::Strict configuration with validation
├── src/<module>/bridge.cr     # the Matter::Device subclass
├── src/<module>/<device>.cr   # one file per device kind: its clusters and how they map to the device
├── spec/                      # specs against a fake device, see Testing
└── .github/workflows/ci.yml   # format, ameba, spec, build, docker compose config, a docker build job
```

## The CLI contract

Every bridge reads the same environment variables. Defaults are for running from the checkout during development.

| Variable | Purpose | Default |
| --- | --- | --- |
| `<PREFIX>_CONFIG_FILE` | The configuration file | `config.yaml` |
| `MATTER_STORAGE_FILE` | The Matter state (fabrics, endpoints, identity) | `data/<name>.yml`, and `/data/<name>.yml` in the image |
| `MATTER_PORT` | The Matter UDP port. Every bridge on the host needs its own | `5540` |
| `LOG_LEVEL` | `trace`, `debug`, `info`, `warn` or `error` | `info` |

`--help` prints these and exits 0. CI and the image build both run it. Copy `cli.cr` from daikin_ac-matter, which does the following:
- It waits for a usable LAN address (`Matter::Network.local_ip_addresses_by_interface`).
- It opens `Matter::Storage::YamlFile` and starts the bridge.
- It shuts down cleanly on SIGTERM (`Process.on_terminate`).
- It reports configuration errors as one line on stderr, with exit code 1.

**The pairing code line is required.** While the bridge isn't commissioned, it must print this line to stdout and flush:

```
Matter manual pairing code: 3497-011-2332
```

The manager reads this line from the container's output to pair with a new bridge. Print it from `started_commissioning_mode`:

```crystal
protected def started_commissioning_mode : Nil
  payload = Matter::SetupPayload::QRCode.generate_qr_code(discriminator, setup_pin, vendor_id, product_id,
    capabilities: Matter::SetupPayload::QRCode::DiscoveryCapability::OnNetwork)
  puts "Matter QR payload: #{payload}"
  puts "Matter manual pairing code: #{Matter::SetupPayload.generate_manual_code(discriminator, setup_pin)}"
  STDOUT.flush
end
```

## The bridge device

The bridge is one `Matter::Device` subclass with an aggregator on endpoint 1. Each configured device is an endpoint built from an `endpoint_template`, with `BRIDGED_NODE` among its device types and a `BridgedDeviceBasicInformation` cluster:

```crystal
class Bridge < Matter::Device
  AGGREGATOR_ENDPOINT = 1_u16
  private alias Info = Matter::Cluster::BridgedDeviceBasicInformation

  endpoint AGGREGATOR_ENDPOINT, device_type: Matter::DeviceType::AGGREGATOR

  endpoint_template :air_conditioner,
    device_type: [Matter::DeviceType::THERMOSTAT, Matter::DeviceType::BRIDGED_NODE],
    parameters: {name: String, unique_id: String, swing: String} do
    cluster AirConditioner                       # a Matter::Cluster::Thermostat subclass
    cluster Fan, swing: Swing.parse(swing)       # a Matter::Cluster::FanControl subclass
    cluster Matter::Cluster::Identify
    cluster Matter::Cluster::Groups
    cluster Info, vendor_name: "Daikin", product_name: "Daikin Air Conditioner",
      node_label: name, unique_id: unique_id, reachable: false
  end
end
```

The subclass implements:
- `device_name`
- `primary_device_type_id` (`Matter::DeviceType::ROOT_NODE`)
- `vendor_id` (`Matter::SetupPayload::TEST_VENDOR_ID_MINIMUM`)
- `product_id`, a distinct `0xE0xx` value per bridge: EcoNet is `0xE001`, Tuya `0xE002`, Daikin `0xE003`, so take the next free one
- `discriminator`, `setup_pin` and `unique_id`

Generate the identity once with `generate_random_discriminator`, `generate_random_pin` and `generate_unique_id`, and keep it in its own storage collection. A restart must keep the same pairing code.

**Endpoints persist.** The library restores endpoints from storage when the bridge starts. Rebind them by a stable unique ID derived from the device's address or ID, never by position in the configuration, so reordering the configuration keeps every device's endpoint and home controllers keep their rooms and automations:
- Remove endpoints whose device left the configuration with `remove_endpoint(id, notify_subscribers: false)`.
- Add new devices with `add_endpoint(:template, parent_endpoint: AGGREGATOR_ENDPOINT, ...)`.
- If a fixed attribute such as a fan's rock support changes, replace the endpoint, because controllers cache fixed attributes.

See `configure_units` in daikin_ac-matter's `bridge.cr`.

**Reachability.** Set `reachable: false` when an endpoint is created. Set it to true after the first successful poll, and back to false after several failed polls in a row (Daikin uses 3). The manager counts devices as responding from this attribute.

**Names.** Set `node_label` from the configured name, falling back to a name built from the address, at most 32 bytes.

**Grouped controls.** A device made of several controls, like a remote's buttons, is a bridged node with each control as a child endpoint (`parent_endpoint:` the device, and in its Descriptor PartsList). Name each child and the manager shows it as a control of the device, with its own switch, instead of merging it into the device's state. A child is named by a Fixed Label entry called `name`, or by the label of a manufacturer semantic tag. Children without a name are merged into the device as before, like the sensors of a composed device.

**Where controls sit.** The manager lays a device's controls out from the semantic tags in each child's Descriptor TagList, using Matter's Common Position namespace (`0x08`):

| Tag | Meaning |
|---|---|
| `5` Row, `6` Column | The row or column number, counting from 1, in the tag's label |
| `0` Left, `1` Right | The first or last of three columns |
| `2` Top, `3` Bottom | The first or last of three rows |
| `4` Middle | The middle row and column, unless another tag says otherwise |

A control can carry two tags, such as Top and Left for a corner. Rows and columns that nothing sits in are closed up. Controls with no position are placed in the order of their Common Number tag (`0x07`), then by endpoint. The matter library doesn't yet take a label on a standard tag, which Row and Column need, so bridges built with it use Left, Right, Top, Bottom and Middle. See `POSITIONS` in samsung_tv_matter's `bridge.cr`.

An admin can rearrange a device's controls in the manager. That arrangement is stored by the device's `unique_id` and replaces the bridge's layout until it's reset.

## Versions: SoftwareVersion and ConfigurationVersion

Home controllers read a bridge's structure once, when they first see it: its endpoints, each endpoint's device types and clusters, and fixed attributes like FeatureMap. Then they cache it. Two Basic Information attributes tell them when to look again.

**SoftwareVersion** (`0x0009`) and **SoftwareVersionString** (`0x000A`) identify the bridge's build. Both are fixed while the bridge runs, and the number must increase with every release. Take them from `shard.yml`, so a release only bumps the version there:

```crystal
module DaikinMatter
  VERSION = {{ `shards version "#{__DIR__}"`.chomp.stringify }}

  # 1.4.2 becomes 1_004_002, increasing with every release
  SOFTWARE_VERSION = VERSION.split('.').first(3).map(&.to_u32).reduce(0_u32) { |total, part| total * 1000 + part }
end

class Bridge < Matter::Device
  def software_version : UInt32
    SOFTWARE_VERSION
  end

  def software_version_string : String
    VERSION
  end
end
```

Bump the `shard.yml` version for every image you publish: the patch number for fixes, the minor number for new features. The manager shows the version string, and controllers use the number to tell builds apart.

**ConfigurationVersion** (`0x0018`) counts changes to the bridge's structure. It's stored with the bridge's Matter state and never goes backwards. A controller that sees it change re-reads the bridge. Matter 1.4 added it, and controllers that predate 1.4 ignore it, so recreate endpoints too (see below).

- **Devices added or removed while running.** `add_endpoint` and `remove_endpoint` bump it for you, but only once the bridge has started.
- **Structure changes made at start up.** The reference bridges rebuild their endpoints from the configuration before the bridge starts, so nothing bumps automatically. This covers new clusters in a template, changed features, a device added to or removed from the configuration, and fixed attributes like the fan's rock support. Record a fingerprint of the structure in storage and compare it once the bridge is running:

  ```crystal
  # Bump STRUCTURE_REVISION whenever a release changes a template's device types,
  # clusters, features or fixed attributes
  STRUCTURE_REVISION = 2

  # @storage is the Matter::Storage::Backend passed to initialize, keep a reference to it
  protected def on_started : Nil
    fingerprint = "#{STRUCTURE_REVISION}:#{endpoint_ids.sort.join(',')}"
    stored = @storage.read("daikin_matter", "structure").try { |record| record["fingerprint"]?.as?(String) }
    unless stored == fingerprint
      # nothing stored means a new bridge, which controllers haven't cached yet
      basic_info.increase_configuration_version if stored
      @storage.write("daikin_matter", "structure", Matter::Storage::Document{"fingerprint" => fingerprint})
    end
    # ... start the device workers
  end
  ```

- **One bridged device changed.** Bridged Device Basic Information has its own optional ConfigurationVersion. Give each template `configuration_version: 1_u32` on its `Info` cluster. When one device's configuration changes, call `increase_bridged_configuration_version(endpoint_id)`, which also bumps the bridge's own version. A config edit that changes what the device exposes counts, like a different swing setting. A changed name doesn't, because `node_label` is reported like any other attribute.
- **Not structure.** Attribute values like temperatures, modes and reachability, and the bridge's own code fixes, don't change ConfigurationVersion. Code fixes change SoftwareVersion.

**Make structure changes safe for controllers that ignore the version.** Apple Home doesn't reliably re-read an endpoint it already knows. So when a release changes an existing endpoint's clusters, features or fixed attributes, also give that endpoint a new number: remove it and add it again, as `configure_units` does in daikin_ac-matter when the swing setting changes. The home app sees an accessory removed and a new one added, so it reads the new shape, but it drops that accessory's room and automations. Prefer adding capabilities as new endpoints, and call out any release that recreates endpoints in its notes. New attribute values in clusters a controller already knows need none of this.

## Matter clusters and the protocol lock

Use the standard clusters for the device kind, so every controller and the manager understand them:

| Device | Device types | Clusters |
| --- | --- | --- |
| Plug, switch, relay | ON_OFF_PLUG_IN_UNIT | OnOff |
| Dimmer, light | DIMMABLE_LIGHT | OnOff, LevelControl |
| Air conditioner, heat pump | THERMOSTAT | Thermostat (Heating, Cooling, Automode), FanControl (MultiSpeed, Auto, Rocking) |
| Heater, water heater | THERMOSTAT or WATER_HEATER | Thermostat (Heating) |
| Sensor | TEMPERATURE_SENSOR, HUMIDITY_SENSOR | TemperatureMeasurement, RelativeHumidityMeasurement |

Subclass the cluster to connect it to the device, overriding `handle_write_attribute` and the command handlers.

**Every Matter request is handled while holding the node's protocol lock.** A handler that waits on the network, or on a mutex another fiber holds while it updates attributes, stalls every controller or deadlocks the bridge. Two rules prevent this:

1. **No device I/O in handlers.** A write or command records the new value, queues a change and returns success straight away. One worker fiber per device applies queued changes and polls the device. If the device rejects a change, the worker rolls the attribute back and logs a warning. Use a small bounded queue (`Channel(Change).new(16)`). If it's full, restore the old value and return a failure status.
2. **Publish state under the lock, never while holding your own lock.** The worker reads the device without holding the protocol lock. It then updates attributes inside `device.with_protocol_lock { ... }`, after releasing any per-device mutex. Taking the two locks in the opposite order deadlocks: a controller holds the protocol lock and waits for your mutex, while your poll holds your mutex and waits for the protocol lock.

While a queued change is pending, a poll must not overwrite the attribute with the device's old state. Skip reporting until the change is applied, as `Unit#refresh` does in daikin_ac-matter. daikin_ac-matter's `unit.cr` is the reference implementation.

## Configuration

`config.yaml` maps to classes that include `YAML::Serializable::Strict`, so unknown keys are errors. Validate every field, with messages that name the entry, like `air_conditioner[1].key must be the 13 digit key printed on the adapter`. Reject duplicate devices. `config.schema.json` must describe the same rules so the manager catches mistakes before the bridge starts. Keep `config.example.yaml` working: the manager copies it when it installs the bridge, and CI should parse it.

## Docker

The Dockerfile has three stages, copied from tuya-matter:
1. Compile on `$BUILDPLATFORM` with `--cross-compile --target <arch>-alpine-linux-musl --release --static`.
2. Link on the target platform against alpine's `*-static` packages, and run `--help` as a smoke test.
3. `FROM scratch` with CA certificates, zoneinfo, a `/data` directory owned by 10001, `USER 10001:10001`, and `MATTER_STORAGE_FILE=/data/<name>.yml`.

`docker-compose.yml`:

```yaml
services:
  <name>:
    container_name: <short-name>
    image: <docker-hub-user>/<name>:latest
    # build: .
    network_mode: host                  # mDNS and Matter need the host network
    restart: unless-stopped
    user: "${MATTER_UID:-1000}:${MATTER_GID:-1000}"
    environment:
      MATTER_PORT: "${MATTER_PORT:-5540}"
      LOG_LEVEL: "${LOG_LEVEL:-info}"
    # at most 5 MB of output, in two compressed files
    logging:
      driver: local
      options:
        max-size: "2500k"
        max-file: "2"
    volumes:
      - type: bind
        source: ./config.yaml
        target: /app/config.yaml
        read_only: true
        bind:
          create_host_path: false
      - type: bind
        source: ./matter-data
        target: /data
        bind:
          create_host_path: false
```

Use bind mounts, never named volumes. The manager keeps each bridge's files in its checkout, so they're backed up and removed together.

### Logs

Home servers usually run from SD cards or small flash drives, which are slow to write and wear out. Keep a bridge's output small:

- **Cap it.** Every service sets the `logging` block above: the `local` driver keeps at most two 2.5 MB files and compresses the older one. Without a cap, Docker's default `json-file` driver grows until the disk fills. The manager adds this cap to a service with no `logging` block, but a bridge run on its own with `docker compose` doesn't have the manager, so set it in the repository.
- **Don't pick a different driver in the compose file.** The manager reads the pairing code and the Logs tab through `docker logs`, so the driver must support reading logs back, which rules out `none`, `syslog` and `gelf`. Don't use `journald` here either: Docker rejects `max-size` for it, and Docker Desktop doesn't have it, which would break local development.
- **Log little at `info`.** Log startup, configuration problems, changes sent to devices, devices going offline and coming back, and errors. Log every poll and every Matter message only at `debug`. The Matter library logs mDNS and every interaction at `debug`, several lines a second, so never ship `debug` as the default.
- **Keeping logs in RAM is the host's choice, made in the manager.** Docker has no RAM-only driver that `docker logs` can read except `journald` with volatile storage. On a host set up for it, the manager's `BRIDGE_LOG_DRIVER=journald` replaces every bridge's `logging` block with a compose override, so bridge repositories keep the capped `local` driver and need no changes.

Publish with `scripts/publish-image.sh`, which runs `docker buildx build --pull --platform linux/amd64,linux/arm64 --tag <image>:latest --push .`

## Testing

- **Library specs.** Run them against a fake device server built on `HTTP::Server`, or a fake TCP server, that keeps state and can be told to fail. Add live specs gated by environment variables, such as `DAIKIN_HOST`, for checks against a real device.
- **Bridge specs.** Start the bridge against the fake device with `Matter::Storage::Memory`. Invoke cluster writes and commands directly inside `bridge.with_protocol_lock { ... }`, the way a controller would. Check that:
  - the fake device receives the change and the attribute keeps the new value
  - a rejected change rolls back
  - a poll doesn't overwrite a queued change
  - reachability follows failures
  - endpoints keep their numbers when the configuration is reordered
  - a command that arrives during a slow poll completes. This is the deadlock regression test: make the fake device answer slowly.
- **CI** runs `crystal tool format --check`, `bin/ameba`, `crystal spec`, `shards build`, `docker compose config --quiet`, and a docker job that builds the image and runs `--help`.

## Installing and testing with the manager

When the image is published and the repository is pushed:

1. `bridges_create` with `owner/repo`. The manager validates the manifest, clones the repository and assigns a port.
2. `bridges_config`, then `bridges_update_config` with real device addresses and keys. Fix any problems it returns.
3. `bridges_start` with `wait: true`, then `bridges_logs` to check it started. The manager pairs with the bridge by itself within one poll, about 15 seconds.
4. `bridges_show`:
   - `matter.commissioned` should be true and `matter.error` null.
   - `devices.responding` should equal `devices.total`.
5. `devices_index`, then `devices_command` for each control. Confirm the returned state changed, then check the physical device or its own app.
6. Push fixes as new commits and images, then run `bridges_update` with `wait: true`.
7. `bridges_open_pairing_window`, and give the person the code to add the bridge in their home app.
