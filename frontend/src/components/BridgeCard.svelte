<script lang="ts">
  import { QrCode, ArrowRight, Download } from "@lucide/svelte";
  import type { BridgeStatus } from "../lib/types";
  import { api } from "../lib/api";
  import UpdateMeter from "./UpdateMeter.svelte";
  import { bridgeLamp, bridgeSummary, since, shortRepository } from "../lib/format";
  import { bridgePath } from "../lib/router.svelte";
  import { app } from "../lib/state.svelte";
  import Lamp from "./Lamp.svelte";

  let { bridge }: { bridge: BridgeStatus } = $props();

  const lamp = $derived(bridgeLamp(bridge));
  const uptime = $derived(bridge.container?.running ? since(bridge.container.started_at) : "");
  const homeAdmins = $derived(bridge.matter.admins.filter((admin) => !admin.manager));
  const share = $derived(bridge.devices.total ? (bridge.devices.responding / bridge.devices.total) * 100 : 0);
  let updateError = $state<string | null>(null);

  async function update() {
    updateError = null;
    try {
      app.update(await api.post<BridgeStatus>(`/api/bridges/${encodeURIComponent(bridge.id)}/update`));
    } catch (failure) {
      updateError = (failure as Error).message;
    }
  }
</script>

<article class="bridge card">
  <a class="top" href={bridgePath(bridge.id)}>
    <div class="title">
      <Lamp state={lamp} label={bridgeSummary(bridge)} />
      <h2>{bridge.title}</h2>
      <ArrowRight class="go" size={16} strokeWidth={1.5} />
    </div>
    <p class="meta">{shortRepository(bridge.repository)} · udp {bridge.port}{#if bridge.matter.software_version} · v{bridge.matter.software_version}{/if}</p>
  </a>

  <dl class="facts">
    <div>
      <dt>State</dt>
      <dd>{bridgeSummary(bridge)}{#if uptime}<span class="muted">{` · ${uptime}`}</span>{/if}</dd>
    </div>
    <div>
      <dt>Devices</dt>
      <dd>
        <span class="num">{bridge.devices.responding} of {bridge.devices.total} responding</span>
        {#if bridge.devices.total}
          <span class="meter" aria-hidden="true"><span style="width: {share}%" class:short={share < 100}></span></span>
        {/if}
      </dd>
    </div>
    <div>
      <dt>Paired with</dt>
      <dd>
        {#if homeAdmins.length}
          {homeAdmins.map((admin) => admin.controller ?? (admin.label || `Fabric ${admin.fabric_index}`)).join(", ")}
        {:else if bridge.matter.commissioned}
          <span class="muted">Only this manager</span>
        {:else}
          <span class="muted">Nothing yet</span>
        {/if}
      </dd>
    </div>
  </dl>

  {#if bridge.progress}
    <UpdateMeter progress={bridge.progress} />
  {:else if bridge.update?.available}
    <p class="update"><span class="dot" aria-hidden="true"></span>Update available<span class="muted">{` · ${bridge.update.reasons[0]}`}</span></p>
  {/if}

  {#if updateError || bridge.operation_error || bridge.manifest_error}
    <p class="problem">{updateError ?? bridge.operation_error ?? bridge.manifest_error}</p>
  {/if}

  {#if app.admin && ((bridge.container?.running && bridge.matter.commissioned) || bridge.update?.available)}
    <div class="actions">
      {#if bridge.container?.running && bridge.matter.commissioned}
        <a class="button small" href={bridgePath(bridge.id, "pairing")}>
          <QrCode size={16} strokeWidth={1.5} />
          {bridge.pairing ? "Pairing window open" : "Pair with a home controller"}
        </a>
      {/if}
      {#if bridge.update?.available}
        <button class="small" disabled={!!bridge.operation} onclick={update}><Download size={16} strokeWidth={1.5} />Update</button>
      {/if}
    </div>
  {/if}
</article>

<style>
  .bridge {
    display: grid;
    align-content: start;
    gap: 16px;
    padding: 20px;
    transition: border-color var(--fast) var(--ease);
  }

  .bridge:hover {
    border-color: var(--line-strong);
  }

  .top {
    display: grid;
    gap: 4px;
  }

  .title {
    display: flex;
    align-items: center;
    gap: 10px;
  }

  .title h2 {
    flex: 1;
    min-width: 0;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  .title :global(.go) {
    color: var(--muted);
    transition: transform var(--fast) var(--ease);
  }

  .top:hover :global(.go) {
    transform: translateX(2px);
    color: var(--text-2);
  }

  .top .meta {
    padding-left: 20px;
  }

  .facts {
    display: grid;
    gap: 8px;
    margin: 0;
    padding-top: 16px;
    border-top: 1px solid var(--line);
  }

  .facts div {
    display: grid;
    grid-template-columns: 96px minmax(0, 1fr);
    gap: 12px;
  }

  dt {
    color: var(--muted);
  }

  dd {
    margin: 0;
    display: flex;
    align-items: center;
    gap: 12px;
    min-width: 0;
  }

  .meter {
    flex: 1;
    max-width: 120px;
    height: 4px;
    border-radius: 2px;
    background: var(--raised-2);
    overflow: hidden;
  }

  .meter span {
    display: block;
    height: 100%;
    background: var(--positive);
    border-radius: 2px;
    transition: width 400ms var(--ease);
  }

  .meter span.short {
    background: var(--accent);
  }

  .problem {
    font-size: 13px;
    color: var(--negative);
  }

  .actions {
    display: flex;
    gap: 8px;
  }

  .update {
    display: flex;
    align-items: center;
    gap: 8px;
    font-size: 13px;
    min-width: 0;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }

  .dot {
    flex: none;
    width: 6px;
    height: 6px;
    border-radius: 50%;
    background: var(--accent);
  }
</style>
