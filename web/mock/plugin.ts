import type { Plugin } from "vite";
import { handleApi } from "./api.ts";

/** Answers `/api/` in `vite dev` with the mock data. */
export function mockApi(): Plugin {
  return {
    name: "mock-api",
    apply: "serve",
    configureServer(server) {
      server.middlewares.use((req, res, next) => {
        const url = new URL(req.url ?? "/", "http://localhost");
        if (!url.pathname.startsWith("/api/")) return next();
        const { status, body } = handleApi(req.method ?? "GET", url);
        res.writeHead(status, { "Content-Type": "application/json" });
        res.end(JSON.stringify(body));
      });
    },
  };
}
