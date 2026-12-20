<script lang="ts">
  import { onMount } from "svelte";
  import { api } from "../lib/api";
  import { app } from "../lib/state.svelte";
  import type { Role, User } from "../lib/types";

  let users = $state<User[]>([]);
  let error = $state<string | null>(null);

  onMount(async () => {
    try {
      users = await api.get<User[]>("/api/users");
    } catch (failure) {
      error = (failure as Error).message;
    }
  });

  async function setRole(user: User, role: Role) {
    error = null;
    try {
      const updated = await api.patch<User>(`/api/users/${user.id}`, { role });
      users = users.map((entry) => (entry.id === updated.id ? updated : entry));
    } catch (failure) {
      error = (failure as Error).message;
    }
  }

  async function remove(user: User) {
    if (!confirm(`Remove ${user.name}? They can sign in again, and wait to be let in`)) return;
    try {
      await api.delete(`/api/users/${user.id}`);
      users = users.filter((entry) => entry.id !== user.id);
    } catch (failure) {
      error = (failure as Error).message;
    }
  }

  async function resetTwoFactor(user: User) {
    if (!confirm(`Turn two-factor sign in off for ${user.name}? They sign in without a code until they set it up again`)) return;
    error = null;
    try {
      await api.delete(`/api/users/${user.id}/two_factor`);
      users = users.map((entry) => (entry.id === user.id ? { ...entry, two_factor: false } : entry));
    } catch (failure) {
      error = (failure as Error).message;
    }
  }

  function date(seconds: number): string {
    return new Date(seconds * 1000).toLocaleDateString(undefined, { day: "numeric", month: "short", year: "numeric" });
  }
</script>

<header class="head">
  <h1>People</h1>
  <p class="secondary">Admins install and change bridges. Viewers see status and logs, with secrets hidden. New people are pending, and see nothing until you make them a viewer or an admin</p>
</header>

{#if error}<div class="notice error gap">{error}</div>{/if}

<div class="card table">
  <div class="row header">
    <span>Name</span>
    <span>Signed in with</span>
    <span>Last seen</span>
    <span>Role</span>
    <span></span>
  </div>
  {#each users as user (user.id)}
    <div class="row">
      <span class="name">
        {user.name}
        {#if user.email}<span class="meta">{user.email}</span>{/if}
      </span>
      <span class="name secondary">
        {user.provider}
        {#if user.two_factor}<span class="meta">two-factor on</span>{/if}
      </span>
      <span class="secondary num">{date(user.last_seen_at)}</span>
      <select value={user.role} aria-label="Role for {user.name}" onchange={(event) => setRole(user, event.currentTarget.value as Role)}>
        <option value="admin">Admin</option>
        <option value="viewer">Viewer</option>
        <option value="pending">Pending</option>
      </select>
      <span class="end">
        {#if user.id !== app.user?.id}
          {#if user.two_factor}
            <button class="small quiet" onclick={() => resetTwoFactor(user)}>Reset two-factor</button>
          {/if}
          <button class="small quiet danger" onclick={() => remove(user)}>Remove</button>
        {/if}
      </span>
    </div>
  {/each}
</div>

<style>
  .head {
    display: grid;
    gap: 8px;
    margin-bottom: 24px;
  }

  .gap {
    margin-bottom: 16px;
  }

  .table {
    overflow: hidden;
  }

  .row {
    display: grid;
    grid-template-columns: minmax(0, 2fr) 1fr 1fr 140px 232px;
    align-items: center;
    gap: 16px;
    min-height: 56px;
    padding: 8px 20px;
    border-top: 1px solid var(--line);
  }

  .row.header {
    min-height: 40px;
    border-top: 0;
    font-size: 12px;
    color: var(--muted);
    background: var(--bg-deep);
  }

  .name {
    display: grid;
  }

  select {
    height: 32px;
  }

  .end {
    display: flex;
    justify-content: flex-end;
    gap: 4px;
  }
</style>
