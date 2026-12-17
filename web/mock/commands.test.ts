import { expect, test } from "bun:test";
import type { Branch, Command, Proposal, RunWithLog, Triggers } from "../src/api/types.ts";
import { createMockApi } from "./api.ts";
import { RUN_MS } from "./commands.ts";

/** The mock with a clock that moves only when `wait` moves it. */
function createApi() {
  let time = Date.now();
  const handle = createMockApi({ clock: () => time });
  return {
    async send(method: string, path: string, body?: unknown) {
      const init = body === undefined ? { method } : { method, body: JSON.stringify(body) };
      const response = await handle(new Request(`http://localhost/api/${path}`, init));
      return { status: response.status, body: await response.json() };
    },
    /** Lets every run that has started end. */
    wait() {
      time += RUN_MS * 10;
    },
  };
}

test("a command name is unique without case and follows the rule", async () => {
  const api = createApi();
  const created = await api.send("POST", "commands", { name: "e2e", line: "bun run e2e" });
  expect((created.body as Command).name).toBe("e2e");
  for (const name of ["E2E", "a b", "-x", "list"]) {
    expect((await api.send("POST", "commands", { name, line: "true" })).status).toBe(400);
  }
  const outside = await api.send("POST", "commands", { name: "up", line: "true", dir: "../x" });
  expect(outside.status).toBe(400);
  const renamed = await api.send("PATCH", "commands/E2E", { name: "browser" });
  expect((renamed.body as Command).name).toBe("browser");
});

test("a run ends with its log, and a cancelled run stops", async () => {
  const api = createApi();
  const started = await api.send("POST", "commands/test/runs", {});
  const run = started.body as RunWithLog;
  expect([run.state, run.origin, run.branch]).toEqual(["running", "shortcut", "main"]);
  api.wait();
  const ended = (await api.send("GET", `runs/${run.id}`)).body as RunWithLog;
  expect(ended.state).toBe("succeeded");
  expect(ended.log).toContain("$ bun test");

  const other = (await api.send("POST", "commands/lint/runs", { branch: "main" }))
    .body as RunWithLog;
  const cancelled = (await api.send("POST", `runs/${other.id}/cancel`)).body as RunWithLog;
  expect([cancelled.origin, cancelled.state]).toEqual(["branch", "cancelled"]);
});

test("a command that a trigger runs cannot be deleted", async () => {
  const api = createApi();
  const refused = await api.send("DELETE", "commands/test");
  expect([refused.status, refused.body.error.code]).toEqual([409, "command_in_use"]);
  await api.send("PUT", "triggers/proposal-check", { commands: ["lint"] });
  expect((await api.send("DELETE", "commands/test")).status).toBe(200);
});

test("a required check stops a merge until the newest commit passes, then After Merge runs", async () => {
  const api = createApi();
  await api.send("PUT", "triggers/proposal-check", {
    commands: ["test", "lint"],
    isRequired: true,
  });
  await api.send("POST", "commands", { name: "broken", line: "exit 1" });
  await api.send("PUT", "triggers/proposal-check", { commands: ["broken", "test"] });
  const checked = (await api.send("POST", "proposals/118/check")).body as Proposal;
  expect(checked.check?.state).toBe("running");
  api.wait();
  const failed = (await api.send("GET", "items/118")).body as Proposal;
  expect(failed.check?.state).toBe("failed");
  expect(failed.check?.runs.map((run) => run.name)).toEqual(["broken"]);

  await api.send("POST", "proposals/118/verdicts", {
    verdict: "approved",
    commit: failed.headCommit,
  });
  const merge = { commit: failed.headCommit, deleteBranch: false };
  const refused = await api.send("POST", "proposals/118/merge", merge);
  expect([refused.status, refused.body.error.code]).toEqual([409, "check_not_passed"]);

  await api.send("PUT", "triggers/proposal-check", { commands: ["test"] });
  await api.send("POST", "proposals/118/check");
  api.wait();
  const merged = (await api.send("POST", "proposals/118/merge", merge)).body as Proposal;
  expect(merged.state).toBe("merged");
  expect(merged.afterMerge?.runs.map((run) => run.name)).toEqual(["build"]);
  const triggers = (await api.send("GET", "triggers")).body as Triggers;
  expect(triggers.afterMerge.latest?.proposal).toBe(118);
});

test("a branch is deleted only when it is merged and not the base", async () => {
  const api = createApi();
  const { branches } = (await api.send("GET", "branches")).body as { branches: Branch[] };
  const main = branches.find((branch) => branch.isBase);
  expect(main?.deleteBlocker).toBe("it is the base branch");
  const open = branches.find((branch) => branch.proposal !== null);
  expect(open?.deleteBlocker).toBe(`#${open?.proposal} is open on it`);
  expect((await api.send("DELETE", "branches?name=main")).status).toBe(409);
  const free = branches.find((branch) => branch.deleteBlocker === null);
  if (free) expect((await api.send("DELETE", `branches?name=${free.name}`)).status).toBe(200);
});
