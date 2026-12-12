import { defineConfig } from "vite";
import { svelte } from "@sveltejs/vite-plugin-svelte";

// The built app is served by the Crystal server from ../www
const server = process.env.MANAGER_URL ?? "http://localhost:8540";

export default defineConfig({
  plugins: [svelte()],
  build: { outDir: "../www", emptyOutDir: true },
  server: {
    proxy: {
      "/api": { target: server, ws: true },
      "/auth": server,
      "/mcp": server,
    },
  },
});
