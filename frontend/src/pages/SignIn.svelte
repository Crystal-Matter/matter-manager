<script lang="ts">
  import { onMount } from "svelte";
  import { api, ApiError } from "../lib/api";
  import { app } from "../lib/state.svelte";
  import { router } from "../lib/router.svelte";

  interface Options {
    providers: { id: string; name: string }[];
    developer: boolean;
    first_user: boolean;
    local: boolean;
    local_problem?: string | null;
  }

  let options = $state<Options | null>(null);
  let developerName = $state("");
  let username = $state("");
  let password = $state("");
  let signingIn = $state(false);
  let error = $state(router.route.query.get("error"));
  // which sign in is waiting for the code from an authenticator app. A provider
  // sends people back here for it, with two_factor in the address
  let challenge = $state<"local" | "developer" | "provider" | null>(router.route.query.has("two_factor") ? "provider" : null);
  let code = $state("");

  async function finish() {
    password = "";
    code = "";
    // load first, so the bridges page doesn't show an empty list while it loads
    await app.load();
    location.hash = "#/";
  }

  // true when the password was right and the code is asked for next
  function needsCode(failure: unknown, kind: "local" | "developer"): boolean {
    if (!(failure instanceof ApiError && failure.twoFactor)) return false;
    challenge = kind;
    code = "";
    return true;
  }

  async function submitCode(event: SubmitEvent) {
    event.preventDefault();
    signingIn = true;
    error = null;
    try {
      if (challenge === "local") await api.post("/auth/local", { username, password, code });
      else if (challenge === "developer") await api.post("/auth/developer", { name: developerName, code });
      else await api.post("/auth/two_factor", { code });
      challenge = null;
      await finish();
    } catch (failure) {
      error = (failure as Error).message;
      code = "";
    } finally {
      signingIn = false;
    }
  }

  function startOver() {
    challenge = null;
    password = "";
    code = "";
    error = null;
    location.hash = "#/sign-in";
  }

  onMount(async () => {
    options = await api.get<Options>("/auth/providers");
  });

  async function localSignIn(event: SubmitEvent) {
    event.preventDefault();
    signingIn = true;
    error = null;
    try {
      await api.post("/auth/local", { username, password });
      await finish();
    } catch (failure) {
      if (needsCode(failure, "local")) return;
      error = (failure as Error).message;
      password = "";
    } finally {
      signingIn = false;
    }
  }

  async function developerSignIn(event: SubmitEvent) {
    event.preventDefault();
    try {
      await api.post("/auth/developer", { name: developerName });
      await finish();
    } catch (failure) {
      if (needsCode(failure, "developer")) return;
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

    {#if challenge}
      <form class="local" onsubmit={submitCode}>
        <label class="field">
          <span>Code from your authenticator app</span>
          <!-- svelte-ignore a11y_autofocus -->
          <input class="mono code" bind:value={code} autocomplete="one-time-code" autocapitalize="none" spellcheck="false" placeholder="000000" required autofocus />
        </label>
        <button class="primary" type="submit" disabled={signingIn}>{signingIn ? "Signing in" : "Sign in"}</button>
        <button class="quiet" type="button" onclick={startOver}>Start over</button>
        <p class="hint">Lost your phone? Enter one of your recovery codes instead</p>
      </form>
    {:else if options}
      {#if options.first_user}
        <div class="notice">Nobody has signed in yet. The first person to sign in becomes the admin, everyone after them waits for an admin to let them in</div>
      {/if}

      {#if options.local && !options.local_problem}
        <form class="local" onsubmit={localSignIn}>
          <label class="field">
            <span>Username</span>
            <input bind:value={username} autocomplete="username" autocapitalize="none" spellcheck="false" required />
          </label>
          <label class="field">
            <span>Password</span>
            <input type="password" bind:value={password} autocomplete="current-password" required />
          </label>
          <button class="primary" type="submit" disabled={signingIn}>{signingIn ? "Signing in" : "Sign in"}</button>
          <p class="hint">Use your account on this server, the one you sign in to it with</p>
        </form>
      {:else if options.local_problem}
        <p class="hint">Signing in with server accounts isn't available: {options.local_problem}</p>
      {/if}

      {#if options.providers.length}
        <div class="providers">
          {#if options.local && !options.local_problem}<p class="or">Or continue with</p>{/if}
          {#each options.providers as provider (provider.id)}
            <a class="button" href="/auth/{provider.id}">{options.local && !options.local_problem ? provider.name : `Continue with ${provider.name}`}</a>
          {/each}
        </div>
      {/if}

      {#if (!options.local || options.local_problem) && options.providers.length === 0 && !options.developer}
        <p class="hint">
          There's no way to sign in yet. Mount the server's <span class="mono">/etc</span> to use its accounts, or set
          <span class="mono">GITHUB_CLIENT_ID</span> and <span class="mono">GITHUB_CLIENT_SECRET</span>, or the Google or
          Microsoft equivalents, then restart the manager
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

  .local {
    display: grid;
    gap: 12px;
  }

  .local button {
    height: 40px;
  }

  .code {
    font-size: 16px;
    letter-spacing: 0.08em;
  }

  .or {
    font-size: 12px;
    line-height: 16px;
    color: var(--muted);
    padding-top: 20px;
    border-top: 1px solid var(--line);
  }
</style>
