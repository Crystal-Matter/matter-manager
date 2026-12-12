import { api, socketUrl, ApiError } from "./api";
import type { BridgeStatus, User } from "./types";

// The signed in user and every bridge's live status

class AppState {
  user = $state<User | null>(null);
  loaded = $state(false);
  bridges = $state<Record<string, BridgeStatus>>({});
  connected = $state(false);
  #socket: WebSocket | null = null;
  #retry = 1000;

  get admin(): boolean {
    return this.user?.role === "admin";
  }

  get bridgeList(): BridgeStatus[] {
    return Object.values(this.bridges).sort((a, b) => a.title.localeCompare(b.title));
  }

  async load(): Promise<void> {
    try {
      this.user = await api.get<User>("/api/users/current");
      const bridges = await api.get<BridgeStatus[]>("/api/bridges");
      this.bridges = Object.fromEntries(bridges.map((bridge) => [bridge.id, bridge]));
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
      this.connected = true;
      this.#retry = 1000;
    };
    socket.onmessage = (event) => {
      const message = JSON.parse(event.data);
      if (message.type === "bridge") this.update(message.data);
      if (message.type === "removed") this.remove(message.data.id);
    };
    socket.onclose = () => {
      this.connected = false;
      this.#socket = null;
      if (!this.user) return;
      setTimeout(() => this.listen(), this.#retry);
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
