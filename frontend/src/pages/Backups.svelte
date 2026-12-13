<script lang="ts">
  import { Archive, Download, History, Trash2, TriangleAlert, Upload } from "@lucide/svelte";
  import { api } from "../lib/api";
  import { app } from "../lib/state.svelte";
  import type { Backup, BackupsState } from "../lib/types";

  const PRESETS = [
    { line: "0 2 * * *", name: "Every day at 2 am" },
    { line: "0 2 * * 0", name: "Every Sunday at 2 am" },
    { line: "0 */6 * * *", name: "Every 6 hours" },
  ];

  const KINDS: Record<Backup["kind"], string> = {
    manual: "Made by hand",
    automatic: "Automatic",
    uploaded: "Uploaded",
    "before-restore": "Before a restore",
  };

  const backups = $derived(app.backups);
  const list = $derived(backups?.backups ?? []);

  let error = $state<string | null>(null);
  let creating = $state(false);
  let uploading = $state(false);
  // set once a restore is under way, the manager restarts to finish it
  let restarting = $state<string | null>(null);
  let fileInput = $state<HTMLInputElement | null>(null);

  // the schedule form, filled from the saved settings
  let enabled = $state(false);
  let line = $state(PRESETS[0].line);
  let keep = $state(5);
  let saving = $state(false);
  let saved = $state(false);
  let scheduleError = $state<string | null>(null);
  let loadedFrom = $state<string | undefined>(undefined);

  $effect(() => {
    if (!backups) return;
    const key = `${backups.schedule}|${backups.keep}`;
    if (key !== loadedFrom) {
      loadedFrom = key;
      enabled = backups.schedule !== null;
      line = backups.schedule ?? PRESETS[0].line;
      keep = backups.keep;
    }
  });

  const tidy = (text: string) => text.trim().replace(/\s+/g, " ");
  const preset = $derived(PRESETS.find((entry) => entry.line === tidy(line))?.line ?? "custom");
  const changed = $derived(
    backups !== null &&
      (enabled ? tidy(line) !== (backups.schedule ?? "") || keep !== backups.keep : backups.schedule !== null),
  );
  const busy = $derived(creating || uploading || !!backups?.creating || !!backups?.restoring || restarting !== null);

  async function create() {
    creating = true;
    error = null;
    try {
      await api.post<Backup>("/api/backups");
      app.backups = await api.get<BackupsState>("/api/backups");
    } catch (failure) {
      error = (failure as Error).message;
    } finally {
      creating = false;
    }
  }

  async function remove(backup: Backup) {
    if (!confirm(`Delete the backup from ${when(backup.created_at)}?`)) return;
    error = null;
    try {
      await api.delete(`/api/backups/${encodeURIComponent(backup.name)}`);
      app.backups = await api.get<BackupsState>("/api/backups");
    } catch (failure) {
      error = (failure as Error).message;
    }
  }

  const WARNING =
    "People, settings and every bridge are replaced with the backup's, and bridges that aren't in it are removed. " +
    "The current state is backed up first, and the manager restarts to finish.";

  async function restore(backup: Backup) {
    if (!confirm(`Restore the backup from ${when(backup.created_at)}?\n\n${WARNING}`)) return;
    error = null;
    try {
      const before = await health();
      await api.post(`/api/backups/${encodeURIComponent(backup.name)}/restore`);
      await waitForRestart(before, when(backup.created_at));
    } catch (failure) {
      error = (failure as Error).message;
    }
  }

  async function restoreFile(event: Event) {
    const input = event.currentTarget as HTMLInputElement;
    const file = input.files?.[0];
    input.value = "";
    if (!file) return;
    if (!confirm(`Restore ${file.name}?\n\n${WARNING}`)) return;
    uploading = true;
    error = null;
    try {
      const before = await health();
      await api.upload("/api/backups/restore", file);
      await waitForRestart(before, file.name);
    } catch (failure) {
      error = (failure as Error).message;
    } finally {
      uploading = false;
    }
  }

  async function health(): Promise<number | null> {
    try {
      const response = await fetch("/api/health", { cache: "no-store" });
      return response.ok ? ((await response.json()).started_at as number) : null;
    } catch {
      return null;
    }
  }

  // the manager has restarted once its start time changes, then the page reloads
  // with the restored people and bridges
  async function waitForRestart(before: number | null, what: string) {
    restarting = what;
    const deadline = Date.now() + 3 * 60 * 1000;
    while (Date.now() < deadline) {
      await new Promise((resolve) => setTimeout(resolve, 1500));
      const started = await health();
      if (started !== null && started !== before) break;
    }
    location.hash = "#/";
    location.reload();
  }

  async function save(event: SubmitEvent) {
    event.preventDefault();
    saving = true;
    scheduleError = null;
    try {
      app.backups = await api.put<BackupsState>("/api/backups", { schedule: enabled ? line : null, keep });
      saved = true;
      setTimeout(() => (saved = false), 2000);
    } catch (failure) {
      scheduleError = (failure as Error).message;
    } finally {
      saving = false;
    }
  }

  // a time in the manager's time zone, which schedules are read in
  function when(seconds: number | null | undefined, weekday = false): string {
    if (!seconds) return "–";
    const options: Intl.DateTimeFormatOptions = {
      ...(weekday ? { weekday: "long" } : {}),
      day: "numeric",
      month: "long",
      year: weekday ? undefined : "numeric",
      hour: "numeric",
      minute: "2-digit",
    };
    try {
      return new Date(seconds * 1000).toLocaleString(undefined, { ...options, timeZone: backups?.time_zone });
    } catch {
      return new Date(seconds * 1000).toLocaleString(undefined, options);
    }
  }

  function size(bytes: number): string {
    if (bytes < 1024 * 1024) return `${Math.max(1, Math.round(bytes / 1024))} KB`;
    if (bytes < 1024 * 1024 * 1024) return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
    return `${(bytes / 1024 / 1024 / 1024).toFixed(2)} GB`;
  }
</script>

<header class="head">
  <div>
    <h1>Backups</h1>
    <p class="secondary summary">
      A backup holds people, settings and every bridge with its configuration and pairings. Restored on any server,
      nothing needs pairing again.
    </p>
  </div>
  {#if app.admin}
    <div class="actions">
      <input bind:this={fileInput} type="file" accept=".zip,.tar.gz,.tgz,application/zip,application/gzip" hidden onchange={restoreFile} />
      <button disabled={busy} onclick={() => fileInput?.click()}>
        <Upload size={16} strokeWidth={1.5} />{uploading ? "Uploading" : "Restore from file"}
      </button>
      <button class="primary" disabled={busy} onclick={create}>
        <Archive size={16} strokeWidth={1.5} />{creating || backups?.creating ? "Backing up" : "Back up now"}
      </button>
    </div>
  {/if}
</header>

{#if restarting}
  <div class="notice gap restarting" role="status">
    <History size={16} strokeWidth={1.5} />
    <span>Restoring {restarting}. The manager is restarting to finish, this page reloads when it's back.</span>
  </div>
{/if}
{#if error}<div class="notice error gap"><TriangleAlert size={16} strokeWidth={1.5} />{error}</div>{/if}
{#if backups?.last_error}<div class="notice error gap"><TriangleAlert size={16} strokeWidth={1.5} />{backups.last_error}</div>{/if}
{#if app.admin && backups && !backups.includes_settings}
  <div class="notice gap">
    <TriangleAlert size={16} strokeWidth={1.5} />
    <span>
      Backups don't include the manager's own settings in <span class="mono">.env</span>, like sign in provider secrets.
      Run <span class="mono">install.sh</span> again to update the compose file so they do.
    </span>
  </div>
{/if}

<div class="layout">
  <section class="card list">
    {#if list.length === 0}
      <p class="secondary empty">No backups yet</p>
    {/if}
    {#each list as backup (backup.name)}
      <div class="row">
        <div class="when">
          <span class="num">{when(backup.created_at)}</span>
          <span class="meta">{KINDS[backup.kind]}</span>
        </div>
        <span class="meta mono size">{size(backup.size)}</span>
        <div class="act">
          {#if app.admin}
            <a class="button small" href={`/api/backups/${encodeURIComponent(backup.name)}/download`} download={backup.name}>
              <Download size={16} strokeWidth={1.5} />Download
            </a>
            <button class="small" disabled={busy} onclick={() => restore(backup)}>
              <History size={16} strokeWidth={1.5} />Restore
            </button>
            <button class="quiet icon" disabled={busy} title="Delete" aria-label={`Delete the backup from ${when(backup.created_at)}`} onclick={() => remove(backup)}>
              <Trash2 size={16} strokeWidth={1.5} />
            </button>
          {/if}
        </div>
      </div>
    {/each}
  </section>

  <section class="card schedule">
    <h2>Automatic backups</h2>
    <p class="secondary">Bridges keep running while a backup is made</p>
    <form onsubmit={save}>
      <label class="toggle">
        <input type="checkbox" bind:checked={enabled} disabled={!app.admin} />
        <span>Back up automatically</span>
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
          <input class="mono" bind:value={line} disabled={!app.admin} spellcheck="false" aria-describedby="backup-cron-hint" />
        </label>
        <p class="hint" id="backup-cron-hint">
          Cron fields: minute, hour, day of the month, month and day of the week, in {backups?.time_zone ?? "the manager's time zone"}
        </p>
        <label class="field">
          <span>Backups to keep</span>
          <input class="num keep" type="number" min="1" max="100" bind:value={keep} disabled={!app.admin} aria-describedby="keep-hint" />
        </label>
        <p class="hint" id="keep-hint">
          The oldest automatic backup is removed when there are more. Backups made by hand, uploaded or made before a
          restore stay until they're deleted
        </p>
      {/if}
      {#if backups?.schedule && !changed}
        <p class="next">Next backup <span class="num">{when(backups.next_backup, true)}</span></p>
      {/if}
      {#if scheduleError}<div class="notice error">{scheduleError}</div>{/if}
      {#if app.admin}
        <div class="save">
          <button class="primary" disabled={saving || !changed}>Save</button>
          {#if saved}<span class="meta">Saved</span>{/if}
        </div>
      {:else}
        <p class="hint">Only admins can make, download and restore backups</p>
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
    max-width: 640px;
    margin-top: 8px;
  }

  .actions {
    display: flex;
    gap: 8px;
  }

  .gap {
    margin-bottom: 16px;
  }

  .restarting {
    color: var(--text);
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
    grid-template-columns: minmax(0, 1fr) 72px auto;
    align-items: center;
    gap: 16px;
    min-height: 64px;
    padding: 12px 20px;
  }

  .row + .row {
    border-top: 1px solid var(--line);
  }

  .when {
    display: grid;
    gap: 4px;
    min-width: 0;
  }

  .size {
    text-align: right;
  }

  .act {
    display: flex;
    align-items: center;
    gap: 8px;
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

  .keep {
    width: 96px;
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

    .act {
      grid-column: 1 / -1;
    }
  }
</style>
