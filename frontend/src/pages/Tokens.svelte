<script lang="ts">
  import { copyText } from "../lib/clipboard";
  import { onMount } from "svelte";
  import { Copy } from "@lucide/svelte";
  import { api } from "../lib/api";
  import type { ApiToken } from "../lib/types";

  let tokens = $state<ApiToken[]>([]);
  let name = $state("");
  let secret = $state<string | null>(null);
  let error = $state<string | null>(null);
  let copied = $state<string | null>(null);

  const endpoint = `${location.origin}/mcp`;
  const command = $derived(`claude mcp add --transport http matter-manager ${endpoint} --header "Authorization: Bearer ${secret ?? "<token>"}"`);

  onMount(async () => {
    tokens = await api.get<ApiToken[]>("/api/tokens");
  });

  async function create(event: SubmitEvent) {
    event.preventDefault();
    error = null;
    try {
      const created = await api.post<{ token: ApiToken; secret: string }>("/api/tokens", { name });
      tokens = [...tokens, created.token];
      secret = created.secret;
      name = "";
    } catch (failure) {
      error = (failure as Error).message;
    }
  }

  async function revoke(token: ApiToken) {
    if (!confirm(`Revoke ${token.name}? Anything using it stops working`)) return;
    await api.delete(`/api/tokens/${token.id}`);
    tokens = tokens.filter((entry) => entry.id !== token.id);
  }

  async function copy(text: string, what = "code") {
    copied = (await copyText(text)) ? what : "failed";
    setTimeout(() => (copied = null), 1500);
  }

  function date(seconds: number | null): string {
    return seconds ? new Date(seconds * 1000).toLocaleDateString(undefined, { day: "numeric", month: "short" }) : "Never";
  }
</script>

<header class="head">
  <h1>Tokens and MCP</h1>
  <p class="secondary">
    A token lets an MCP client, like Claude Code, use the manager as you: install and test bridges, change settings and read
    logs. It has your role, so a viewer's token can only look
  </p>
</header>

<div class="layout">
  <section class="card panel">
    <h2>Your tokens</h2>
    <form class="inline" onsubmit={create}>
      <input bind:value={name} placeholder="Token name, like Laptop Claude Code" required aria-label="Token name" />
      <button class="primary">Create token</button>
    </form>
    {#if error}<div class="notice error">{error}</div>{/if}
    {#if secret}
      <div class="secret">
        <p class="secondary">Copy the token now, it isn't shown again</p>
        <div class="inline">
          <code class="mono">{secret}</code>
          <button class="small" onclick={() => copy(secret ?? "", "token")}><Copy size={16} strokeWidth={1.5} />{copied === "token" ? "Copied" : copied === "failed" ? "Select and copy it" : "Copy"}</button>
        </div>
      </div>
    {/if}
    {#if tokens.length}
      <ul>
        {#each tokens as token (token.id)}
          <li>
            <div>
              <p>{token.name}</p>
              <p class="meta">created {date(token.created_at)} · used {date(token.last_used_at)}</p>
            </div>
            <button class="small quiet danger" onclick={() => revoke(token)}>Revoke</button>
          </li>
        {/each}
      </ul>
    {:else}
      <p class="hint">No tokens yet</p>
    {/if}
  </section>

  <section class="card panel">
    <h2>Connect Claude Code</h2>
    <p class="secondary">Run this where you develop bridges, not on this server</p>
    <pre class="mono">{command}</pre>
    <div><button class="small" onclick={() => copy(command, "command")}><Copy size={16} strokeWidth={1.5} />{copied === "command" ? "Copied" : copied === "failed" ? "Select and copy it" : "Copy command"}</button></div>
    <p class="hint">
      Other MCP clients connect to <span class="mono">{endpoint}</span> over streamable HTTP, sending the token as a bearer
      token. The server's instructions and the guide://bridge-development resource explain how to build a bridge
    </p>
  </section>
</div>

<style>
  .head {
    display: grid;
    gap: 8px;
    max-width: 720px;
    margin-bottom: 24px;
  }

  .layout {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(380px, 1fr));
    gap: 16px;
    align-items: start;
  }

  .panel {
    display: grid;
    gap: 16px;
    padding: 20px;
  }

  .inline {
    display: flex;
    gap: 8px;
    align-items: center;
  }

  .secret {
    display: grid;
    gap: 8px;
    padding: 12px;
    border-radius: 10px;
    border: 1px solid color-mix(in srgb, var(--accent) 40%, transparent);
    background: var(--bg-deep);
  }

  code {
    flex: 1;
    min-width: 0;
    overflow-wrap: anywhere;
    font-size: 13px;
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

  ul {
    list-style: none;
    margin: 0;
    padding: 0;
    display: grid;
    gap: 12px;
  }

  li {
    display: flex;
    justify-content: space-between;
    align-items: center;
    gap: 12px;
  }
</style>
