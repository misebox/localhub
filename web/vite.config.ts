import solid from "@solidjs/vite-plugin";
import { defineConfig } from "vite";
import { mockApi } from "./mock/plugin.ts";

export default defineConfig({
  plugins: [solid(), mockApi()],
  resolve: { alias: { "@": new URL("./src", import.meta.url).pathname } },
});
