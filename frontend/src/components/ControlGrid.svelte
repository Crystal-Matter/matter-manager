<script lang="ts">
  import { Minus, Plus } from "@lucide/svelte";
  import { api } from "../lib/api";
  import { app } from "../lib/state.svelte";
  import type { BridgeStatus, Cell, Device } from "../lib/types";
  import { temperature } from "../lib/format";

  // The labelled controls of a device, each a switch on its own endpoint, laid
  // out where the bridge's position tags put them. An admin can rearrange them.
  let {
    bridge,
    device,
    disabled,
    send,
    onchange,
  }: {
    bridge: BridgeStatus;
    device: Device;
    disabled: boolean;
    send: (action: string, value: unknown, endpoint: number) => void;
    onchange: (device: Device) => void;
  } = $props();

  const MAX_COLUMNS = 12;

  let editing = $state(false);
  let columns = $state(1);
  let draft = $state<Cell[]>([]);
  let selected = $state<number | null>(null);
  let saving = $state(false);
  let error = $state<string | null>(null);

  const layout = $derived(device.layout);
  const path = $derived(`/api/bridges/${encodeURIComponent(bridge.id)}/devices/${device.endpoint}/layout`);
  const cells = $derived(editing ? draft : (layout?.cells ?? []));
  const width = $derived(editing ? columns : (layout?.columns ?? 1));
  // a spare row while arranging, to move controls down into
  const rows = $derived(editing ? Math.max(0, ...draft.map((cell) => cell.row)) + 1 : (layout?.rows ?? 1));
  const slots = $derived(
    editing ? Array.from({ length: rows * width }, (_, index) => ({ row: Math.floor(index / width) + 1, column: (index % width) + 1 })) : [],
  );

  function control(endpoint: number): Device | undefined {
    return device.controls.find((entry) => entry.endpoint === endpoint);
  }

  function at(row: number, column: number): Cell | undefined {
    return draft.find((cell) => cell.row === row && cell.column === column);
  }

  function arrange() {
    columns = layout?.columns ?? 1;
    draft = (layout?.cells ?? []).map((cell) => ({ ...cell }));
    selected = null;
    error = null;
    editing = true;
  }

  // moves a control to a cell, swapping with the control that's there
  function move(endpoint: number, row: number, column: number) {
    const moving = draft.find((cell) => cell.endpoint === endpoint);
    if (!moving) return;
    const there = at(row, column);
    if (there && there !== moving) {
      there.row = moving.row;
      there.column = moving.column;
    }
    moving.row = row;
    moving.column = column;
    selected = null;
  }

  function pick(endpoint: number) {
    if (selected == null) selected = endpoint;
    else if (selected === endpoint) selected = null;
    else {
      const target = draft.find((cell) => cell.endpoint === endpoint);
      if (target) move(selected, target.row, target.column);
    }
  }

  function resize(next: number) {
    columns = Math.min(MAX_COLUMNS, Math.max(1, next));
    // controls past the last column go in the first free cells
    for (const cell of draft.filter((entry) => entry.column > columns)) {
      for (let index = 0; ; index++) {
        const row = Math.floor(index / columns) + 1;
        const column = (index % columns) + 1;
        if (!at(row, column)) {
          cell.row = row;
          cell.column = column;
          break;
        }
      }
    }
  }

  async function save() {
    saving = true;
    error = null;
    try {
      // rows left empty close up
      const used = [...new Set(draft.map((cell) => cell.row))].sort((a, b) => a - b);
      const placed = draft.map((cell) => ({ endpoint: cell.endpoint, row: used.indexOf(cell.row) + 1, column: cell.column }));
      onchange(await api.put<Device>(path, { columns, cells: placed }));
      editing = false;
    } catch (failure) {
      error = (failure as Error).message;
    } finally {
      saving = false;
    }
  }

  async function reset() {
    saving = true;
    error = null;
    try {
      onchange(await api.delete<Device>(path));
      editing = false;
    } catch (failure) {
      error = (failure as Error).message;
    } finally {
      saving = false;
    }
  }

  function reading(entry: Device): string | null {
    if (entry.temperature != null) return temperature(entry.temperature);
    if (entry.humidity != null) return `${entry.humidity.toFixed(0)}%`;
    if (entry.occupancy != null) return entry.occupancy ? "Motion" : "Clear";
    if (entry.contact != null) return entry.contact ? "Closed" : "Open";
    if (entry.button) return entry.button.pressed ? "Pressed" : "Released";
    return null;
  }

  function percent(entry: Device): number {
    const level = entry.level;
    if (!level || level.current == null) return 0;
    return Math.round(((level.current - level.min) * 100) / Math.max(1, level.max - level.min));
  }
</script>

<section class="controls">
  <header class="bar">
    <span class="label">Controls</span>
    {#if editing}
      <div class="stepper">
        <span class="label">Columns</span>
        <button class="icon small" aria-label="Fewer columns" disabled={saving || columns <= 1} onclick={() => resize(columns - 1)}>
          <Minus size={16} strokeWidth={1.5} />
        </button>
        <span class="num count">{columns}</span>
        <button class="icon small" aria-label="More columns" disabled={saving || columns >= MAX_COLUMNS} onclick={() => resize(columns + 1)}>
          <Plus size={16} strokeWidth={1.5} />
        </button>
      </div>
    {:else if app.admin}
      <button class="quiet small" onclick={arrange}>Arrange</button>
    {/if}
  </header>

  <div class="grid" class:editing style:grid-template-columns="repeat({width}, minmax(0, 1fr))">
    {#each slots as slot (`${slot.row}:${slot.column}`)}
      <button
        class="slot"
        style:grid-row={slot.row}
        style:grid-column={slot.column}
        aria-label="Row {slot.row}, column {slot.column}"
        disabled={selected == null || !!at(slot.row, slot.column)}
        ondragover={(event) => event.preventDefault()}
        ondrop={(event) => {
          event.preventDefault();
          const endpoint = Number(event.dataTransfer?.getData("text/plain"));
          if (endpoint) move(endpoint, slot.row, slot.column);
        }}
        onclick={() => selected != null && move(selected, slot.row, slot.column)}
      ></button>
    {/each}

    {#each cells as cell (cell.endpoint)}
      {@const entry = control(cell.endpoint)}
      {#if entry}
        {#if editing}
          <button
            class="tile"
            class:selected={selected === entry.endpoint}
            style:grid-row={cell.row}
            style:grid-column={cell.column}
            draggable="true"
            aria-pressed={selected === entry.endpoint}
            ondragstart={(event) => event.dataTransfer?.setData("text/plain", String(entry.endpoint))}
            ondragover={(event) => event.preventDefault()}
            ondrop={(event) => {
              event.preventDefault();
              const endpoint = Number(event.dataTransfer?.getData("text/plain"));
              if (endpoint) move(endpoint, cell.row, cell.column);
            }}
            onclick={() => pick(entry.endpoint)}
          >
            <span class="name">{entry.name}</span>
          </button>
        {:else if entry.level}
          <div class="tile slider" class:on={entry.on_off} style:grid-row={cell.row} style:grid-column={cell.column}>
            <span class="name">{entry.name}</span>
            <input
              type="range"
              min="0"
              max="100"
              value={percent(entry)}
              aria-label={entry.name}
              {disabled}
              onchange={(event) => send("level", Number((event.currentTarget as HTMLInputElement).value), entry.endpoint)}
            />
          </div>
        {:else if entry.on_off != null}
          <button
            class="tile"
            class:on={entry.on_off}
            style:grid-row={cell.row}
            style:grid-column={cell.column}
            aria-pressed={entry.on_off}
            {disabled}
            onclick={() => send(entry.on_off ? "off" : "on", undefined, entry.endpoint)}
          >
            <span class="name">{entry.name}</span>
            <span class="pilot"></span>
          </button>
        {:else}
          <div class="tile" style:grid-row={cell.row} style:grid-column={cell.column}>
            <span class="name">{entry.name}</span>
            {#if reading(entry)}<span class="meta">{reading(entry)}</span>{/if}
          </div>
        {/if}
      {/if}
    {/each}
  </div>

  {#if editing}
    <p class="hint">Select a control, then the cell to move it to, or drag it there</p>
    <div class="actions">
      <button class="small primary" disabled={saving} onclick={save}>Save layout</button>
      <button class="small" disabled={saving} onclick={() => (editing = false)}>Cancel</button>
      {#if layout?.source === "custom"}
        <button class="small quiet" disabled={saving} onclick={reset}>Use the bridge's layout</button>
      {/if}
    </div>
  {/if}
  {#if error}<p class="error">{error}</p>{/if}
</section>

<style>
  .controls {
    display: grid;
    gap: 12px;
  }

  .bar {
    display: flex;
    align-items: center;
    justify-content: space-between;
    min-height: 28px;
  }

  .label {
    font-size: 12px;
    line-height: 16px;
    color: var(--muted);
  }

  /* the quiet button's text lines up with the edge of the grid */
  .bar > .quiet {
    margin-right: -10px;
  }

  .stepper {
    display: flex;
    align-items: center;
    gap: 8px;
  }

  .stepper .icon.small {
    width: 28px;
  }

  .count {
    min-width: 16px;
    text-align: center;
  }

  .grid {
    display: grid;
    grid-auto-rows: 56px;
    gap: 8px;
  }

  .tile {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    min-width: 0;
    height: auto;
    padding: 8px 12px;
    border-radius: 10px;
    border: 1px solid var(--line);
    background: var(--raised);
    box-shadow: var(--highlight);
    font-size: 13px;
    font-weight: 400;
    line-height: 16px;
    text-align: left;
    white-space: normal;
    color: var(--text-2);
  }

  .tile.on {
    color: var(--text);
    background: var(--raised-2);
  }

  .name {
    min-width: 0;
    overflow: hidden;
    display: -webkit-box;
    -webkit-box-orient: vertical;
    -webkit-line-clamp: 2;
    line-clamp: 2;
  }

  /* the pilot lamp of a circuit, lit while the control is on */
  .pilot {
    flex: none;
    width: 8px;
    height: 8px;
    border-radius: 50%;
    background: var(--bg-deep);
    box-shadow: inset 0 0 0 1px var(--line-strong);
    transition: background-color var(--medium) var(--ease);
  }

  .on .pilot {
    background: var(--accent);
    box-shadow: inset 0 0 0 1px rgb(0 0 0 / 25%);
  }

  .slider {
    flex-direction: column;
    align-items: stretch;
    justify-content: center;
    gap: 4px;
  }

  .slider input {
    height: 16px;
    padding: 0;
    border: 0;
    background: transparent;
    accent-color: var(--accent);
  }

  .slot {
    height: auto;
    padding: 0;
    border-radius: 10px;
    border: 1px dashed var(--line-strong);
    background: transparent;
    box-shadow: none;
  }

  .slot:disabled {
    opacity: 1;
  }

  .slot:hover:not(:disabled) {
    background: var(--raised);
    border-color: var(--accent);
  }

  .editing .tile {
    cursor: grab;
    color: var(--text);
  }

  .editing .tile.selected {
    border-color: var(--accent);
    background: var(--raised-2);
  }

  .actions {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
  }

  .error {
    font-size: 13px;
    color: var(--negative);
  }
</style>
