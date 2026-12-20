<script lang="ts">
  import {
    ChevronDown,
    ChevronLeft,
    ChevronRight,
    ChevronUp,
    FastForward,
    House,
    Menu,
    Minus,
    Pause,
    Play,
    Plus,
    Rewind,
    Square,
    Undo2,
    VolumeX,
  } from "@lucide/svelte";
  import type { Device } from "../lib/types";
  import { modeName } from "../lib/format";

  // A remote control for a video player or speaker: transport, a direction pad,
  // volume and channel rockers, and the number keys when the device takes them
  let { device, disabled, send }: { device: Device; disabled: boolean; send: (action: string, value?: unknown) => void } = $props();

  let numbers = $state(false);

  const playback = $derived(device.media?.state ?? null);
  const keypad = $derived(device.keypad);
  const key = (name: string) => send("key", name);

  const DIGITS = ["1", "2", "3", "4", "5", "6", "7", "8", "9"];
</script>

<div class="remote">
  {#if device.media}
    <div class="transport">
      <div class="keys">
        {#if keypad}
          <button class="key" aria-label="Rewind" title="Rewind" {disabled} onclick={() => key("rewind")}><Rewind size={16} strokeWidth={1.5} /></button>
        {/if}
        <button class="key" class:lit={playback === "playing"} aria-label="Play" title="Play" {disabled} onclick={() => send("play")}>
          <Play size={16} strokeWidth={1.5} />
        </button>
        <button class="key" class:lit={playback === "paused"} aria-label="Pause" title="Pause" {disabled} onclick={() => send("pause")}>
          <Pause size={16} strokeWidth={1.5} />
        </button>
        <button class="key" aria-label="Stop" title="Stop" {disabled} onclick={() => send("stop")}><Square size={16} strokeWidth={1.5} /></button>
        {#if keypad}
          <button class="key" aria-label="Fast forward" title="Fast forward" {disabled} onclick={() => key("fast_forward")}>
            <FastForward size={16} strokeWidth={1.5} />
          </button>
        {/if}
      </div>
      <span class="meta">{modeName(playback)}</span>
    </div>
  {/if}

  {#if keypad}
    <div class="deck">
      <div class="rocker">
        <button class="key" aria-label="Volume up" title="Volume up" {disabled} onclick={() => key("volume_up")}><Plus size={16} strokeWidth={1.5} /></button>
        <span class="label">Vol</span>
        <button class="key" aria-label="Volume down" title="Volume down" {disabled} onclick={() => key("volume_down")}><Minus size={16} strokeWidth={1.5} /></button>
      </div>

      {#if keypad.navigation}
        <div class="pad">
          <button class="key up" aria-label="Up" {disabled} onclick={() => key("up")}><ChevronUp size={16} strokeWidth={1.5} /></button>
          <button class="key left" aria-label="Left" {disabled} onclick={() => key("left")}><ChevronLeft size={16} strokeWidth={1.5} /></button>
          <button class="key ok" {disabled} onclick={() => key("select")}>OK</button>
          <button class="key right" aria-label="Right" {disabled} onclick={() => key("right")}><ChevronRight size={16} strokeWidth={1.5} /></button>
          <button class="key down" aria-label="Down" {disabled} onclick={() => key("down")}><ChevronDown size={16} strokeWidth={1.5} /></button>
        </div>
      {/if}

      <div class="rocker">
        <button class="key" aria-label="Channel up" title="Channel up" {disabled} onclick={() => key("channel_up")}><ChevronUp size={16} strokeWidth={1.5} /></button>
        <span class="label">Ch</span>
        <button class="key" aria-label="Channel down" title="Channel down" {disabled} onclick={() => key("channel_down")}>
          <ChevronDown size={16} strokeWidth={1.5} />
        </button>
      </div>
    </div>

    <div class="keys spread">
      <button class="key" aria-label="Mute" title="Mute" {disabled} onclick={() => key("mute")}><VolumeX size={16} strokeWidth={1.5} /></button>
      {#if keypad.navigation}
        <button class="key" aria-label="Back" title="Back" {disabled} onclick={() => key("back")}><Undo2 size={16} strokeWidth={1.5} /></button>
        <button class="key" aria-label="Home" title="Home" {disabled} onclick={() => key("home")}><House size={16} strokeWidth={1.5} /></button>
        <button class="key" aria-label="Menu" title="Menu" {disabled} onclick={() => key("menu")}><Menu size={16} strokeWidth={1.5} /></button>
      {/if}
      <button class="key text" {disabled} onclick={() => key("input")}>Input</button>
      {#if keypad.numbers}
        <button class="key text" aria-expanded={numbers} class:lit={numbers} onclick={() => (numbers = !numbers)}>123</button>
      {/if}
    </div>

    {#if keypad.numbers && numbers}
      <div class="digits">
        {#each DIGITS as digit (digit)}
          <button class="key num" {disabled} onclick={() => key(digit)}>{digit}</button>
        {/each}
        <button class="key num zero" {disabled} onclick={() => key("0")}>0</button>
      </div>
    {/if}
  {/if}
</div>

<style>
  .remote {
    display: grid;
    gap: 16px;
  }

  .transport {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 12px;
  }

  .keys {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
  }

  .keys.spread {
    justify-content: center;
  }

  .key {
    width: 40px;
    height: 40px;
    padding: 0;
    border-radius: 10px;
    color: var(--text-2);
  }

  .key:hover:not(:disabled) {
    color: var(--text);
  }

  .key.text {
    width: auto;
    padding: 0 12px;
    font-size: 13px;
  }

  /* what the player is doing, like the lit key on a tape deck */
  .key.lit {
    color: var(--accent-ink);
    border-color: color-mix(in srgb, var(--accent) 40%, transparent);
  }

  .deck {
    display: flex;
    align-items: center;
    justify-content: center;
    gap: 24px;
    padding: 16px;
    border-radius: 12px;
    background: var(--bg-deep);
    border: 1px solid var(--line);
  }

  .rocker {
    display: grid;
    justify-items: center;
    gap: 8px;
  }

  .label {
    font-size: 12px;
    line-height: 16px;
    color: var(--muted);
  }

  .pad {
    display: grid;
    grid-template: repeat(3, 40px) / repeat(3, 40px);
    gap: 4px;
  }

  .up {
    grid-area: 1 / 2;
  }

  .left {
    grid-area: 2 / 1;
  }

  .ok {
    grid-area: 2 / 2;
    font-size: 12px;
    color: var(--text);
  }

  .right {
    grid-area: 2 / 3;
  }

  .down {
    grid-area: 3 / 2;
  }

  .digits {
    display: grid;
    grid-template-columns: repeat(3, 56px);
    justify-content: center;
    gap: 8px;
  }

  .digits .key {
    width: 56px;
  }

  .zero {
    grid-column: 2;
  }
</style>
