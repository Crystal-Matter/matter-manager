<script lang="ts">
  import { Plus } from "@lucide/svelte";
  import { app } from "../lib/state.svelte";
  import BridgeCard from "../components/BridgeCard.svelte";

  const bridges = $derived(app.bridgeList);
  const devices = $derived(bridges.reduce((total, bridge) => total + bridge.devices.total, 0));
  const responding = $derived(bridges.reduce((total, bridge) => total + bridge.devices.responding, 0));
  const running = $derived(bridges.filter((bridge) => bridge.container?.running).length);
</script>

<header class="head">
  <div>
    <h1>Bridges</h1>
    {#if bridges.length}
      <p class="secondary summary num">
        {running} of {bridges.length} running · {responding} of {devices} devices responding
      </p>
    {/if}
  </div>
  {#if app.admin}
    <a class="button primary" href="#/bridges/add"><Plus size={16} strokeWidth={1.5} />Add a bridge</a>
  {/if}
</header>

{#if bridges.length === 0}
  <section class="empty card">
    <h2>No bridges yet</h2>
    <p class="secondary">
      A bridge is a container that exposes devices, like air conditioners or smart plugs, to Matter home controllers.
      Add one from its git repository, for example <span class="mono">Crystal-Matter/daikin_ac-matter</span>
    </p>
    {#if app.admin}
      <a class="button primary" href="#/bridges/add">Add a bridge</a>
    {:else}
      <p class="hint">Ask an admin to add one</p>
    {/if}
  </section>
{:else}
  <div class="grid">
    {#each bridges as bridge (bridge.id)}
      <BridgeCard {bridge} />
    {/each}
  </div>
{/if}

<style>
  .head {
    display: flex;
    align-items: flex-end;
    justify-content: space-between;
    gap: 16px;
    margin-bottom: 24px;
  }

  .summary {
    margin-top: 8px;
  }

  .grid {
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(360px, 1fr));
    gap: 16px;
  }

  .empty {
    display: grid;
    justify-items: start;
    gap: 12px;
    max-width: 640px;
    padding: 24px;
  }

  @media (max-width: 860px) {
    .grid {
      grid-template-columns: 1fr;
    }
  }
</style>
