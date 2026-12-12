<script lang="ts">
  import type { UpdateProgress } from "../lib/types";

  let { progress }: { progress: UpdateProgress } = $props();
</script>

<div class="update-meter" role="status" aria-live="polite">
  <div class="line">
    <span class="step">{progress.step}</span>
    {#if progress.percent != null}<span class="num percent">{progress.percent}%</span>{/if}
  </div>
  <span class="bar" aria-hidden="true">
    <span class:indeterminate={progress.percent == null} style={progress.percent != null ? `width: ${progress.percent}%` : ""}></span>
  </span>
  {#if progress.detail}<span class="meta detail">{progress.detail}</span>{/if}
</div>

<style>
  .update-meter {
    display: grid;
    gap: 6px;
    min-width: 0;
  }

  .line {
    display: flex;
    justify-content: space-between;
    gap: 12px;
    font-size: 13px;
  }

  .step {
    min-width: 0;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  .percent {
    color: var(--text-2);
  }

  .bar {
    position: relative;
    display: block;
    height: 4px;
    border-radius: 2px;
    background: var(--raised-2);
    overflow: hidden;
  }

  .bar span {
    position: absolute;
    inset: 0 auto 0 0;
    background: var(--accent);
    border-radius: 2px;
    transition: width 300ms var(--ease);
  }

  /* a step without a known size: a short segment moves across */
  .bar span.indeterminate {
    width: 30%;
    animation: travel 1.4s var(--ease) infinite;
  }

  @keyframes travel {
    from {
      transform: translateX(-100%);
    }
    to {
      transform: translateX(340%);
    }
  }

  @media (prefers-reduced-motion: reduce) {
    .bar span.indeterminate {
      animation: none;
      width: 100%;
      opacity: 0.4;
    }
  }

  .detail {
    font-size: 12px;
  }
</style>
