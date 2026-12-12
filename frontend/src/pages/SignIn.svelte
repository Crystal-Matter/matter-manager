<script lang="ts">
  import { onMount } from "svelte";
  import { api } from "../lib/api";
  import { app } from "../lib/state.svelte";
  import { router } from "../lib/router.svelte";

  interface Options {
    providers: { id: string; name: string }[];
    developer: boolean;
    first_user: boolean;
  }

  let options = $state<Options | null>(null);
  let developerName = $state("");
  let error = $state(router.route.query.get("error"));

  onMount(async () => {
    options = await api.get<Options>("/auth/providers");
  });

  async function developerSignIn(event: SubmitEvent) {
    event.preventDefault();
    try {
      await api.post("/auth/developer", { name: developerName });
      location.hash = "#/";
      await app.load();
    } catch (failure) {
      error = (failure as Error).message;
    }
  }
</script>

<main class="sign-in">
  <section class="panel card enter">
    <div class="head">
      <svg class="mark" viewBox="0 0 20 20" aria-hidden="true">
        <rect x="1.5" y="1.5" width="17" height="17" rx="4" fill="none" stroke="currentColor" stroke-width="1.5" />
        <path d="M6 7h8M6 10h8M6 13h5" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" />
        <circle cx="14" cy="13" r="1.6" fill="var(--accent)" />
      </svg>
      <h1>matter-manager</h1>
      <p class="secondary">Installs the Matter bridges on this server, pairs them with your home controllers and shows whether every device answers</p>
    </div>

    {#if error}
      <div class="notice error">{error}</div>
    {/if}

    {#if options}
      {#if options.first_user}
        <div class="notice">Nobody has signed in yet. The first person to sign in becomes the admin, everyone after them can view until an admin changes their role</div>
      {/if}

      <div class="providers">
        {#each options.providers as provider (provider.id)}
          <a class="button" href="/auth/{provider.id}">Continue with {provider.name}</a>
        {/each}
      </div>

      {#if options.providers.length === 0 && !options.developer}
        <p class="hint">
          No sign in providers are configured. Set <span class="mono">GITHUB_CLIENT_ID</span> and
          <span class="mono">GITHUB_CLIENT_SECRET</span>, or the Google or Microsoft equivalents, then restart the manager
        </p>
      {/if}

      {#if options.developer}
        <form class="developer" onsubmit={developerSignIn}>
          <label class="field">
            <span>Developer sign in</span>
            <input bind:value={developerName} placeholder="Name" autocomplete="name" required />
          </label>
          <button class="primary" type="submit">Sign in</button>
        </form>
      {/if}
    {/if}
  </section>
</main>

<style>
  .sign-in {
    display: grid;
    place-items: center;
    min-height: 100vh;
    padding: 24px;
    background: var(--bg-deep);
  }

  .panel {
    display: grid;
    gap: 24px;
    width: min(400px, 100%);
    padding: 32px;
  }

  .head {
    display: grid;
    gap: 12px;
  }

  .head h1 {
    font-size: 24px;
  }

  .mark {
    width: 28px;
    height: 28px;
  }

  .providers {
    display: grid;
    gap: 8px;
  }

  .providers .button {
    height: 40px;
  }

  .developer {
    display: grid;
    gap: 12px;
    padding-top: 20px;
    border-top: 1px solid var(--line);
  }
</style>
