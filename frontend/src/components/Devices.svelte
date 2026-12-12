<script lang="ts">
  import { api } from "../lib/api";
  import type { BridgeStatus, Device } from "../lib/types";
  import DeviceCard from "./DeviceCard.svelte";

  let { bridge }: { bridge: BridgeStatus } = $props();

  let devices = $state<Device[]>([]);
  let loaded = $state(false);
  let error = $state<string | null>(null);

  // reload whenever the manager reads the bridge again
  $effect(() => {
    const stamp = bridge.matter.updated_at;
    const id = bridge.id;
    void stamp;
    api
      .get<Device[]>(`/api/bridges/${encodeURIComponent(id)}/devices`)
      .then((list) => {
        devices = list;
        error = null;
      })
      .catch((failure) => (error = failure.message))
      .finally(() => (loaded = true));
  });

  function replace(device: Device) {
    devices = devices.map((entry) => (entry.endpoint === device.endpoint ? device : entry));
  }
</script>

{#if error}
  <div class="notice error">{error}</div>
{:else if !loaded}
  <p class="meta">Loading devices</p>
{:else if devices.length === 0}
  <div class="empty card">
    <h2>No devices yet</h2>
    <p class="secondary">
      {#if !bridge.container?.running}
        Start the bridge to see its devices
      {:else if !bridge.matter.commissioned}
        The manager reads devices over Matter once it has paired with the bridge
      {:else if bridge.matter.error}
        {bridge.matter.error}
      {:else}
        The bridge doesn't expose any devices. Check its settings and logs
      {/if}
    </p>
  </div>
{:else}
  <div class="grid">
    {#each devices as device (device.endpoint)}
      <DeviceCard {bridge} {device} onchange={replace} />
    {/each}
  </div>
{/if}

<style>
  .grid {
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(min(100%, 440px), 1fr));
    gap: 16px;
  }

  .empty {
    display: grid;
    gap: 8px;
    max-width: 640px;
    padding: 24px;
  }
</style>
