import { api, socketUrl, ApiError } from "./api";
import type { BackupsState, BridgeStatus, UpdatesState, User } from "./types";

// The signed in user and every bridge's live status

class AppState {
  user = $state<User | null>(null);
  loaded = $state(false);
  bridges = $state<Record<string, BridgeStatus>>({});
  updates = $state<UpdatesState | null>(null);
  backups = $state<BackupsState | null>(null);
  connected = $state(false);
  #socket: WebSocket | null = null;
  #retry = 1000;
  // true while the manager updates itself, the page reloads when it's back
  #restarting = false;

  // signed in, but waiting for an admin to let them in
  get pending(): boolean {
    return this.user?.role === "pending";
  }

  get admin(): boolean {
    return this.user?.role === "admin";
  }

  // bridges with an update waiting
  get updatable(): BridgeStatus[] {
    return this.bridgeList.filter((bridge) => bridge.update?.available);
  }

  get bridgeList(): BridgeStatus[] {
    return Object.values(this.bridges).sort((a, b) => a.title.localeCompare(b.title));
  }

  async load(): Promise<void> {
    try {
      this.user = await api.get<User>("/api/users/current");
      // nothing else answers until an admin lets them in
      if (this.user.role === "pending") return;
      const bridges = await api.get<BridgeStatus[]>("/api/bridges");
      this.bridges = Object.fromEntries(bridges.map((bridge) => [bridge.id, bridge]));
      this.updates = await api.get<UpdatesState>("/api/updates");
      this.backups = await api.get<BackupsState>("/api/backups");
      this.listen();
    } catch (error) {
      if (!(error instanceof ApiError && error.status === 401)) throw error;
      this.user = null;
    } finally {
      this.loaded = true;
    }
  }

  update(bridge: BridgeStatus): void {
    this.bridges[bridge.id] = bridge;
  }

  remove(id: string): void {
    delete this.bridges[id];
  }

  // live status over a WebSocket, reconnecting with a growing delay
  listen(): void {
    if (this.#socket) return;
    const socket = new WebSocket(socketUrl("/api/events"));
    this.#socket = socket;
    socket.onopen = () => {
      // the manager that answers after an update serves a newer app
      if (this.#restarting) return location.reload();
      this.connected = true;
      this.#retry = 1000;
    };
    socket.onmessage = (event) => {
      const message = JSON.parse(event.data);
      if (message.type === "bridge") this.update(message.data);
      if (message.type === "removed") this.remove(message.data.id);
      if (message.type === "updates") {
        this.updates = message.data;
        this.#restarting = !!message.data.manager?.progress;
      }
      if (message.type === "backups") this.backups = message.data;
    };
    socket.onclose = () => {
      this.connected = false;
      this.#socket = null;
      if (!this.user) return;
      // an updating manager is back within seconds, don't wait long for it
      setTimeout(() => this.listen(), this.#restarting ? 2000 : this.#retry);
      this.#retry = Math.min(this.#retry * 2, 30000);
    };
  }

  async signOut(): Promise<void> {
    await api.post("/auth/sign_out");
    this.user = null;
    this.#socket?.close();
    location.hash = "#/sign-in";
  }
}

export const app = new AppState();
