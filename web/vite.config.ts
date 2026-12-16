import solid from "@solidjs/vite-plugin";
import { defineConfig } from "vite";
import { mockApi } from "./mock/plugin.ts";

export default defineConfig({
  plugins: [solid(), mockApi()],
  resolve: { alias: { "@": new URL("./src", import.meta.url).pathname } },
  build: {
    // `lh` has these files in its binary, under fixed names.
    rolldownOptions: {
      output: {
        codeSplitting: false,
        entryFileNames: "app.js",
        assetFileNames: "app[extname]",
      },
    },
  },
});
