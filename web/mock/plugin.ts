import { readFileSync } from "node:fs";
import { Readable } from "node:stream";
import type { IncomingMessage, ServerResponse } from "node:http";
import type { Plugin } from "vite";
import { createMockServer } from "./projects.ts";

/** The frame that draws Mermaid diagrams, as `lh serve` has it. */
const MERMAID_FRAME: Record<string, { file: string; type: string } | undefined> = {
  "/mermaid.html": { file: "../../src/resources/mermaid.html", type: "text/html" },
  "/mermaid.js": { file: "../../src/resources/mermaid.js", type: "text/javascript" },
};

/** Answers `/api/` and the attached files in `vite dev` with the mock data of two projects. */
export function mockApi(): Plugin {
  return {
    name: "mock-api",
    apply: "serve",
    configureServer(server) {
      const handle = createMockServer();
      const answer = async (req: IncomingMessage, res: ServerResponse) => {
        const response = await handle(await toRequest(req));
        res.writeHead(response.status, Object.fromEntries(response.headers));
        res.end(new Uint8Array(await response.arrayBuffer()));
      };
      server.middlewares.use((req, res, next) => {
        const frame = MERMAID_FRAME[req.url ?? ""];
        if (frame) {
          res.writeHead(200, { "content-type": frame.type });
          res.end(readFileSync(new URL(frame.file, import.meta.url)));
          return;
        }
        if (!/^\/(api\/|projects\/[^/]+\/files\/)/.test(req.url ?? "")) return next();
        answer(req, res).catch(next);
      });
    },
  };
}

async function toRequest(req: IncomingMessage): Promise<Request> {
  const url = new URL(req.url ?? "/", "http://localhost");
  const method = req.method ?? "GET";
  const headers = { "Content-Type": req.headers["content-type"] ?? "application/octet-stream" };
  if (method === "GET") return new Request(url, { headers });
  return new Request(url, {
    method,
    headers,
    body: Buffer.concat(await Readable.from(req).toArray()),
  });
}
