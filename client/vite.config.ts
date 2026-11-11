import react from "@vitejs/plugin-react";
import { defineConfig } from "vite";

export default defineConfig({
  plugins: [react()],
  server: {
    // Same-origin in the cluster; locally forward /api to the server on :8080.
    proxy: { "/api": "http://localhost:8080" },
  },
});
