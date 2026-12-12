<script lang="ts">
  // A thermostat dial: a scale of ticks across the set point range, the room
  // temperature as a neutral needle and the set point as the amber marker, joined
  // by an arc showing which way the unit is pulling the room
  let {
    room,
    target,
    min,
    max,
    mode,
  }: { room: number | null; target: number | null; min: number; max: number; mode: string | null } = $props();

  const START = 135; // degrees, clockwise from 3 o'clock
  const SWEEP = 270;
  const R = 60;
  const C = 72;

  function angle(value: number): number {
    const clamped = Math.min(max, Math.max(min, value));
    return START + ((clamped - min) / Math.max(1, max - min)) * SWEEP;
  }

  function point(degrees: number, radius: number): [number, number] {
    const radians = (degrees * Math.PI) / 180;
    return [C + radius * Math.cos(radians), C + radius * Math.sin(radians)];
  }

  function arc(from: number, to: number, radius: number): string {
    const [x1, y1] = point(from, radius);
    const [x2, y2] = point(to, radius);
    const large = to - from > 180 ? 1 : 0;
    return `M ${x1} ${y1} A ${radius} ${radius} 0 ${large} 1 ${x2} ${y2}`;
  }

  const ticks = $derived(
    Array.from({ length: Math.round(max - min) + 1 }, (_, index) => {
      const value = min + index;
      const degrees = angle(value);
      const major = value % 5 === 0;
      const [x1, y1] = point(degrees, R - (major ? 9 : 5));
      const [x2, y2] = point(degrees, R);
      return { x1, y1, x2, y2, major };
    }),
  );

  const span = $derived.by(() => {
    if (room === null || target === null) return null;
    const a = angle(room);
    const b = angle(target);
    return Math.abs(a - b) < 0.5 ? null : arc(Math.min(a, b), Math.max(a, b), R + 6);
  });

  const roomPoint = $derived(room === null ? null : point(angle(room), R - 14));
  const targetPoint = $derived(target === null ? null : point(angle(target), R + 6));
</script>

<svg class="dial" viewBox="0 0 144 144" role="img" aria-label="Room {room ?? 'unknown'}°, set to {target ?? 'nothing'}°">
  <path class="track" d={arc(START, START + SWEEP, R + 6)} />
  {#each ticks as tick, index (index)}
    <line class:major={tick.major} x1={tick.x1} y1={tick.y1} x2={tick.x2} y2={tick.y2} />
  {/each}
  {#if span}
    <path class="span" class:heat={mode === "heat"} d={span} />
  {/if}
  {#if roomPoint}
    <line class="needle" x1={C} y1={C} x2={roomPoint[0]} y2={roomPoint[1]} />
    <circle class="hub" cx={C} cy={C} r="4" />
  {/if}
  {#if targetPoint}
    <circle class="target" cx={targetPoint[0]} cy={targetPoint[1]} r="5" />
  {/if}
  <text x={C} y={C + 34} class="mode">{mode === "fan_only" ? "fan" : (mode ?? "")}</text>
</svg>

<style>
  .dial {
    width: 144px;
    height: 144px;
  }

  .track {
    fill: none;
    stroke: var(--raised-2);
    stroke-width: 4;
    stroke-linecap: round;
  }

  line {
    stroke: var(--muted);
    stroke-width: 1;
    opacity: 0.5;
  }

  line.major {
    opacity: 1;
  }

  .span {
    fill: none;
    stroke: color-mix(in srgb, var(--accent) 55%, transparent);
    stroke-width: 4;
    stroke-linecap: round;
  }

  .needle {
    stroke: var(--text);
    stroke-width: 2;
    stroke-linecap: round;
    opacity: 1;
  }

  .hub {
    fill: var(--text);
  }

  .target {
    fill: var(--accent);
    stroke: var(--card);
    stroke-width: 2;
  }

  .mode {
    font-family: var(--mono);
    font-size: 11px;
    fill: var(--muted);
    text-anchor: middle;
  }
</style>
