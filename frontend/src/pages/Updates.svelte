<script lang="ts">
  import { Copy, Download, RefreshCw, TriangleAlert } from "@lucide/svelte";
  import { api } from "../lib/api";
  import { copyText } from "../lib/clipboard";
  import { app } from "../lib/state.svelte";
  import { bridgePath } from "../lib/router.svelte";
  import { duration } from "../lib/format";
  import type { BridgeStatus, UpdatesState } from "../lib/types";
  import UpdateMeter from "../components/UpdateMeter.svelte";

  const PRESETS = [
    { line: "0 3 * * *", name: "Every day at 3 am" },
    { line: "0 3 * * 0", name: "Every Sunday at 3 am" },
    { line: "0 3 1 * *", name: "The first of every month at 3 am" },
  ];

  const updates = $derived(app.updates);
  const bridges = $derived(app.bridgeList);
  const updatable = $derived(app.updatable);

  let error = $state<string | null>(null);
  let checking = $state(false);
  let copied = $state<"copied" | "failed" | null>(null);

  const manager = $derived(updates?.manager);
  const script = $derived(manager?.commands.join("\n") ?? "");

  async function copyCommands() {
    copied = (await copyText(script)) ? "copied" : "failed";
    setTimeout(() => (copied = null), 1500);
  }

  // the schedule form, filled from the saved schedule
  let enabled = $state(false);
  let includeManager = $state(false);
  let line = $state(PRESETS[0].line);
  let saving = $state(false);
  let saved = $state(false);
  let scheduleError = $state<string | null>(null);
  let loadedFrom = $state<string | null | undefined>(undefined);
  let loadedManager = $state<boolean | undefined>(undefined);

  $effect(() => {
    const current = updates?.auto_update ?? null;
    if (updates && current !== loadedFrom) {
      loadedFrom = current;
      enabled = current !== null;
      line = current ?? PRESETS[0].line;
    }
    if (updates && updates.auto_update_manager !== loadedManager) {
      loadedManager = updates.auto_update_manager;
      includeManager = updates.auto_update_manager;
    }
  });

  const preset = $derived(PRESETS.find((entry) => entry.line === line.trim().replace(/\s+/g, " "))?.line ?? "custom");
  const changed = $derived(
    (enabled ? line.trim().replace(/\s+/g, " ") !== (updates?.auto_update ?? "") : updates?.auto_update != null) ||
      (enabled && includeManager !== (updates?.auto_update_manager ?? false)),
  );
  // the manager stops answering while its container is recreated
  const restarting = $derived(!!manager?.progress && !app.connected);

  async function check() {
    checking = true;
    error = null;
    try {
      const statuses = await api.post<BridgeStatus[]>("/api/updates/check");
      statuses.forEach((bridge) => app.update(bridge));
    } catch (failure) {
      error = (failure as Error).message;
    } finally {
      checking = false;
    }
  }

  async function updateAll() {
    error = null;
    try {
      app.updates = await api.post<UpdatesState>("/api/updates/apply");
    } catch (failure) {
      error = (failure as Error).message;
    }
  }

  async function updateManager() {
    error = null;
    try {
      app.updates = await api.post<UpdatesState>("/api/updates/manager");
    } catch (failure) {
      error = (failure as Error).message;
    }
  }

  async function updateOne(bridge: BridgeStatus) {
    error = null;
    try {
      app.update(await api.post<BridgeStatus>(`/api/bridges/${encodeURIComponent(bridge.id)}/update`));
    } catch (failure) {
      error = (failure as Error).message;
    }
  }

  async function save(event: SubmitEvent) {
    event.preventDefault();
    saving = true;
    scheduleError = null;
    try {
      app.updates = await api.put<UpdatesState>("/api/updates", { auto_update: enabled ? line : null, manager: includeManager });
      saved = true;
      setTimeout(() => (saved = false), 2000);
    } catch (failure) {
      scheduleError = (failure as Error).message;
    } finally {
      saving = false;
    }
  }

  function ago(seconds: number): string {
    return `${duration(Date.now() - seconds * 1000)} ago`;
  }

  // a time in the manager's time zone, which cron lines are read in
  function when(seconds: number | null | undefined): string {
    if (!seconds) return "–";
    const options: Intl.DateTimeFormatOptions = { weekday: "long", day: "numeric", month: "long", hour: "numeric", minute: "2-digit" };
    try {
      return new Date(seconds * 1000).toLocaleString(undefined, { ...options, timeZone: updates?.time_zone });
    } catch {
      return new Date(seconds * 1000).toLocaleString(undefined, options);
    }
  }

  function digest(value: string | undefined): string {
    return value ? value.replace(/^sha256:/, "").slice(0, 12) : "–";
  }
</script>

{#snippet byHand()}
  <p class="secondary">
    {#if manager?.can_update}
      This also downloads the newest compose file. Run it on the server.
    {:else}
      The manager can only update itself when docker compose started it. Run this on the server{manager?.directory
        ? ""
        : ", in the folder it was installed in"}.
    {/if}
    It keeps the settings in .env and restarts the manager. Bridges keep running while it restarts
  </p>
  <pre class="mono">{script}</pre>
  <div>
    <button class="small" onclick={copyCommands}>
      <Copy size={16} strokeWidth={1.5} />{copied === "copied" ? "Copied" : copied === "failed" ? "Select and copy it" : "Copy commands"}
    </button>
  </div>
{/snippet}

<header class="head">
  <div>
    <h1>Updates</h1>
    <p class="secondary summary">
      The manager and its bridges are checked for newer images, and bridges for new commits, every {updates ? Math.round(updates.check_interval / 60) : 6} hours.
      {#if updates?.checking || checking}Checking now{:else if updates?.last_check}Last checked {ago(updates.last_check)}{:else}Not checked since the manager started{/if}
    </p>
  </div>
  <div class="actions">
    <button disabled={checking || updates?.checking} onclick={check}><RefreshCw size={16} strokeWidth={1.5} />Check now</button>
    {#if app.admin}
      <button class="primary" disabled={!updatable.length || updates?.updating} onclick={updateAll}>
        <Download size={16} strokeWidth={1.5} />{updates?.updating ? "Updating" : `Update all${updatable.length ? ` (${updatable.length})` : ""}`}
      </button>
    {/if}
  </div>
</header>

{#if error}<div class="notice error gap"><TriangleAlert size={16} strokeWidth={1.5} />{error}</div>{/if}

<div class="layout">
  <section class="card list">
    {#if manager}
      <div class="row">
        <div class="who">
          <span>Matter manager</span>
          <span class="meta mono">{manager.image ?? "not in a container"} · {manager.version}</span>
        </div>
        <div class="what">
          {#if restarting}
            <span class="secondary">Restarting, this page reloads when the manager is back</span>
          {:else if manager.progress}
            <UpdateMeter progress={manager.progress} />
          {:else if manager.update?.available}
            <span class="available"><span class="dot" aria-hidden="true"></span>{manager.update.reasons.join(", ")}</span>
            {#if manager.update.latest_digest && manager.update.current_digest !== manager.update.latest_digest}
              <span class="meta mono">{digest(manager.update.current_digest ?? undefined)} → {digest(manager.update.latest_digest)}</span>
            {/if}
          {:else if manager.update?.error}
            <span class="problem">{manager.update.error}</span>
          {:else if manager.update}
            <span class="secondary">Up to date</span>
            <span class="meta mono">{digest(manager.update.current_digest ?? undefined)}</span>
          {:else}
            <span class="muted">Not checked yet</span>
          {/if}
        </div>
        <div class="act">
          {#if app.admin && manager.can_update && manager.update?.available && !manager.progress}
            <button class="small" onclick={updateManager}><Download size={16} strokeWidth={1.5} />Update</button>
          {/if}
        </div>
        {#if manager.error && !manager.progress}
          <div class="instructions">
            <div class="notice error">
              <TriangleAlert size={16} strokeWidth={1.5} />
              <div>
                <p>The manager wasn't updated</p>
                <pre class="plain mono">{manager.error}</pre>
              </div>
            </div>
          </div>
        {/if}
        {#if manager.update?.available && !manager.progress}
          {#if manager.can_update && !manager.error}
            <details class="instructions">
              <summary class="secondary">Update on the server instead</summary>
              {@render byHand()}
            </details>
          {:else}
            <div class="instructions">{@render byHand()}</div>
          {/if}
        {/if}
      </div>
    {/if}
    {#if bridges.length === 0}
      <p class="secondary empty">No bridges installed yet</p>
    {/if}
    {#each bridges as bridge (bridge.id)}
      <div class="row">
        <div class="who">
          <a href={bridgePath(bridge.id)}>{bridge.title}</a>
          <span class="meta mono">{bridge.image ?? "no image"}</span>
        </div>
        <div class="what">
          {#if bridge.progress}
            <UpdateMeter progress={bridge.progress} />
          {:else if bridge.update?.available}
            <span class="available"><span class="dot" aria-hidden="true"></span>{bridge.update.reasons.join(", ")}</span>
            {#if bridge.update.latest_digest && bridge.update.current_digest !== bridge.update.latest_digest}
              <span class="meta mono">{digest(bridge.update.current_digest)} → {digest(bridge.update.latest_digest)}</span>
            {/if}
          {:else if bridge.update?.error}
            <span class="problem">{bridge.update.error}</span>
          {:else if bridge.update}
            <span class="secondary">Up to date</span>
            <span class="meta mono">{digest(bridge.update.current_digest)}</span>
          {:else}
            <span class="muted">Not checked yet</span>
          {/if}
        </div>
        <div class="act">
          {#if app.admin && bridge.update?.available && !bridge.progress}
            <button class="small" disabled={!!bridge.operation} onclick={() => updateOne(bridge)}>
              <Download size={16} strokeWidth={1.5} />Update
            </button>
          {/if}
        </div>
      </div>
    {/each}
  </section>

  <section class="card schedule">
    <h2>Automatic updates</h2>
    <p class="secondary">
      Bridges with an update are updated one at a time: their new image is downloaded, the container recreated and the
      image it replaced removed, so old images don't fill the disk
    </p>
    <form onsubmit={save}>
      <label class="toggle">
        <input type="checkbox" bind:checked={enabled} disabled={!app.admin} />
        <span>Update automatically</span>
      </label>
      {#if enabled}
        <label class="field">
          <span>When</span>
          <select
            value={preset}
            disabled={!app.admin}
            onchange={(event) => {
              const value = (event.currentTarget as HTMLSelectElement).value;
              if (value !== "custom") line = value;
            }}
          >
            {#each PRESETS as entry (entry.line)}
              <option value={entry.line}>{entry.name}</option>
            {/each}
            <option value="custom">Custom schedule</option>
          </select>
        </label>
        <label class="field">
          <span>Schedule</span>
          <input class="mono" bind:value={line} disabled={!app.admin} spellcheck="false" aria-describedby="cron-hint" />
        </label>
        <p class="hint" id="cron-hint">
          Cron fields: minute, hour, day of the month, month and day of the week, in {updates?.time_zone ?? "the manager's time zone"}
        </p>
        <label class="toggle">
          <input type="checkbox" bind:checked={includeManager} disabled={!app.admin || !manager?.can_update} />
          <span>Update the manager too</span>
        </label>
        <p class="hint">
          {#if manager && !manager.can_update}
            The manager can only update itself when docker compose started it
          {:else}
            After the bridges. The manager restarts, which takes a few seconds, and bridges keep running
          {/if}
        </p>
      {/if}
      {#if updates?.auto_update && !changed}
        <p class="next">Next update <span class="num">{when(updates.next_update)}</span></p>
      {/if}
      {#if scheduleError}<div class="notice error">{scheduleError}</div>{/if}
      {#if app.admin}
        <div class="save">
          <button class="primary" disabled={saving || !changed}>Save</button>
          {#if saved}<span class="meta">Saved</span>{/if}
        </div>
      {:else}
        <p class="hint">Only admins can change the schedule</p>
      {/if}
    </form>
  </section>
</div>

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

  .actions {
    display: flex;
    gap: 8px;
  }

  .gap {
    margin-bottom: 16px;
  }

  .layout {
    display: grid;
    grid-template-columns: minmax(0, 1fr) 360px;
    gap: 16px;
    align-items: start;
  }

  .list {
    display: grid;
  }

  .empty {
    padding: 20px;
  }

  .row {
    display: grid;
    grid-template-columns: minmax(0, 220px) minmax(0, 1fr) auto;
    align-items: center;
    gap: 16px;
    min-height: 64px;
    padding: 12px 20px;
  }

  .row + .row {
    border-top: 1px solid var(--line);
  }

  .who,
  .what {
    display: grid;
    gap: 4px;
    min-width: 0;
  }

  .who a {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  .who a:hover {
    color: var(--accent-ink);
  }

  .meta.mono {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  .available {
    display: flex;
    align-items: center;
    gap: 8px;
  }

  .dot {
    flex: none;
    width: 6px;
    height: 6px;
    border-radius: 50%;
    background: var(--accent);
  }

  .instructions {
    grid-column: 1 / -1;
    display: grid;
    gap: 12px;
    padding-bottom: 8px;
  }

  .instructions p {
    font-size: 13px;
    max-width: 640px;
  }

  pre {
    margin: 0;
    padding: 12px;
    border-radius: 10px;
    background: var(--bg-deep);
    border: 1px solid var(--line);
    font-size: 12px;
    line-height: 18px;
    white-space: pre-wrap;
    word-break: break-all;
  }

  details.instructions summary {
    font-size: 13px;
    cursor: pointer;
  }

  details.instructions[open] summary {
    margin-bottom: 12px;
  }

  details.instructions[open] {
    gap: 12px;
  }

  pre.plain {
    margin-top: 8px;
    padding: 0;
    border: 0;
    background: transparent;
  }

  .problem {
    color: var(--negative);
    font-size: 13px;
  }

  .schedule {
    display: grid;
    gap: 12px;
    padding: 20px;
  }

  form {
    display: grid;
    gap: 12px;
  }

  .toggle {
    display: flex;
    align-items: center;
    gap: 10px;
  }

  .next {
    font-size: 13px;
    color: var(--text-2);
  }

  .save {
    display: flex;
    align-items: center;
    gap: 12px;
  }

  @media (max-width: 1100px) {
    .layout {
      grid-template-columns: 1fr;
    }
  }

  @media (max-width: 860px) {
    .head {
      flex-direction: column;
      align-items: flex-start;
    }

    .row {
      grid-template-columns: minmax(0, 1fr) auto;
    }

    .what {
      grid-column: 1 / -1;
      grid-row: 2;
    }
  }
</style>
