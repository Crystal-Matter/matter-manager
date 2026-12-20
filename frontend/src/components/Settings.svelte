<script lang="ts">
  import { TriangleAlert, Check } from "@lucide/svelte";
  import { api, ApiError } from "../lib/api";
  import { app } from "../lib/state.svelte";
  import type { BridgeStatus, ConfigDocument } from "../lib/types";
  import SchemaField from "./SchemaField.svelte";

  let { bridge }: { bridge: BridgeStatus } = $props();

  let doc = $state<ConfigDocument | null>(null);
  let values = $state<unknown>(null);
  let yaml = $state("");
  let env = $state<Record<string, string>>({});
  let view = $state<"form" | "yaml">("form");
  let saving = $state(false);
  let problems = $state<string[]>([]);
  let error = $state<string | null>(null);
  let saved = $state(false);
  let port = $state(0);

  const path = $derived(`/api/bridges/${encodeURIComponent(bridge.id)}`);
  const disabled = $derived(!app.admin || saving);

  async function load() {
    const document = await api.get<ConfigDocument>(`${path}/config`);
    doc = document;
    values = structuredClone(document.values ?? {});
    yaml = document.yaml ?? "";
    env = { ...document.env };
    if (!document.schema) view = "yaml";
  }

  $effect(() => {
    void bridge.id;
    port = bridge.port;
    load().catch((failure) => (error = failure.message));
  });

  async function save(restart: boolean) {
    saving = true;
    problems = [];
    error = null;
    saved = false;
    try {
      const change: Record<string, unknown> = { env };
      if (doc?.file) {
        if (view === "yaml") change.yaml = yaml;
        else change.values = values;
      }
      const document = await api.put<ConfigDocument>(`${path}/config${restart ? "?restart=true" : ""}`, change);
      doc = document;
      values = structuredClone(document.values ?? {});
      yaml = document.yaml ?? "";
      env = { ...document.env };
      saved = true;
      if (restart && !bridge.container?.running) app.update(await api.post<BridgeStatus>(`${path}/start`));
    } catch (failure) {
      if (failure instanceof ApiError && failure.problems.length) problems = failure.problems;
      else error = (failure as Error).message;
    } finally {
      saving = false;
    }
  }

  async function savePort() {
    error = null;
    try {
      app.update(await api.put<BridgeStatus>(`${path}/port`, { port }));
    } catch (failure) {
      error = (failure as Error).message;
    }
  }

  function switchView(next: "form" | "yaml") {
    // the views edit the same settings, the server converts between them on save
    if (next === view) return;
    // a snapshot, as structuredClone refuses the proxy that holds reactive state
    if (next === "form" && doc) values = $state.snapshot(doc.values) ?? {};
    view = next;
  }
</script>

{#if error}
  <div class="notice error gap"><TriangleAlert size={16} strokeWidth={1.5} />{error}</div>
{/if}

{#if doc}
  {#if doc.example && app.admin}
    <div class="notice gap">These settings are the bridge's example. Change them to match your devices, then save</div>
  {/if}
  {#if !app.admin}
    <div class="notice gap">You can view these settings, secrets are hidden. Ask an admin to change them</div>
  {/if}

  <div class="layout">
    {#if doc.file}
      <section class="card panel">
        <header class="panel-head">
          <div>
            <h2>Configuration</h2>
            <p class="meta">{doc.file}</p>
          </div>
          {#if doc.schema && doc.yaml != null}
            <div class="segments" role="tablist">
              <button role="tab" aria-selected={view === "form"} class:selected={view === "form"} onclick={() => switchView("form")}>Form</button>
              <button role="tab" aria-selected={view === "yaml"} class:selected={view === "yaml"} onclick={() => switchView("yaml")}>YAML</button>
            </div>
          {/if}
        </header>

        {#if view === "form" && doc.schema}
          <SchemaField schema={doc.schema} name="configuration" bind:value={values} {disabled} />
        {:else if doc.yaml != null}
          <textarea rows="20" bind:value={yaml} spellcheck="false" {disabled} aria-label="Configuration YAML"></textarea>
          <p class="hint">Comments are kept when you save from this view</p>
        {:else}
          <p class="secondary">The configuration holds secrets, ask an admin to view it</p>
        {/if}
      </section>
    {/if}

    <aside class="side">
      {#if doc.env_settings.length}
        <section class="card panel">
          <h2>Environment</h2>
          {#each doc.env_settings as setting (setting.name)}
            <label class="field">
              <span class="mono">{setting.name}{#if setting.required}<span class="muted">{" · required"}</span>{/if}</span>
              <input
                type={setting.secret ? "password" : "text"}
                bind:value={env[setting.name]}
                placeholder={setting.default ?? ""}
                autocomplete="off"
                {disabled}
              />
              {#if setting.description}<span class="hint">{setting.description}</span>{/if}
            </label>
          {/each}
        </section>
      {/if}

      <section class="card panel">
        <h2>Matter port</h2>
        <p class="secondary">The UDP port the bridge's Matter server listens on. Every bridge on this server needs its own</p>
        <div class="inline">
          <input type="number" min="1024" max="65535" bind:value={port} {disabled} aria-label="Matter port" class="mono" />
          <button disabled={disabled || port === bridge.port} onclick={savePort}>Change</button>
        </div>
      </section>
    </aside>
  </div>

  {#if problems.length}
    <div class="notice error gap top">
      <TriangleAlert size={16} strokeWidth={1.5} />
      <div>
        <p>The settings weren't saved</p>
        <ul>
          {#each problems as problem (problem)}<li class="mono">{problem}</li>{/each}
        </ul>
      </div>
    </div>
  {/if}

  {#if app.admin}
    <div class="save">
      <button disabled={saving} onclick={() => save(false)}>Save</button>
      <button class="primary" disabled={saving} onclick={() => save(true)}>
        {bridge.container?.running ? "Save and restart" : "Save and start"}
      </button>
      {#if saved}<span class="secondary done"><Check size={16} strokeWidth={1.5} />Saved</span>{/if}
    </div>
  {/if}
{:else if !error}
  <p class="meta">Loading settings</p>
{/if}

<style>
  .gap {
    margin-bottom: 16px;
  }

  .top {
    margin-top: 16px;
  }

  .layout {
    display: grid;
    grid-template-columns: minmax(0, 1fr) 320px;
    gap: 16px;
    align-items: start;
  }

  .layout:not(:has(> section)) {
    grid-template-columns: minmax(0, 420px);
  }

  .panel {
    display: grid;
    gap: 16px;
    padding: 20px;
  }

  .panel-head {
    display: flex;
    justify-content: space-between;
    align-items: flex-start;
    gap: 16px;
  }

  .side {
    display: grid;
    gap: 16px;
  }

  .inline {
    display: flex;
    gap: 8px;
  }

  .inline input {
    width: 120px;
  }

  .segments {
    display: flex;
    gap: 2px;
    padding: 2px;
    border-radius: 10px;
    background: var(--bg-deep);
    border: 1px solid var(--line);
  }

  .segments button {
    height: 28px;
    padding: 0 12px;
    border-radius: 8px;
    border-color: transparent;
    background: transparent;
    box-shadow: none;
    color: var(--text-2);
    font-weight: 400;
    font-size: 13px;
  }

  .segments button.selected {
    background: var(--raised-2);
    color: var(--text);
    font-weight: 500;
  }

  ul {
    margin: 8px 0 0;
    padding-left: 16px;
    font-size: 12px;
  }

  .save {
    position: sticky;
    bottom: 0;
    display: flex;
    align-items: center;
    gap: 8px;
    margin-top: 24px;
    padding: 16px 0;
    background: var(--bg);
    border-top: 1px solid var(--line);
  }

  .done {
    display: inline-flex;
    align-items: center;
    gap: 6px;
  }

  @media (max-width: 1100px) {
    .layout {
      grid-template-columns: 1fr;
    }
  }
</style>
