// Hash routes, so the server only needs to serve index.html at /

export interface Route {
  name: "bridges" | "bridge" | "add" | "people" | "tokens" | "two-factor" | "updates" | "backups" | "sign-in" | "not-found";
  params: Record<string, string>;
  query: URLSearchParams;
}

function parse(): Route {
  const hash = location.hash.replace(/^#/, "") || "/";
  const [path, search = ""] = hash.split("?");
  const query = new URLSearchParams(search);
  const parts = path.split("/").filter(Boolean);
  if (parts.length === 0) return { name: "bridges", params: {}, query };
  if (parts[0] === "bridges" && parts[1] === "add") return { name: "add", params: {}, query };
  if (parts[0] === "bridges" && parts[1]) {
    return { name: "bridge", params: { id: decodeURIComponent(parts[1]), tab: parts[2] ?? "devices" }, query };
  }
  if (parts[0] === "updates") return { name: "updates", params: {}, query };
  if (parts[0] === "backups") return { name: "backups", params: {}, query };
  if (parts[0] === "people") return { name: "people", params: {}, query };
  if (parts[0] === "tokens") return { name: "tokens", params: {}, query };
  if (parts[0] === "two-factor") return { name: "two-factor", params: {}, query };
  if (parts[0] === "sign-in") return { name: "sign-in", params: {}, query };
  return { name: "not-found", params: {}, query };
}

class Router {
  route = $state<Route>(parse());

  constructor() {
    addEventListener("hashchange", () => (this.route = parse()));
  }

  go(path: string): void {
    location.hash = `#${path}`;
  }
}

export const router = new Router();

export function bridgePath(id: string, tab?: string): string {
  return `#/bridges/${encodeURIComponent(id)}${tab ? `/${tab}` : ""}`;
}
