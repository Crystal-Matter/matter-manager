<script lang="ts">
  import { Pause, Play, ArrowDownToLine } from "@lucide/svelte";
  import { socketUrl } from "../lib/api";
  import type { BridgeStatus, LogLine } from "../lib/types";

  let { bridge }: { bridge: BridgeStatus } = $props();

  const LIMIT = 2000;
  let lines = $state<LogLine[]>([]);
  let filter = $state("");
  let paused = $state(false);
  let follow = $state(true);
  let live = $state(false);
  let box = $state<HTMLElement | null>(null);
  let buffered = $state<LogLine[]>([]);

  const container = $derived(bridge.container?.id ?? null);

  $effect(() => {
    if (!container) return;
    lines = [];
    const socket = new WebSocket(socketUrl(`/api/bridges/${encodeURIComponent(bridge.id)}/logs/stream?tail=400`));
    socket.onopen = () => (live = true);
    socket.onclose = () => (live = false);
    socket.onmessage = (event) => {
      const line = JSON.parse(event.data) as LogLine;
      if (paused) {
        buffered.push(line);
        return;
      }
      lines.push(line);
      if (lines.length > LIMIT) lines.splice(0, lines.length - LIMIT);
    };
    return () => socket.close();
  });

  $effect(() => {
    void lines.length;
    if (follow && box) queueMicrotask(() => box && (box.scrollTop = box.scrollHeight));
  });

  function resume() {
    paused = false;
    lines.push(...buffered);
    buffered = [];
    if (lines.length > LIMIT) lines.splice(0, lines.length - LIMIT);
  }

  function scrolled() {
    if (!box) return;
    follow = box.scrollHeight - box.scrollTop - box.clientHeight < 24;
  }

  const shown = $derived(filter ? lines.filter((line) => line.text.toLowerCase().includes(filter.toLowerCase())) : lines);

  function time(stamp: string | null): string {
    if (!stamp) return "";
    const date = new Date(stamp);
    return date.toLocaleTimeString(undefined, { hour12: false });
  }

  function level(text: string): string {
    const match = text.match(/\b(TRACE|DEBUG|INFO|NOTICE|WARN|ERROR|FATAL)\b/);
    return match ? match[1].toLowerCase() : "";
  }
</script>

{#if !container}
  <div class="notice">The bridge has no container yet, start it to see its output</div>
{:else}
  <div class="bar">
    <input class="search" placeholder="Filter" bind:value={filter} aria-label="Filter log lines" />
    <span class="meta state">{live ? (paused ? `paused · ${buffered.length} new` : "live") : "disconnected"}</span>
    {#if paused}
      <button class="small" onclick={resume}><Play size={16} strokeWidth={1.5} />Resume</button>
    {:else}
      <button class="small" onclick={() => (paused = true)}><Pause size={16} strokeWidth={1.5} />Pause</button>
    {/if}
    {#if !follow}
      <button class="small" onclick={() => { follow = true; box && (box.scrollTop = box.scrollHeight); }}>
        <ArrowDownToLine size={16} strokeWidth={1.5} />Latest
      </button>
    {/if}
  </div>
  <div class="log card mono" bind:this={box} onscroll={scrolled} role="log" aria-live="off">
    {#each shown as line, index (index)}
      <div class="line {level(line.text)}" class:stderr={line.stream === "stderr"}>
        <span class="time">{time(line.time)}</span><span class="text">{line.text}</span>
      </div>
    {:else}
      <p class="empty">{filter ? "No lines match" : "No output yet"}</p>
    {/each}
  </div>
{/if}

<style>
  .bar {
    display: flex;
    align-items: center;
    gap: 8px;
    margin-bottom: 12px;
  }

  .search {
    max-width: 320px;
    height: 32px;
  }

  .state {
    margin-right: auto;
  }

  .log {
    height: calc(100vh - 380px);
    min-height: 320px;
    overflow: auto;
    padding: 12px 0;
    background: var(--bg-deep);
    font-size: 12px;
    line-height: 18px;
  }

  .line {
    display: grid;
    grid-template-columns: 72px minmax(0, 1fr);
    gap: 12px;
    padding: 0 16px;
  }

  .line:hover {
    background: var(--raised);
  }

  .time {
    color: var(--muted);
  }

  .text {
    white-space: pre-wrap;
    word-break: break-word;
    color: var(--text-2);
  }

  .warn .text {
    color: var(--accent-ink);
  }

  .error .text,
  .fatal .text {
    color: var(--negative);
  }

  .empty {
    padding: 0 16px;
    color: var(--muted);
  }
</style>
