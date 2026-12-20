import type { BridgeStatus } from "./types";

// The state a bridge's pilot lamp shows
export type LampState = "on" | "warn" | "pairing" | "off" | "fault";

export function bridgeLamp(bridge: BridgeStatus): LampState {
  if (bridge.operation) return "warn";
  if (!bridge.container?.running) return bridge.container?.state === "restarting" ? "fault" : "off";
  if (bridge.matter.pairing_window_open || bridge.pairing) return "pairing";
  if (bridge.matter.error) return "fault";
  if (bridge.devices.total > 0 && bridge.devices.responding < bridge.devices.total) return "warn";
  return "on";
}

// One line saying what state a bridge is in
export function bridgeSummary(bridge: BridgeStatus): string {
  if (bridge.operation) return capitalise(bridge.operation);
  if (bridge.manifest_error) return "Manifest problem";
  if (!bridge.container) return bridge.configured ? "Not started" : "Needs configuring";
  if (!bridge.container.running) return capitalise(bridge.container.state);
  if (bridge.matter.pairing_window_open) return "Pairing window open";
  if (bridge.matter.error) return bridge.matter.commissioned ? "Not answering over Matter" : "Waiting to pair";
  if (!bridge.matter.updated_at) return "Connecting";
  return "Running";
}

export function capitalise(text: string): string {
  return text.charAt(0).toUpperCase() + text.slice(1);
}

export function since(stamp: string | null): string {
  if (!stamp) return "";
  const started = Date.parse(stamp);
  if (Number.isNaN(started) || started <= 0) return "";
  return duration(Date.now() - started);
}

export function duration(ms: number): string {
  const minutes = Math.floor(ms / 60000);
  if (minutes < 1) return "under a minute";
  if (minutes < 60) return `${minutes} min`;
  const hours = Math.floor(minutes / 60);
  if (hours < 48) return `${hours} h ${minutes % 60} min`;
  return `${Math.floor(hours / 24)} days`;
}

// how long ago a time in epoch seconds was
export function ago(seconds: number): string {
  const elapsed = Date.now() - seconds * 1000;
  return elapsed < 60000 ? "Just now" : `${duration(elapsed)} ago`;
}

export function shortRepository(url: string): string {
  return url.replace(/^https?:\/\/(www\.)?github\.com\//, "").replace(/\.git$/, "");
}

export function temperature(value: number | null | undefined): string {
  return value == null || value === undefined ? "–" : `${value.toFixed(1)}°`;
}

export const MODE_NAMES: Record<string, string> = {
  off: "Off",
  auto: "Auto",
  cool: "Cool",
  heat: "Heat",
  dry: "Dry",
  fan_only: "Fan",
  emergency_heat: "Emergency heat",
  precooling: "Precooling",
  sleep: "Sleep",
  low: "Low",
  medium: "Medium",
  high: "High",
  on: "On",
  smart: "Smart",
  playing: "Playing",
  paused: "Paused",
  stopped: "Stopped",
  buffering: "Buffering",
};

export function modeName(mode: string | null): string {
  return mode ? (MODE_NAMES[mode] ?? capitalise(mode.replace(/_/g, " "))) : "–";
}

export function formatCode(code: string): string {
  const digits = code.replace(/\D/g, "");
  return digits.length === 11 ? `${digits.slice(0, 4)}-${digits.slice(4, 7)}-${digits.slice(7)}` : code;
}
