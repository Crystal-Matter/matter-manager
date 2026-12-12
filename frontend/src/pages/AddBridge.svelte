<script lang="ts">
  import { TriangleAlert } from "@lucide/svelte";
  import { api } from "../lib/api";
  import { app } from "../lib/state.svelte";
  import { router } from "../lib/router.svelte";
  import type { BridgeStatus } from "../lib/types";

  let repository = $state("");
  let branch = $state("");
  let busy = $state(false);
  let error = $state<string | null>(null);

  const known = [
    { repository: "Crystal-Matter/daikin_ac-matter", name: "Daikin air conditioners" },
    { repository: "Crystal-Matter/tuya-matter", name: "Tuya smart plugs and switches" },
  ];

  async function install(event: SubmitEvent) {
    event.preventDefault();
    busy = true;
    error = null;
    try {
      const bridge = await api.post<BridgeStatus>("/api/bridges", { repository, branch: branch || null });
      app.update(bridge);
      router.go(`/bridges/${encodeURIComponent(bridge.id)}/settings`);
    } catch (failure) {
      error = (failure as Error).message;
    } finally {
      busy = false;
    }
  }
</script>

<header class="head">
  <h1>Add a bridge</h1>
  <p class="secondary">
    The manager clones the repository, gives the bridge its own Matter port and copies its example settings. Its image is
    pulled from a registry when it starts, nothing is built on this server
  </p>
</header>

<div class="layout">
  <form class="card panel" onsubmit={install}>
    <label class="field">
      <span>Repository</span>
      <input class="mono" bind:value={repository} placeholder="owner/repository or a git URL" required spellcheck="false" />
      <span class="hint">It needs a matter-bridge.yml manifest at its root</span>
    </label>
    <label class="field">
      <span>Branch or tag <span class="muted">· optional</span></span>
      <input class="mono" bind:value={branch} placeholder="main" spellcheck="false" />
    </label>
    {#if error}
      <div class="notice error"><TriangleAlert size={16} strokeWidth={1.5} /><span class="pre">{error}</span></div>
    {/if}
    <div>
      <button class="primary" disabled={busy || !app.admin}>{busy ? "Cloning" : "Add bridge"}</button>
    </div>
  </form>

  <aside class="card panel">
    <h2>Known bridges</h2>
    <ul>
      {#each known as entry (entry.repository)}
        {@const installed = app.bridgeList.some((bridge) => bridge.repository.endsWith(entry.repository))}
        <li>
          <div>
            <p>{entry.name}</p>
            <p class="meta">{entry.repository}</p>
          </div>
          {#if installed}
            <span class="meta">Installed</span>
          {:else}
            <button class="small" type="button" onclick={() => (repository = entry.repository)}>Use</button>
          {/if}
        </li>
      {/each}
    </ul>
  </aside>
</div>

<style>
  .head {
    display: grid;
    gap: 8px;
    max-width: 640px;
    margin-bottom: 24px;
  }

  .layout {
    display: grid;
    grid-template-columns: minmax(0, 560px) minmax(0, 360px);
    gap: 16px;
    align-items: start;
  }

  .panel {
    display: grid;
    gap: 16px;
    padding: 20px;
  }

  ul {
    list-style: none;
    margin: 0;
    padding: 0;
    display: grid;
    gap: 12px;
  }

  li {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 12px;
  }

  .pre {
    white-space: pre-wrap;
  }

  @media (max-width: 1000px) {
    .layout {
      grid-template-columns: 1fr;
    }
  }
</style>
