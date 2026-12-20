<script lang="ts">
  import { Server, Plus, Users, KeyRound, LogOut, Download, Archive, ShieldCheck } from "@lucide/svelte";
  import { app } from "../lib/state.svelte";
  import { router, bridgePath } from "../lib/router.svelte";
  import { bridgeLamp } from "../lib/format";
  import Lamp from "./Lamp.svelte";

  const route = $derived(router.route);
</script>

<nav class="sidebar">
  <a class="brand" href="#/">
    <svg class="mark" viewBox="0 0 20 20" aria-hidden="true">
      <rect x="1.5" y="1.5" width="17" height="17" rx="4" fill="none" stroke="currentColor" stroke-width="1.5" />
      <path d="M6 7h8M6 10h8M6 13h5" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" />
      <circle cx="14" cy="13" r="1.6" fill="var(--accent)" />
    </svg>
    <span>matter-manager</span>
  </a>

  <div class="group">
    <a class="row" class:active={route.name === "bridges"} href="#/">
      <Server size={16} strokeWidth={1.5} />
      <span>Bridges</span>
      <span class="count mono">{app.bridgeList.length}</span>
    </a>
    {#each app.bridgeList as bridge (bridge.id)}
      <a class="row child" class:active={route.name === "bridge" && route.params.id === bridge.id} href={bridgePath(bridge.id)}>
        <span class="lamp-slot"><Lamp state={bridgeLamp(bridge)} /></span>
        <span class="name">{bridge.title}</span>
      </a>
    {/each}
    {#if app.admin}
      <a class="row" class:active={route.name === "add"} href="#/bridges/add">
        <Plus size={16} strokeWidth={1.5} />
        <span>Add a bridge</span>
      </a>
    {/if}
    <a class="row" class:active={route.name === "updates"} href="#/updates">
      <Download size={16} strokeWidth={1.5} />
      <span>Updates</span>
      {#if app.updatable.length}<span class="count mono available">{app.updatable.length}</span>{/if}
    </a>
    <a class="row" class:active={route.name === "backups"} href="#/backups">
      <Archive size={16} strokeWidth={1.5} />
      <span>Backups</span>
    </a>
  </div>

  <div class="group">
    <p class="label">Access</p>
    {#if app.admin}
      <a class="row" class:active={route.name === "people"} href="#/people">
        <Users size={16} strokeWidth={1.5} />
        <span>People</span>
      </a>
    {/if}
    <a class="row" class:active={route.name === "tokens"} href="#/tokens">
      <KeyRound size={16} strokeWidth={1.5} />
      <span>Tokens and MCP</span>
    </a>
    <a class="row" class:active={route.name === "two-factor"} href="#/two-factor">
      <ShieldCheck size={16} strokeWidth={1.5} />
      <span>Two-factor sign in</span>
    </a>
  </div>

  <div class="footer">
    {#if app.user}
      <div class="user">
        {#if app.user.image}
          <img src={app.user.image} alt="" />
        {:else}
          <span class="initial">{app.user.name.charAt(0)}</span>
        {/if}
        <div class="who">
          <span class="name">{app.user.name}</span>
          <span class="meta">{app.user.role}{app.connected ? "" : " · offline"}</span>
        </div>
        <button class="quiet icon" title="Sign out" aria-label="Sign out" onclick={() => app.signOut()}>
          <LogOut size={16} strokeWidth={1.5} />
        </button>
      </div>
    {/if}
  </div>
</nav>

<style>
  .sidebar {
    position: sticky;
    top: 0;
    display: flex;
    flex-direction: column;
    gap: 24px;
    height: 100vh;
    padding: 16px 12px;
    background: var(--bg-deep);
    border-right: 1px solid var(--line);
    overflow-y: auto;
  }

  .brand {
    display: flex;
    align-items: center;
    gap: 10px;
    height: 36px;
    padding: 0 10px;
    font-size: 16px;
    font-weight: 500;
  }

  .mark {
    width: 20px;
    height: 20px;
    color: var(--text);
  }

  .group {
    display: grid;
    gap: 2px;
  }

  .label {
    padding: 0 10px 8px;
    font-size: 12px;
    line-height: 16px;
    color: var(--muted);
  }

  .row {
    display: flex;
    align-items: center;
    gap: 10px;
    height: 34px;
    padding: 0 10px;
    border-radius: 8px;
    color: var(--text-2);
    transition:
      background-color var(--fast) var(--ease),
      color var(--fast) var(--ease);
  }

  .row :global(svg) {
    flex: none;
    color: var(--muted);
  }

  .row:hover {
    background: var(--raised);
    color: var(--text);
  }

  .row.active {
    background: var(--raised);
    color: var(--text);
    box-shadow: var(--highlight);
  }

  .row.child {
    height: 32px;
    padding-left: 10px;
  }

  .lamp-slot {
    display: grid;
    place-items: center;
    width: 16px;
  }

  .name {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  .count {
    margin-left: auto;
    font-size: 12px;
    color: var(--muted);
  }

  .footer {
    margin-top: auto;
  }

  .user {
    display: flex;
    align-items: center;
    gap: 10px;
    padding: 8px 4px 0 10px;
    border-top: 1px solid var(--line);
    padding-top: 16px;
  }

  .user img,
  .initial {
    width: 28px;
    height: 28px;
    border-radius: 50%;
    flex: none;
  }

  .initial {
    display: grid;
    place-items: center;
    background: var(--raised-2);
    font-weight: 500;
    color: var(--text-2);
  }

  .who {
    display: grid;
    min-width: 0;
    flex: 1;
  }

  @media (max-width: 860px) {
    .sidebar {
      position: static;
      height: auto;
      border-right: 0;
      border-bottom: 1px solid var(--line);
    }
  }

  .count.available {
    color: var(--accent-ink);
  }
</style>
