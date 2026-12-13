<script lang="ts">
  import { copyText } from "../lib/clipboard";
  import { Copy, X, TriangleAlert } from "@lucide/svelte";
  import { api } from "../lib/api";
  import { app } from "../lib/state.svelte";
  import type { BridgeStatus, Pairing } from "../lib/types";
  import { formatCode } from "../lib/format";

  let { bridge }: { bridge: BridgeStatus } = $props();

  let busy = $state(false);
  let error = $state<string | null>(null);
  let now = $state(Date.now());
  let code = $state("");
  let copied = $state<string | null>(null);

  $effect(() => {
    const timer = setInterval(() => (now = Date.now()), 1000);
    return () => clearInterval(timer);
  });

  const path = $derived(`/api/bridges/${encodeURIComponent(bridge.id)}`);
  const pairing = $derived(bridge.pairing && bridge.pairing.expires_at * 1000 > now ? bridge.pairing : null);
  const remaining = $derived(pairing ? Math.max(0, Math.round(pairing.expires_at - now / 1000)) : 0);
  const clock = $derived(`${Math.floor(remaining / 60)}:${String(remaining % 60).padStart(2, "0")}`);
  const homeAdmins = $derived(bridge.matter.admins.filter((admin) => !admin.manager));
  const ready = $derived(!!bridge.container?.running && bridge.matter.commissioned);

  async function open() {
    busy = true;
    error = null;
    try {
      const window = await api.post<Pairing>(`${path}/pairing_window`);
      app.update({ ...bridge, pairing: window });
    } catch (failure) {
      error = (failure as Error).message;
    } finally {
      busy = false;
    }
  }

  async function close() {
    busy = true;
    try {
      await api.delete(`${path}/pairing_window`);
      app.update({ ...bridge, pairing: null });
    } catch (failure) {
      error = (failure as Error).message;
    } finally {
      busy = false;
    }
  }

  async function commission(event: SubmitEvent) {
    event.preventDefault();
    busy = true;
    error = null;
    try {
      app.update(await api.post<BridgeStatus>(`${path}/commission`, { code }));
      code = "";
    } catch (failure) {
      error = (failure as Error).message;
    } finally {
      busy = false;
    }
  }

  async function copy(text: string, what = "code") {
    copied = (await copyText(text)) ? what : "failed";
    setTimeout(() => (copied = null), 1500);
  }
</script>

<div class="layout">
  <section class="card pairing" class:open={!!pairing}>
    {#if pairing}
      <div class="qr" aria-label="Pairing QR code">{@html pairing.qr_svg}</div>
      <div class="details">
        <p class="label">Manual pairing code</p>
        <p class="code mono">{formatCode(pairing.manual_code)}</p>
        <div class="row">
          <button class="small" onclick={() => copy(pairing.manual_code)}><Copy size={16} strokeWidth={1.5} />{copied === "code" ? "Copied" : copied === "failed" ? "Select and copy it" : "Copy code"}</button>
          {#if app.admin}
            <button class="small quiet" disabled={busy} onclick={close}><X size={16} strokeWidth={1.5} />Close window</button>
          {/if}
        </div>
        <p class="countdown"><span class="mono num">{clock}</span> <span class="secondary">left in this window</span></p>
        <ol class="steps secondary">
          <li>In the Home app, choose Add accessory, or the equivalent in Google Home or Alexa</li>
          <li>Scan the QR code, or choose to enter a code and type the one above</li>
          <li>If it warns the accessory isn't certified, choose Add anyway</li>
        </ol>
      </div>
    {:else}
      <div class="closed">
        <h2>Pair with a home controller</h2>
        <p class="secondary">
          Opening a pairing window lets Apple Home, Google Home or Alexa add this bridge alongside the manager. The window stays open for 15 minutes
        </p>
        {#if !bridge.container?.running}
          <p class="hint">Start the bridge first</p>
        {:else if !bridge.matter.commissioned}
          <p class="hint">The manager pairs with the bridge first, which takes a few seconds after it starts</p>
        {/if}
        {#if app.admin}
          <button class="primary" disabled={busy || !ready} onclick={open}>Open a pairing window</button>
        {/if}
      </div>
    {/if}
  </section>

  <aside class="side">
    <section class="card panel">
      <h2>Paired with</h2>
      {#if bridge.matter.admins.length}
        <ul class="admins">
          {#each bridge.matter.admins as admin (admin.fabric_index)}
            <li>
              <span>{admin.controller ?? (admin.label || "Unknown controller")}</span>
              <span class="meta">fabric {admin.fabric_index}{admin.vendor_id ? ` · vendor 0x${admin.vendor_id.toString(16).padStart(4, "0")}` : ""}</span>
            </li>
          {/each}
        </ul>
        {#if homeAdmins.length === 0}<p class="hint">No home controller yet</p>{/if}
      {:else}
        <p class="secondary">Nothing yet</p>
      {/if}
    </section>

    {#if app.admin && bridge.container?.running && (!bridge.matter.commissioned || bridge.matter.error)}
      <section class="card panel">
        <h2>Add the manager with a code</h2>
        <p class="secondary">
          If the bridge was paired with a home controller before the manager could pair with it, open a pairing window for it in
          that app and enter the code here
        </p>
        <form class="inline" onsubmit={commission}>
          <input class="mono" placeholder="0000-000-0000" bind:value={code} inputmode="numeric" aria-label="Pairing code" required />
          <button disabled={busy}>Pair</button>
        </form>
      </section>
    {/if}
  </aside>
</div>

{#if error}
  <div class="notice error top"><TriangleAlert size={16} strokeWidth={1.5} />{error}</div>
{/if}

<style>
  .layout {
    display: grid;
    grid-template-columns: minmax(0, 1fr) 320px;
    gap: 16px;
    align-items: start;
  }

  .pairing {
    padding: 24px;
  }

  .pairing.open {
    display: grid;
    grid-template-columns: 240px minmax(0, 1fr);
    gap: 32px;
    align-items: center;
  }

  /* the QR code sits on paper, the one bright thing on the screen */
  .qr {
    padding: 8px;
    border-radius: 12px;
    background: #fbfaf7;
    box-shadow:
      0 1px 0 rgb(255 255 255 / 40%) inset,
      0 12px 28px rgb(0 0 0 / 30%);
    line-height: 0;
  }

  .qr :global(svg) {
    width: 100%;
    height: auto;
  }

  .details {
    display: grid;
    gap: 12px;
  }

  .label {
    font-size: 12px;
    line-height: 16px;
    color: var(--muted);
  }

  .code {
    font-size: 36px;
    line-height: 1.1;
    font-weight: 500;
    letter-spacing: 0.02em;
    color: var(--accent-ink);
  }

  .row {
    display: flex;
    gap: 8px;
  }

  .countdown .mono {
    font-size: 16px;
  }

  .steps {
    margin: 4px 0 0;
    padding-left: 20px;
    display: grid;
    gap: 4px;
    font-size: 13px;
  }

  .closed {
    display: grid;
    justify-items: start;
    gap: 12px;
    max-width: 520px;
  }

  .side {
    display: grid;
    gap: 16px;
  }

  .panel {
    display: grid;
    gap: 12px;
    padding: 20px;
  }

  .admins {
    list-style: none;
    margin: 0;
    padding: 0;
    display: grid;
    gap: 8px;
  }

  .admins li {
    display: grid;
    gap: 2px;
  }

  .inline {
    display: flex;
    gap: 8px;
  }

  .top {
    margin-top: 16px;
  }

  @media (max-width: 1100px) {
    .layout,
    .pairing.open {
      grid-template-columns: 1fr;
    }

    .qr {
      max-width: 240px;
    }
  }
</style>
