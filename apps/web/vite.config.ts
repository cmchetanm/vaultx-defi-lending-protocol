/// <reference types="vitest/config" />
import { existsSync, readFileSync } from "node:fs";
import { resolve } from "node:path";
import react from "@vitejs/plugin-react";
import { defineConfig, loadEnv } from "vite";

// The deployment manifest written by contracts/script/Deploy.s.sol is compiled into the bundle. Choose it with
// VITE_DEPLOYMENT_MANIFEST (default: the local Anvil deployment). Missing file -> the app explains how to deploy.
export default defineConfig(({ mode }) => {
  const env = loadEnv(mode, process.cwd(), "");
  const manifestPath = resolve(env.VITE_DEPLOYMENT_MANIFEST ?? "../../contracts/deployments/31337.json");
  const manifest = existsSync(manifestPath) ? readFileSync(manifestPath, "utf8") : "null";
  const apiTarget = env.VITE_API_PROXY_TARGET ?? "http://127.0.0.1:8000";
  return {
    plugins: [react()],
    define: { __VAULTX_DEPLOYMENT__: manifest },
    // the browser calls same-origin /api; dev and preview servers forward it to the indexer API
    server: { port: 5173, strictPort: true, proxy: { "/api": apiTarget } },
    preview: { port: 4173, strictPort: true, proxy: { "/api": apiTarget } },
    // wagmi + viem + React measure ~530 kB minified (~165 kB gzip); warn only if that grows noticeably
    build: { chunkSizeWarningLimit: 600 },
    test: { environment: "jsdom", include: ["src/**/*.test.{ts,tsx}"] },
  };
});
