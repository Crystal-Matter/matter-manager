// Shapes returned by the matter-manager API

export type Role = "admin" | "viewer" | "pending";

export interface User {
  id: number;
  provider: string;
  uid: string;
  name: string;
  email: string | null;
  image: string | null;
  role: Role;
  created_at: number;
  last_seen_at: number;
  // asked for a code from their authenticator app at sign in
  two_factor: boolean;
}

export interface ApiToken {
  id: number;
  user_id: number;
  name: string;
  created_at: number;
  last_used_at: number | null;
}

export interface ContainerStatus {
  id: string;
  name: string;
  image: string;
  state: string;
  running: boolean;
  restart_count: number;
  started_at: string | null;
  health: string | null;
  error: string | null;
  image_id?: string;
}

export interface Admin {
  fabric_index: number;
  vendor_id: number;
  label: string;
  controller: string | null;
  manager: boolean;
}

export interface Pairing {
  manual_code: string;
  qr_payload: string;
  qr_svg: string;
  expires_at: number;
}

export interface MatterStatus {
  node_id: string;
  commissioned: boolean;
  connected: boolean;
  error: string | null;
  updated_at: number | null;
  vendor_name: string | null;
  product_name: string | null;
  software_version: string | null;
  admins: Admin[];
  pairing_window_open: boolean;
}

export interface BridgeStatus {
  id: string;
  title: string;
  description: string | null;
  repository: string;
  branch: string | null;
  image: string | null;
  port: number;
  configured: boolean;
  config_errors: string[];
  manifest_error: string | null;
  operation: string | null;
  operation_error: string | null;
  container: ContainerStatus | null;
  matter: MatterStatus;
  pairing: Pairing | null;
  devices: { total: number; responding: number };
  // left out before the first update check
  update?: UpdateStatus;
  // only while an update runs
  progress?: UpdateProgress;
}

export interface UpdateStatus {
  available: boolean;
  reasons: string[];
  current_digest?: string;
  latest_digest?: string;
  error?: string;
  checked_at?: number;
}

export interface UpdateProgress {
  step: string;
  percent?: number;
  detail?: string;
}

export interface UpdatesState {
  auto_update: string | null;
  next_update: number | null;
  // whether auto-update also updates the manager itself
  auto_update_manager: boolean;
  check_interval: number;
  last_check: number | null;
  next_check: number | null;
  time_zone: string;
  checking: boolean;
  updating: boolean;
  manager: ManagerUpdate;
}

// whether the manager itself has an update. It updates itself when compose
// started it, and the commands update it by hand on the server
export interface ManagerUpdate {
  version: string;
  image: string | null;
  directory: string | null;
  update: UpdateStatus | null;
  can_update: boolean;
  // while an update runs, until the manager restarts
  progress: UpdateProgress | null;
  // why the last update didn't finish
  error: string | null;
  commands: string[];
}

export interface Backup {
  name: string;
  created_at: number;
  kind: "manual" | "automatic" | "uploaded" | "before-restore";
  size: number;
}

export interface BackupsState {
  backups: Backup[];
  schedule: string | null;
  keep: number;
  next_backup: number | null;
  time_zone: string;
  includes_settings: boolean;
  creating: boolean;
  restoring: boolean;
  last_error: string | null;
}

export interface Thermostat {
  local_temperature: number | null;
  outdoor_temperature: number | null;
  system_mode: string | null;
  modes: string[];
  cooling_setpoint: number | null;
  heating_setpoint: number | null;
  min_setpoint: number | null;
  max_setpoint: number | null;
}

export interface Fan {
  mode: string | null;
  modes: string[];
  percent: number | null;
  speed_max: number | null;
  rock_support: number | null;
  rock_setting: number | null;
}

// a semantic tag from the endpoint's Matter Descriptor
export interface Tag {
  manufacturer: number | null;
  namespace: number;
  tag: number;
  label: string | null;
}

export interface Cell {
  endpoint: number;
  row: number;
  column: number;
}

// where a device's controls go: from the bridge's tags, arranged in the
// manager, or in order
export interface Layout {
  source: "tags" | "custom" | "auto";
  columns: number;
  rows: number;
  cells: Cell[];
}

export interface Device {
  endpoint: number;
  name: string;
  unique_id: string | null;
  types: string[];
  type_ids: number[];
  reachable: boolean | null;
  on_off: boolean | null;
  level: { current: number | null; min: number; max: number } | null;
  thermostat: Thermostat | null;
  fan: Fan | null;
  temperature: number | null;
  humidity: number | null;
  occupancy: boolean | null;
  contact: boolean | null;
  battery: { percent: number | null; level: "ok" | "warning" | "critical" } | null;
  media: { state: "playing" | "paused" | "stopped" | "buffering" | null } | null;
  keypad: { navigation: boolean; location: boolean; numbers: boolean } | null;
  button: { pressed: boolean; last_pressed: number | null } | null;
  tags: Tag[];
  parts: number[];
  // labelled parts, each sent commands on its own endpoint
  controls: Device[];
  layout: Layout | null;
}

export interface EnvSetting {
  name: string;
  description: string | null;
  secret: boolean;
  required: boolean;
  default: string | null;
}

export interface ConfigDocument {
  file: string | null;
  yaml: string | null;
  values: unknown;
  schema: JSONSchema | null;
  env: Record<string, string>;
  env_settings: EnvSetting[];
  example: boolean;
  problems: string[];
}

export interface JSONSchema {
  type?: string | string[];
  title?: string;
  description?: string;
  properties?: Record<string, JSONSchema>;
  required?: string[];
  items?: JSONSchema;
  enum?: unknown[];
  default?: unknown;
  minimum?: number;
  maximum?: number;
  pattern?: string;
  "x-secret"?: boolean;
}

export interface LogLine {
  stream: string;
  time: string | null;
  text: string;
}
