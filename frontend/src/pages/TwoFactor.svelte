<script lang="ts">
  import { onMount } from "svelte";
  import { Copy } from "@lucide/svelte";
  import { api } from "../lib/api";
  import { app } from "../lib/state.svelte";
  import { copyText } from "../lib/clipboard";
  import Lamp from "../components/Lamp.svelte";

  interface Status {
    enabled: boolean;
    recovery_codes: number;
  }

  interface Setup {
    secret: string;
    uri: string;
    qr_svg: string;
  }

  let status = $state<Status | null>(null);
  let setup = $state<Setup | null>(null);
  // shown once, straight after turning it on
  let recovery = $state<string[] | null>(null);
  let code = $state("");
  let busy = $state(false);
  let error = $state<string | null>(null);
  let copied = $state<string | null>(null);

  onMount(load);

  async function load() {
    try {
      status = await api.get<Status>("/api/two_factor");
    } catch (failure) {
      error = (failure as Error).message;
    }
  }

  async function run(action: () => Promise<void>) {
    busy = true;
    error = null;
    try {
      await action();
    } catch (failure) {
      error = (failure as Error).message;
    } finally {
      busy = false;
    }
  }

  const begin = () =>
    run(async () => {
      setup = await api.post<Setup>("/api/two_factor/setup");
      code = "";
    });

  function confirm(event: SubmitEvent) {
    event.preventDefault();
    run(async () => {
      const result = await api.post<{ recovery_codes: string[] }>("/api/two_factor/enable", { code });
      recovery = result.recovery_codes;
      setup = null;
      code = "";
      status = { enabled: true, recovery_codes: recovery.length };
      if (app.user) app.user.two_factor = true;
    });
  }

  function turnOff(event: SubmitEvent) {
    event.preventDefault();
    run(async () => {
      status = await api.post<Status>("/api/two_factor/disable", { code });
      recovery = null;
      code = "";
      if (app.user) app.user.two_factor = false;
    });
  }

  async function copy(text: string, what: string) {
    copied = (await copyText(text)) ? what : "failed";
    setTimeout(() => (copied = null), 1500);
  }

  // the secret in groups of four, as authenticator apps show it
  const grouped = (secret: string) => secret.replace(/(.{4})/g, "$1 ").trim();
</script>

<header class="head">
  <h1>Two-factor sign in</h1>
  <p class="secondary">
    After your password or sign in provider, the manager asks for a six digit code from an authenticator app on your phone. A
    password alone no longer signs in as you
  </p>
</header>

{#if error}<div class="notice error gap">{error}</div>{/if}

<div class="layout">
  <section class="card panel">
    {#if !status}
      <p class="meta">Loading</p>
    {:else if recovery}
      <div class="state">
        <Lamp state="on" label="On" />
        <h2>On for {app.user?.name}</h2>
      </div>
      <p class="secondary">
        Keep these recovery codes somewhere other than your phone. Each one signs in once in place of a code, and they aren't shown
        again
      </p>
      <ul class="codes mono">
        {#each recovery as entry (entry)}
          <li>{entry}</li>
        {/each}
      </ul>
      <div class="row">
        <button class="small" onclick={() => copy(recovery?.join("\n") ?? "", "codes")}>
          <Copy size={16} strokeWidth={1.5} />{copied === "codes" ? "Copied" : copied === "failed" ? "Select and copy them" : "Copy codes"}
        </button>
        <button class="small quiet" onclick={() => (recovery = null)}>I've saved them</button>
      </div>
    {:else if status.enabled}
      <div class="state">
        <Lamp state="on" label="On" />
        <h2>On for {app.user?.name}</h2>
      </div>
      <p class="secondary">
        <span class="mono num">{status.recovery_codes}</span> of 8 recovery codes left. To get new ones, turn it off and set it up again
      </p>
      <form class="confirm" onsubmit={turnOff}>
        <label class="field">
          <span>Code from your app, or a recovery code</span>
          <input class="mono code" bind:value={code} autocomplete="one-time-code" autocapitalize="none" spellcheck="false" required />
        </label>
        <button class="danger" disabled={busy}>Turn off</button>
      </form>
    {:else if setup}
      <div class="scan">
        <div class="qr" aria-label="Authenticator QR code">{@html setup.qr_svg}</div>
        <div class="details">
          <ol class="steps secondary">
            <li>Open an authenticator app, like Google Authenticator, 1Password or Authy</li>
            <li>Add an account and scan the code, or type the key below</li>
            <li>Enter the six digits the app shows</li>
          </ol>
          <div>
            <p class="label">Setup key</p>
            <p class="secret mono">{grouped(setup.secret)}</p>
          </div>
          <div>
            <button class="small" onclick={() => copy(setup?.secret ?? "", "key")}>
              <Copy size={16} strokeWidth={1.5} />{copied === "key" ? "Copied" : copied === "failed" ? "Select and copy it" : "Copy key"}
            </button>
          </div>
        </div>
      </div>
      <form class="confirm" onsubmit={confirm}>
        <label class="field">
          <span>Code from your app</span>
          <input class="mono code" bind:value={code} inputmode="numeric" autocomplete="one-time-code" maxlength="7" placeholder="000000" required />
        </label>
        <button class="primary" disabled={busy}>Turn on</button>
        <button type="button" class="quiet" disabled={busy} onclick={() => (setup = null)}>Cancel</button>
      </form>
    {:else}
      <div class="state">
        <Lamp state="off" label="Off" />
        <h2>Off for {app.user?.name}</h2>
      </div>
      <p class="secondary">You need an authenticator app on your phone. Setting it up takes a minute, and nothing changes until you confirm a code</p>
      <div><button class="primary" disabled={busy} onclick={begin}>Set up</button></div>
    {/if}
  </section>

  <aside class="card panel">
    <h2>If you lose your phone</h2>
    <ul class="notes secondary">
      <li>A recovery code signs in once in place of a code</li>
      <li>An admin can turn it off for you under People</li>
      <li>
        The only admin runs this on the server
        <pre class="mono">docker exec matter-manager matter-manager --reset-two-factor={app.user?.uid ?? "you"}</pre>
      </li>
    </ul>
    <p class="hint">Tokens for MCP clients and scripts aren't asked for a code, so keep them as safe as your password</p>
  </aside>
</div>

<style>
  .head {
    display: grid;
    gap: 8px;
    max-width: 720px;
    margin-bottom: 24px;
  }

  .gap {
    margin-bottom: 16px;
  }

  .layout {
    display: grid;
    grid-template-columns: minmax(0, 2fr) minmax(280px, 1fr);
    gap: 16px;
    align-items: start;
  }

  .panel {
    display: grid;
    gap: 16px;
    padding: 20px;
  }

  .state {
    display: flex;
    align-items: center;
    gap: 10px;
  }

  .scan {
    display: grid;
    grid-template-columns: 200px minmax(0, 1fr);
    gap: 24px;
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
    gap: 16px;
  }

  .steps {
    margin: 0;
    padding-left: 20px;
    display: grid;
    gap: 4px;
  }

  .label {
    font-size: 12px;
    line-height: 16px;
    color: var(--muted);
  }

  .secret {
    font-size: 16px;
    line-height: 24px;
    overflow-wrap: anywhere;
  }

  .confirm {
    display: flex;
    align-items: end;
    gap: 8px;
    padding-top: 16px;
    border-top: 1px solid var(--line);
  }

  .confirm .field {
    flex: 1;
    max-width: 280px;
  }

  .code {
    font-size: 16px;
    letter-spacing: 0.08em;
  }

  .codes {
    list-style: none;
    margin: 0;
    padding: 16px 20px;
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 8px 24px;
    border-radius: 10px;
    border: 1px solid var(--line);
    background: var(--bg-deep);
    font-size: 16px;
    line-height: 24px;
  }

  .row {
    display: flex;
    gap: 8px;
  }

  .notes {
    margin: 0;
    padding-left: 20px;
    display: grid;
    gap: 8px;
  }

  pre {
    margin: 8px 0 0;
    padding: 12px;
    border-radius: 10px;
    background: var(--bg-deep);
    border: 1px solid var(--line);
    font-size: 12px;
    line-height: 18px;
    white-space: pre-wrap;
    overflow-wrap: anywhere;
  }

  @media (max-width: 860px) {
    .layout,
    .scan {
      grid-template-columns: 1fr;
    }

    .qr {
      max-width: 240px;
    }

    .confirm {
      flex-wrap: wrap;
    }
  }
</style>
