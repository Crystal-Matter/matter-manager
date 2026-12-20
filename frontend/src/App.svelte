<script lang="ts">
  import { onMount } from "svelte";
  import { app } from "./lib/state.svelte";
  import { router } from "./lib/router.svelte";
  import Sidebar from "./components/Sidebar.svelte";
  import SignIn from "./pages/SignIn.svelte";
  import Bridges from "./pages/Bridges.svelte";
  import BridgeDetail from "./pages/BridgeDetail.svelte";
  import AddBridge from "./pages/AddBridge.svelte";
  import People from "./pages/People.svelte";
  import Tokens from "./pages/Tokens.svelte";
  import TwoFactor from "./pages/TwoFactor.svelte";
  import Updates from "./pages/Updates.svelte";
  import Backups from "./pages/Backups.svelte";

  let failure = $state<string | null>(null);

  onMount(() => {
    app.load().catch((error) => (failure = error.message));
  });
</script>

{#if failure}
  <main class="centre"><div class="notice error">The manager didn't answer: {failure}</div></main>
{:else if !app.loaded}
  <main class="centre"><span class="meta">Loading</span></main>
{:else if !app.user || router.route.name === "sign-in"}
  <SignIn />
{:else if app.pending}
  <main class="centre">
    <div class="waiting">
      <h1>Waiting for an admin</h1>
      <p class="secondary">You're signed in as {app.user?.name}. An admin needs to let you in under People before you can see anything here</p>
      <div class="actions">
        <button onclick={() => location.reload()}>Check again</button>
        <button class="quiet" onclick={() => app.signOut()}>Sign out</button>
      </div>
    </div>
  </main>
{:else}
  <div class="shell">
    <Sidebar />
    <main class="content">
      {#key router.route.name + (router.route.params.id ?? "")}
        <div class="page enter">
          {#if router.route.name === "bridges"}
            <Bridges />
          {:else if router.route.name === "bridge"}
            <BridgeDetail id={router.route.params.id} tab={router.route.params.tab} />
          {:else if router.route.name === "add"}
            <AddBridge />
          {:else if router.route.name === "people"}
            <People />
          {:else if router.route.name === "tokens"}
            <Tokens />
          {:else if router.route.name === "two-factor"}
            <TwoFactor />
          {:else if router.route.name === "updates"}
            <Updates />
          {:else if router.route.name === "backups"}
            <Backups />
          {:else}
            <h1>Not found</h1>
            <p class="secondary" style="margin-top: 8px">There's nothing at this address. <a class="link" href="#/">Back to bridges</a></p>
          {/if}
        </div>
      {/key}
    </main>
  </div>
{/if}

<style>
  .shell {
    display: grid;
    grid-template-columns: 256px minmax(0, 1fr);
    min-height: 100vh;
  }

  .content {
    min-width: 0;
    padding: 32px;
  }

  .page {
    max-width: 1440px;
    margin: 0 auto;
  }

  .centre {
    display: grid;
    place-items: center;
    min-height: 100vh;
    padding: 24px;
  }

  .link {
    color: var(--accent-ink);
  }

  .waiting {
    display: grid;
    gap: 12px;
    max-width: 420px;
  }

  .actions {
    display: flex;
    gap: 8px;
    margin-top: 8px;
  }

  @media (max-width: 860px) {
    .shell {
      grid-template-columns: 1fr;
    }

    .content {
      padding: 20px 16px 32px;
    }
  }
</style>
