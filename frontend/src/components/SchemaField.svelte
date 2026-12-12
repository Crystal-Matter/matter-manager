<script lang="ts">
  import { Plus, Trash2 } from "@lucide/svelte";
  import type { JSONSchema } from "../lib/types";
  import SchemaField from "./SchemaField.svelte";

  // One field of a form generated from a bridge's configuration schema
  let {
    schema,
    value = $bindable(),
    name,
    required = false,
    disabled = false,
  }: { schema: JSONSchema; value: unknown; name: string; required?: boolean; disabled?: boolean } = $props();

  const type = $derived(Array.isArray(schema.type) ? schema.type.find((entry) => entry !== "null") : schema.type);
  const label = $derived(schema.title ?? name);

  function blank(item: JSONSchema): unknown {
    if (item.default !== undefined) return structuredClone(item.default);
    const kind = Array.isArray(item.type) ? item.type[0] : item.type;
    if (kind === "object") {
      const object: Record<string, unknown> = {};
      for (const key of item.required ?? []) object[key] = blank(item.properties?.[key] ?? {});
      return object;
    }
    if (kind === "array") return [];
    if (kind === "boolean") return false;
    if (kind === "integer" || kind === "number") return undefined;
    return "";
  }

  function setNumber(raw: string) {
    if (raw === "") value = undefined;
    else value = type === "integer" ? parseInt(raw, 10) : parseFloat(raw);
  }

  function setText(raw: string) {
    value = raw === "" && !required ? undefined : raw;
  }

  // object values: an empty optional field is removed rather than saved empty
  function prune(object: Record<string, unknown>) {
    for (const [key, entry] of Object.entries(object)) if (entry === undefined) delete object[key];
  }

  // nested objects and lists start empty so their fields can bind to them
  $effect.pre(() => {
    if (type === "object" && (value === undefined || value == null)) value = {};
    if (type === "array" && (value === undefined || value == null)) value = [];
  });

  $effect(() => {
    if (type === "object" && value && typeof value === "object" && !Array.isArray(value)) prune(value as Record<string, unknown>);
  });

  const object = $derived(type === "object" ? ((value ?? {}) as Record<string, unknown>) : null);
  const list = $derived(type === "array" ? ((value ?? []) as unknown[]) : null);

  function itemTitle(item: unknown, index: number): string {
    if (item && typeof item === "object") {
      const entry = item as Record<string, unknown>;
      const title = entry.name ?? entry.host ?? entry.id;
      if (typeof title === "string" && title) return title;
    }
    return `${schema.items?.title ?? "Entry"} ${index + 1}`;
  }
</script>

{#if type === "object" && object}
  <div class="object">
    {#each Object.entries(schema.properties ?? {}) as [key, property] (key)}
      <SchemaField
        schema={property}
        name={key}
        required={schema.required?.includes(key)}
        {disabled}
        bind:value={(value as Record<string, unknown>)[key]}
      />
    {/each}
  </div>
{:else if type === "array" && list}
  <fieldset class="list">
    <legend>
      <span class="legend">{label}</span>
      {#if schema.description}<span class="hint">{schema.description}</span>{/if}
    </legend>
    {#each list as item, index (index)}
      <div class="entry">
        <div class="entry-head">
          <span class="entry-title">{itemTitle(item, index)}</span>
          {#if !disabled}
            <button
              type="button"
              class="quiet icon"
              aria-label="Remove {itemTitle(item, index)}"
              onclick={() => (value = list.filter((_, position) => position !== index))}
            >
              <Trash2 size={16} strokeWidth={1.5} />
            </button>
          {/if}
        </div>
        <SchemaField schema={schema.items ?? {}} name={`${name}[${index}]`} {disabled} bind:value={(value as unknown[])[index]} />
      </div>
    {/each}
    {#if !disabled}
      <button type="button" class="small add" onclick={() => (value = [...list, blank(schema.items ?? {})])}>
        <Plus size={16} strokeWidth={1.5} />Add {(schema.items?.title ?? "entry").toLowerCase()}
      </button>
    {/if}
  </fieldset>
{:else if type === "boolean"}
  <label class="check">
    <input type="checkbox" checked={value === true} {disabled} onchange={(event) => (value = event.currentTarget.checked)} />
    <span>{label}</span>
    {#if schema.description}<span class="hint">{schema.description}</span>{/if}
  </label>
{:else}
  <label class="field">
    <span>{label}{#if required}<span class="muted">{" · required"}</span>{/if}</span>
    {#if schema.enum}
      <select value={value ?? (required ? (schema.default ?? "") : "")} {disabled} onchange={(event) => setText(event.currentTarget.value)}>
        {#if !required}<option value="">Default{schema.default !== undefined ? ` (${schema.default})` : ""}</option>{/if}
        {#each schema.enum as option (option)}
          <option value={option}>{option}</option>
        {/each}
      </select>
    {:else if type === "integer" || type === "number"}
      <input
        type="number"
        value={value ?? ""}
        min={schema.minimum}
        max={schema.maximum}
        step={type === "integer" ? 1 : "any"}
        placeholder={schema.default !== undefined ? String(schema.default) : ""}
        {disabled}
        oninput={(event) => setNumber(event.currentTarget.value)}
      />
    {:else}
      <input
        type={schema["x-secret"] ? "password" : "text"}
        class:mono={schema["x-secret"] || schema.pattern}
        value={value ?? ""}
        pattern={schema.pattern?.replace(/^\^|\$$/g, "")}
        autocomplete="off"
        spellcheck="false"
        {disabled}
        oninput={(event) => setText(event.currentTarget.value)}
      />
    {/if}
    {#if schema.description}<span class="hint">{schema.description}</span>{/if}
  </label>
{/if}

<style>
  .object {
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(240px, 1fr));
    gap: 16px 20px;
  }

  .object > :global(fieldset) {
    grid-column: 1 / -1;
  }

  .list {
    display: grid;
    gap: 12px;
    margin: 0;
    padding: 0;
    border: 0;
    min-width: 0;
  }

  legend {
    display: grid;
    gap: 4px;
    padding: 0;
    margin-bottom: 12px;
  }

  .legend {
    font-weight: 500;
  }

  .entry {
    display: grid;
    gap: 16px;
    padding: 16px;
    border-radius: 12px;
    border: 1px solid var(--line);
    background: var(--bg);
  }

  .entry-head {
    display: flex;
    align-items: center;
    justify-content: space-between;
    margin: -4px -8px -4px 0;
  }

  .entry-title {
    font-weight: 500;
  }

  .add {
    justify-self: start;
  }

  .check {
    display: grid;
    grid-template-columns: 16px 1fr;
    align-items: center;
    column-gap: 10px;
    row-gap: 4px;
    align-self: end;
    min-height: 36px;
  }

  .check .hint {
    grid-column: 2;
  }
</style>
