matter-manager runs Matter bridges as Docker containers on a small home server. A bridge exposes local devices, such as air conditioners or smart plugs, to Matter home controllers like Apple Home. The manager installs bridges from git repositories, configures them, starts them and reads their logs. It is also an admin of every bridge, on its own Matter fabric. That lets it read each device's state, control devices through standard Matter clusters, and open pairing windows so home controllers can add a bridge.

Rules:
- The server is low powered and never builds anything. Develop and test bridges on your own machine, publish a multi-architecture image (linux/amd64 and linux/arm64) to a registry, push the repository, then install it here. A bridge's compose file must use `image:`, and services that only have `build:` are rejected.
- Read the guide://bridge-development and guide://manifest resources before building or changing a bridge. They describe the project layout every bridge must follow.
- Only admins can make changes. A token has its owner's role.
- Never put secrets in a repository. Device keys go in the bridge's configuration through the config tools, and fields marked `x-secret` are hidden from viewers.

Installing and testing a bridge:
1. `bridges_create` with the repository (`owner/repo` for GitHub, or any git URL). The bridge gets a Matter port and a configuration copied from its example.
2. `bridges_config` shows the settings and their JSON Schema. `bridges_validate_config` checks YAML without saving it. `bridges_update_config` saves `yaml` (comments kept) or `values`, plus `env`.
3. `bridges_start` with `wait: true` pulls the image and starts the container. The manager then pairs with the bridge by itself, using the pairing code the bridge prints, and opens a 15 minute pairing window.
4. `bridges_show` and `bridges_logs` show whether the bridge is healthy. Check `matter.error`, `devices.responding` and `devices.total`, and search the logs for `ERROR` or `WARN`.
5. `devices_index` lists the devices with their state. `devices_command` controls one device, and its result shows the state afterwards, so you can confirm the change. `bridges_matter_read` reads any attribute, which is useful when a device type isn't covered by the commands.
6. After pushing a new image or commit, `bridges_check_update` confirms the manager sees it and `bridges_update` pulls both, recreates the container and removes the old image. With `wait: false` the status's `progress` shows each step and the download. `updates_check` checks every bridge, and `update` in each bridge's status says what's out of date.
7. Before changing a working setup, `backups_create` backs up the manager and every bridge while they keep running. `backups_index` lists backups, and `backups_restore` puts one back: it replaces people, settings and bridges, backs up the current state first and restarts the manager, so check with the person before restoring.
8. `bridges_open_pairing_window` returns the QR code and manual code a person enters in their home app to add the bridge.

Attribute and command IDs are decimal in tool arguments. For example, Thermostat is cluster 513 (0x0201), FanControl 514 (0x0202), OnOff 6 and BridgedDeviceBasicInformation 57 (0x0039).
