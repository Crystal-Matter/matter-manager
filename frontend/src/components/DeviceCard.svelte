<script lang="ts">
  import { Bell, Minus, Plus, Power } from "@lucide/svelte";
  import { api } from "../lib/api";
  import { app } from "../lib/state.svelte";
  import type { BridgeStatus, Device } from "../lib/types";
  import { ago, modeName, temperature } from "../lib/format";
  import Lamp from "./Lamp.svelte";
  import Dial from "./Dial.svelte";
  import Remote from "./Remote.svelte";
  import ControlGrid from "./ControlGrid.svelte";

  let { bridge, device, onchange }: { bridge: BridgeStatus; device: Device; onchange: (device: Device) => void } = $props();

  let pending = $state(false);
  let error = $state<string | null>(null);

  const thermostat = $derived(device.thermostat);
  const fan = $derived(device.fan);
  const mode = $derived(thermostat?.system_mode ?? null);
  const setpoint = $derived(
    thermostat ? (mode === "heat" ? thermostat.heating_setpoint : (thermostat.cooling_setpoint ?? thermostat.heating_setpoint)) : null,
  );
  const lamp = $derived(device.reachable === false ? "fault" : "on");
  const disabled = $derived(!app.admin || pending || device.reachable === false);

  const kind = $derived(
    device.types.join(" · ") || (device.controls.length ? `${device.controls.length} controls` : "Device"),
  );
  const pressed = $derived(device.button?.last_pressed ?? null);

  // commands go out one at a time and in order, so the keys of a remote can be
  // pressed quickly. *endpoint* is one of the device's controls.
  let queue: Promise<void> = Promise.resolve();
  let waiting = 0;

  function send(action: string, value?: unknown, endpoint: number = device.endpoint) {
    const url = `/api/bridges/${encodeURIComponent(bridge.id)}/devices/${endpoint}/command`;
    // a key is momentary, there's nothing to wait for before the next one
    const hold = action !== "key";
    if (hold) pending = true;
    waiting++;
    error = null;
    queue = queue.then(async () => {
      try {
        const updated = await api.post<Device>(url, value === undefined ? { action } : { action, value });
        // only the last answer is current
        if (waiting === 1) onchange(updated);
      } catch (failure) {
        error = (failure as Error).message;
      } finally {
        waiting--;
        if (waiting === 0) pending = false;
      }
    });
  }

  function nudge(step: number) {
    if (!thermostat || setpoint == null) return;
    const min = thermostat.min_setpoint ?? 10;
    const max = thermostat.max_setpoint ?? 32;
    const target = Math.min(max, Math.max(min, Math.round((setpoint + step) * 2) / 2));
    send(mode === "heat" ? "heating_setpoint" : "cooling_setpoint", target);
  }

  const ROCK = [
    { value: 0, name: "Off" },
    { value: 2, name: "Up/down" },
    { value: 1, name: "Left/right" },
    { value: 3, name: "Both" },
  ];
  const rockOptions = $derived(ROCK.filter((option) => (option.value & ~(fan?.rock_support ?? 0)) === 0));
</script>

<article class="device card" class:offline={device.reachable === false}>
  <header class="head">
    <Lamp state={lamp} label={device.reachable === false ? "Not responding" : "Responding"} />
    <div class="names">
      <h2>{device.name}</h2>
      <p class="meta">{kind} · ep {device.endpoint}</p>
    </div>
    {#if device.on_off != null}
      <button
        class="power"
        class:on={device.on_off}
        aria-pressed={device.on_off}
        title={device.on_off ? "Turn off" : "Turn on"}
        {disabled}
        onclick={() => send(device.on_off ? "off" : "on")}
      >
        <Power size={16} strokeWidth={1.5} />
      </button>
    {/if}
  </header>

  {#if device.reachable === false}
    <p class="secondary">The bridge can't reach this device</p>
  {/if}

  {#if thermostat}
    <div class="climate">
      <Dial
        room={thermostat.local_temperature}
        target={mode === "off" || mode === "fan_only" || mode === "dry" ? null : setpoint}
        min={thermostat.min_setpoint ?? 10}
        max={thermostat.max_setpoint ?? 32}
        {mode}
      />
      <div class="readings">
        <div>
          <span class="label">Room</span>
          <span class="value num">{temperature(thermostat.local_temperature)}</span>
        </div>
        {#if thermostat.outdoor_temperature != null}
          <div>
            <span class="label">Outside</span>
            <span class="value num">{temperature(thermostat.outdoor_temperature)}</span>
          </div>
        {/if}
        <div>
          <span class="label">Set to</span>
          <div class="stepper">
            <button class="icon small" aria-label="Lower set point" disabled={disabled || setpoint == null} onclick={() => nudge(-0.5)}>
              <Minus size={16} strokeWidth={1.5} />
            </button>
            <span class="value num">{temperature(setpoint)}</span>
            <button class="icon small" aria-label="Raise set point" disabled={disabled || setpoint == null} onclick={() => nudge(0.5)}>
              <Plus size={16} strokeWidth={1.5} />
            </button>
          </div>
        </div>
      </div>
    </div>

    <div class="row">
      <span class="label">Mode</span>
      <div class="segments" role="radiogroup" aria-label="Mode">
        {#each thermostat.modes as option (option)}
          <button
            role="radio"
            aria-checked={mode === option}
            class:selected={mode === option}
            {disabled}
            onclick={() => send("system_mode", option)}>{modeName(option)}</button
          >
        {/each}
      </div>
    </div>
  {/if}

  {#if fan}
    <div class="row">
      <span class="label">Fan</span>
      <div class="segments" role="radiogroup" aria-label="Fan speed">
        {#each fan.modes.filter((option) => option !== "off" || !thermostat) as option (option)}
          <button
            role="radio"
            aria-checked={fan.mode === option}
            class:selected={fan.mode === option}
            {disabled}
            onclick={() => send("fan_mode", option)}>{modeName(option)}</button
          >
        {/each}
      </div>
    </div>
    {#if fan.percent != null}
      <div class="row">
        <span class="label">Speed</span>
        <input
          type="range"
          min="0"
          max="100"
          step={fan.speed_max ? 100 / fan.speed_max : 1}
          value={fan.percent}
          {disabled}
          onchange={(event) => send("fan_percent", Number((event.currentTarget as HTMLInputElement).value))}
        />
        <span class="meta num width">{fan.percent}%</span>
      </div>
    {/if}
    {#if (fan.rock_support ?? 0) > 0}
      <div class="row">
        <span class="label">Swing</span>
        <div class="segments" role="radiogroup" aria-label="Swing">
          {#each rockOptions as option (option.value)}
            <button
              role="radio"
              aria-checked={(fan.rock_setting ?? 0) === option.value}
              class:selected={(fan.rock_setting ?? 0) === option.value}
              {disabled}
              onclick={() => send("rock", option.value)}>{option.name}</button
            >
          {/each}
        </div>
      </div>
    {/if}
  {/if}

  {#if device.level}
    <div class="row">
      <span class="label">Level</span>
      <input
        type="range"
        min="0"
        max="100"
        value={device.level.current == null ? 0 : Math.round(((device.level.current - device.level.min) * 100) / Math.max(1, device.level.max - device.level.min))}
        {disabled}
        onchange={(event) => send("level", Number((event.currentTarget as HTMLInputElement).value))}
      />
    </div>
  {/if}

  {#if device.media || device.keypad}
    <Remote {device} {disabled} {send} />
  {/if}

  {#if device.button}
    <div class="bell" class:ringing={device.button.pressed}>
      <span class="chime"><Bell size={16} strokeWidth={1.5} /></span>
      <div class="reading">
        <span class="label">Last pressed</span>
        <span class="value num">{device.button.pressed ? "Now" : pressed == null ? "No recent press" : ago(pressed)}</span>
      </div>
      {#if pressed != null}
        <span class="meta">{new Date(pressed * 1000).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" })}</span>
      {/if}
    </div>
  {/if}

  {#if device.temperature != null || device.humidity != null || device.occupancy != null || device.contact != null || device.battery}
    <div class="sensors">
      {#if device.temperature != null}
        <div class="reading"><span class="label">Temperature</span><span class="value num">{temperature(device.temperature)}</span></div>
      {/if}
      {#if device.humidity != null}
        <div class="reading"><span class="label">Humidity</span><span class="value num">{device.humidity.toFixed(0)}%</span></div>
      {/if}
      {#if device.occupancy != null}
        <div class="reading"><span class="label">Motion</span><span class="value" class:alert={device.occupancy}>{device.occupancy ? "Detected" : "Clear"}</span></div>
      {/if}
      {#if device.contact != null}
        <div class="reading"><span class="label">Contact</span><span class="value">{device.contact ? "Closed" : "Open"}</span></div>
      {/if}
      {#if device.battery}
        <div class="reading">
          <span class="label">Battery</span>
          <span class="value num" class:low={device.battery.level !== "ok"}>
            {device.battery.percent == null ? (device.battery.level === "ok" ? "OK" : "Low") : `${Math.round(device.battery.percent)}%`}
          </span>
        </div>
      {/if}
    </div>
  {/if}

  {#if device.controls.length}
    <ControlGrid {bridge} {device} {disabled} {send} {onchange} />
  {/if}

  {#if error}<p class="error">{error}</p>{/if}
</article>

<style>
  .device {
    display: grid;
    align-content: start;
    gap: 16px;
    padding: 20px;
  }

  .device.offline {
    opacity: 0.72;
  }

  .head {
    display: flex;
    align-items: center;
    gap: 12px;
  }

  .names {
    flex: 1;
    min-width: 0;
    display: grid;
    gap: 2px;
  }

  .names h2 {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }

  .power {
    width: 36px;
    height: 36px;
    padding: 0;
    border-radius: 50%;
    color: var(--muted);
  }

  .power.on {
    color: var(--on-accent);
    background: var(--accent);
    border-color: transparent;
  }

  .power.on:hover:not(:disabled) {
    background: color-mix(in srgb, var(--accent) 88%, white);
  }

  .climate {
    display: grid;
    grid-template-columns: 144px 1fr;
    align-items: center;
    gap: 20px;
  }

  .readings {
    display: grid;
    gap: 12px;
  }

  .readings > div {
    display: grid;
    gap: 2px;
  }

  .label {
    font-size: 12px;
    line-height: 16px;
    color: var(--muted);
  }

  .value {
    font-size: 20px;
    line-height: 28px;
    font-weight: 500;
  }

  .stepper {
    display: flex;
    align-items: center;
    gap: 8px;
  }

  .stepper .value {
    min-width: 64px;
    text-align: center;
  }

  .row {
    display: grid;
    grid-template-columns: 56px minmax(0, 1fr) auto;
    align-items: center;
    gap: 12px;
  }

  .row .segments,
  .row input[type="range"] {
    grid-column: 2 / 4;
  }

  .row input[type="range"] + .width {
    grid-column: 3;
  }

  .row:has(.width) input[type="range"] {
    grid-column: 2;
  }

  .width {
    min-width: 40px;
    text-align: right;
  }

  .segments {
    display: flex;
    flex-wrap: wrap;
    gap: 2px;
    padding: 2px;
    border-radius: 10px;
    background: var(--bg-deep);
    border: 1px solid var(--line);
  }

  .segments button {
    flex: 1 1 auto;
    height: 28px;
    padding: 0 10px;
    border-radius: 8px;
    border-color: transparent;
    background: transparent;
    box-shadow: none;
    color: var(--text-2);
    font-size: 13px;
    font-weight: 400;
  }

  .segments button:hover:not(:disabled) {
    background: var(--raised);
    color: var(--text);
  }

  .segments button.selected {
    background: var(--raised-2);
    color: var(--text);
    box-shadow: var(--highlight);
    font-weight: 500;
  }

  input[type="range"] {
    height: 20px;
    padding: 0;
    border: 0;
    background: transparent;
    accent-color: var(--accent);
  }

  .sensors {
    display: flex;
    flex-wrap: wrap;
    gap: 12px 32px;
  }

  .reading {
    display: grid;
    gap: 2px;
  }

  .value.alert {
    color: var(--accent-ink);
  }

  .value.low {
    color: var(--negative);
  }

  .bell {
    display: grid;
    grid-template-columns: auto 1fr auto;
    align-items: center;
    gap: 12px;
  }

  /* the bell push: it lights while somebody is at the door */
  .chime {
    display: grid;
    place-items: center;
    width: 40px;
    height: 40px;
    border-radius: 50%;
    border: 1px solid var(--line);
    background: var(--raised);
    box-shadow: var(--highlight);
    color: var(--muted);
    transition:
      background-color var(--medium) var(--ease),
      color var(--medium) var(--ease);
  }

  .ringing .chime {
    color: var(--on-accent);
    background: var(--accent);
    border-color: transparent;
  }

  .error {
    font-size: 13px;
    color: var(--negative);
  }
</style>
