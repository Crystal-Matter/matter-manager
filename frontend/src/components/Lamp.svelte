<script lang="ts">
  import type { LampState } from "../lib/format";

  // A pilot lamp, like the indicator beside a circuit breaker: lit when the
  // thing it labels is running and answering
  let { state, label = "" }: { state: LampState; label?: string } = $props();
</script>

<span class="lamp {state}" role="img" aria-label={label || state} title={label || undefined}></span>

<style>
  .lamp {
    position: relative;
    flex: none;
    width: 10px;
    height: 10px;
    border-radius: 50%;
    background: var(--raised-2);
    box-shadow:
      inset 0 0 0 1px var(--line-strong),
      inset 0 -2px 3px rgb(0 0 0 / 30%);
    transition: background-color var(--medium) var(--ease);
  }

  /* a lit lamp: the colour, with the lens catching light at the top */
  .lamp.on,
  .lamp.warn,
  .lamp.pairing,
  .lamp.fault {
    box-shadow:
      inset 0 0 0 1px rgb(0 0 0 / 25%),
      inset 0 2px 2px rgb(255 255 255 / 35%);
  }

  .on {
    background: var(--positive);
  }

  .warn {
    background: color-mix(in srgb, var(--accent) 70%, var(--raised-2));
  }

  .pairing {
    background: var(--accent);
  }

  .pairing::after {
    content: "";
    position: absolute;
    inset: -4px;
    border-radius: 50%;
    border: 1px solid color-mix(in srgb, var(--accent) 60%, transparent);
  }

  .fault {
    background: var(--negative);
  }
</style>
