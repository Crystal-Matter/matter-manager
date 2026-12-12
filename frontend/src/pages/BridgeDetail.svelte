<script lang="ts">
  import { Play, Square, RotateCw, Download, Trash2, TriangleAlert } from "@lucide/svelte";
  import { api } from "../lib/api";
  import { app } from "../lib/state.svelte";
  import { bridgePath, router } from "../lib/router.svelte";
  import { bridgeLamp, bridgeSummary, since, shortRepository } from "../lib/format";
  import type { BridgeStatus } from "../lib/types";
  import Lamp from "../components/Lamp.svelte";
  import Devices from "../components/Devices.svelte";
  import Settings from "../components/Settings.svelte";
  import Logs from "../components/Logs.svelte";
  import PairingPanel from "../components/PairingPanel.svelte";
  import UpdateMeter from "../components/UpdateMeter.svelte";

  let { id, tab }: { id: string; tab: string } = $props();

  const bridge = $derived(app.bridges[id]);
  let busy = $state(false);
  let error = $state<string | null>(null);

  const tabs = [
    { id: "devices", name: "Devices" },
    { id: "settings", name: "Settings" },
    { id: "logs", name: "Logs" },
    { id: "pairing", name: "Pairing" },
  ];

  async function act(action: "start" | "stop" | "restart" | "update") {
    busy = true;
    error = null;
    try {
      app.update(await api.post<BridgeStatus>(`/api/bridges/${encodeURIComponent(id)}/${action}`));
    } catch (failure) {
      error = (failure as Error).message;
    } finally {
      busy = false;
    }
  }

  async function remove() {
    if (!confirm(`Remove ${bridge.title}? Its container, settings and Matter pairing are deleted, and home controllers show it as not responding until it's removed from them too.`)) return;
    busy = true;
    try {
      await api.delete(`/api/bridges/${encodeURIComponent(id)}`);
      app.remove(id);
      router.go("/");
    } catch (failure) {
      error = (failure as Error).message;
      busy = false;
    }
  }
</script>

{#if !bridge}
  <h1>Not found</h1>
  <p class="secondary" style="margin-top: 8px">There's no bridge called {id}</p>
{:else}
  <header class="head">
    <div class="identity">
      <div class="title">
        <Lamp state={bridgeLamp(bridge)} label={bridgeSummary(bridge)} />
        <h1>{bridge.title}</h1>
      </div>
      {#if bridge.description}<p class="secondary">{bridge.description}</p>{/if}
    </div>
    {#if app.admin}
      <div class="actions">
        {#if bridge.container?.running}
          <button disabled={busy || !!bridge.operation} onclick={() => act("restart")}><RotateCw size={16} strokeWidth={1.5} />Restart</button>
          <button disabled={busy || !!bridge.operation} onclick={() => act("stop")}><Square size={16} strokeWidth={1.5} />Stop</button>
        {:else}
          <button class="primary" disabled={busy || !!bridge.operation || !bridge.configured} onclick={() => act("start")}>
            <Play size={16} strokeWidth={1.5} />Start
          </button>
        {/if}
        <button class:primary={bridge.update?.available} disabled={busy || !!bridge.operation} onclick={() => act("update")}>
          <Download size={16} strokeWidth={1.5} />Update
        </button>
        <button class="quiet icon danger" title="Remove bridge" aria-label="Remove bridge" disabled={busy} onclick={remove}>
          <Trash2 size={16} strokeWidth={1.5} />
        </button>
      </div>
    {/if}
  </header>

  <dl class="strip card">
    <div><dt>State</dt><dd>{bridgeSummary(bridge)}</dd></div>
    <div>
      <dt>Up for</dt>
      <dd class="num">{bridge.container?.running ? since(bridge.container.started_at) || "–" : "–"}</dd>
    </div>
    <div><dt>Restarts</dt><dd class="num">{bridge.container?.restart_count ?? 0}</dd></div>
    <div><dt>Matter</dt><dd class="mono">udp {bridge.port} · node {bridge.matter.node_id}</dd></div>
    <div><dt>Version</dt><dd class="mono">{bridge.matter.software_version ?? "–"}</dd></div>
    <div><dt>Source</dt><dd class="mono">{shortRepository(bridge.repository)}{bridge.branch ? `#${bridge.branch}` : ""}</dd></div>
  </dl>

  {#if bridge.progress}
    <div class="card progress gap"><UpdateMeter progress={bridge.progress} /></div>
  {:else if bridge.update?.available}
    <div class="notice gap">
      <Download size={16} strokeWidth={1.5} />
      <span>Update available: {bridge.update.reasons.join(", ").toLowerCase()}{app.admin ? "" : ". Ask an admin to update it"}</span>
    </div>
  {/if}
  {#if bridge.update?.error && !bridge.progress}
    <div class="notice gap"><TriangleAlert size={16} strokeWidth={1.5} /><span>{bridge.update.error}</span></div>
  {/if}

  {#if error}
    <div class="notice error gap"><TriangleAlert size={16} strokeWidth={1.5} />{error}</div>
  {/if}
  {#if bridge.operation_error}
    <div class="notice error gap"><TriangleAlert size={16} strokeWidth={1.5} /><span class="pre">{bridge.operation_error}</span></div>
  {/if}
  {#if bridge.manifest_error}
    <div class="notice error gap"><TriangleAlert size={16} strokeWidth={1.5} />{bridge.manifest_error}</div>
  {/if}
  {#if !bridge.configured && !bridge.container}
    <div class="notice gap">
      <TriangleAlert size={16} strokeWidth={1.5} />
      <span>Configure the bridge before starting it: {bridge.config_errors.join("; ")}. <a class="link" href={bridgePath(id, "settings")}>Open settings</a></span>
    </div>
  {/if}

  <nav class="tabs" aria-label="Bridge sections">
    {#each tabs as entry (entry.id)}
      <a href={bridgePath(id, entry.id)} class:active={tab === entry.id} aria-current={tab === entry.id ? "page" : undefined}>
        {entry.name}
        {#if entry.id === "devices" && bridge.devices.total}<span class="meta">{bridge.devices.total}</span>{/if}
      </a>
    {/each}
  </nav>

  <section class="body">
    {#if tab === "settings"}
      <Settings {bridge} />
    {:else if tab === "logs"}
      <Logs {bridge} />
    {:else if tab === "pairing"}
      <PairingPanel {bridge} />
    {:else}
      <Devices {bridge} />
    {/if}
  </section>
{/if}

<style>
  .head {
    display: flex;
    justify-content: space-between;
    align-items: flex-start;
    gap: 24px;
    margin-bottom: 24px;
  }

  .identity {
    display: grid;
    gap: 8px;
  }

  .title {
    display: flex;
    align-items: center;
    gap: 12px;
  }

  .actions {
    display: flex;
    gap: 8px;
    flex-wrap: wrap;
    justify-content: flex-end;
  }

  .strip {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(150px, 1fr));
    gap: 16px 24px;
    margin: 0 0 24px;
    padding: 16px 20px;
  }

  .strip div {
    display: grid;
    gap: 4px;
    min-width: 0;
  }

  dt {
    font-size: 12px;
    line-height: 16px;
    color: var(--muted);
  }

  dd {
    margin: 0;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  dd.mono {
    font-size: 13px;
  }

  .gap {
    margin-bottom: 16px;
  }

  .progress {
    padding: 16px 20px;
  }

  .pre {
    white-space: pre-wrap;
    font-family: var(--mono);
    font-size: 12px;
  }

  .link {
    color: var(--accent-ink);
  }

  .tabs {
    display: flex;
    gap: 4px;
    margin-bottom: 24px;
    border-bottom: 1px solid var(--line);
  }

  .tabs a {
    display: flex;
    align-items: center;
    gap: 8px;
    height: 40px;
    padding: 0 12px;
    color: var(--text-2);
    border-bottom: 2px solid transparent;
    margin-bottom: -1px;
    transition:
      color var(--fast) var(--ease),
      border-color var(--fast) var(--ease);
  }

  .tabs a:hover {
    color: var(--text);
  }

  .tabs a.active {
    color: var(--text);
    border-bottom-color: var(--accent);
  }

  @media (max-width: 860px) {
    .head {
      flex-direction: column;
    }

    .actions {
      justify-content: flex-start;
    }
  }
</style>
