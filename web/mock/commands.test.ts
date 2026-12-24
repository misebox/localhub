import { expect, test } from "bun:test";
import type {
  Branch,
  Command,
  Proposal,
  Repository,
  RunWithLog,
  Trigger,
  Triggers,
} from "../src/api/types.ts";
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
  expect(refused.body.error.message).toContain("the trigger check runs test");
  await api.send("PATCH", "triggers/check", { commands: ["lint"] });
  expect((await api.send("DELETE", "commands/test")).status).toBe(200);
});

test("triggers are added, changed and deleted, and wrong ones are refused", async () => {
  const api = createApi();
  const listed = (await api.send("GET", "triggers")).body as Triggers;
  expect(listed.triggers.map((trigger) => trigger.name)).toEqual(["check", "web", "build"]);
  expect(listed.maxCount).toBe(16);
  const body: Omit<Trigger, "id"> = {
    name: "api",
    events: ["proposal", "approved"],
    branches: ["main"],
    paths: ["src/**", "!src/**/*.test.ts"],
    commands: ["test"],
    isRequired: false,
  };
  const created = (
    await api.send("POST", "triggers", { ...body, events: ["approved", "proposal"] })
  ).body as Triggers;
  expect(created.triggers.at(-1)).toEqual({ id: expect.any(Number), ...body });
  for (const wrong of [
    { ...body, name: "API" },
    { ...body, name: "x", paths: ["!src/**"] },
    { ...body, name: "x", branches: [""] },
    { ...body, name: "x", events: ["someday"] },
    { ...body, name: "x", events: ["pushed"] },
    { ...body, name: "x", events: [] },
    { ...body, name: "x", commands: [] },
  ]) {
    expect((await api.send("POST", "triggers", wrong)).status).toBe(400);
  }
  expect(
    (await api.send("POST", "triggers", { ...body, name: "x", commands: ["no"] })).status,
  ).toBe(404);
  await api.send("PATCH", "settings", { requiredTriggers: ["api"] });
  const renamed = (await api.send("PATCH", "triggers/API", { name: "Api" })).body as Triggers;
  expect(renamed.triggers.at(-1)).toMatchObject({ name: "Api", isRequired: true });
  const changed = (await api.send("PATCH", "triggers/api", { events: ["merged"] }))
    .body as Triggers;
  expect(changed.triggers.at(-1)).toMatchObject({ events: ["merged"], isRequired: false });
  const deleted = (await api.send("DELETE", "triggers/api")).body as Triggers;
  expect(deleted.triggers.map((trigger) => trigger.name)).not.toContain("api");
});

test("a required trigger that matches stops a merge until the newest commit passes", async () => {
  const api = createApi();
  await api.send("POST", "commands", { name: "broken", line: "exit 1" });
  await api.send("PATCH", "triggers/check", { commands: ["broken", "test"] });
  await api.send("PATCH", "settings", { requiredTriggers: ["check"] });
  const checked = (await api.send("POST", "proposals/118/check")).body as Proposal;
  const check = () => checked.jobs.find((job) => job.trigger === "check");
  expect(check()?.state).toBe("running");
  expect(check()?.isRequired).toBe(true);
  api.wait();
  const failed = (await api.send("GET", "proposals/118")).body as Proposal;
  const failedCheck = failed.jobs.find((job) => job.trigger === "check");
  expect(failedCheck?.state).toBe("failed");
  expect(failedCheck?.runs.map((run) => run.name)).toEqual(["broken"]);
  const blockers = failed.mergeBlockers.map((blocker) => blocker.code);
  expect(blockers).toEqual(["not_approved", "check_not_passed"]);

  await api.send("POST", "proposals/118/verdicts", {
    verdict: "approved",
    commit: failed.headCommit,
  });
  const merge = { commit: failed.headCommit, deleteBranch: false };
  const refused = await api.send("POST", "proposals/118/merge", merge);
  expect([refused.status, refused.body.error.code]).toEqual([409, "check_not_passed"]);

  // A required trigger whose paths do not match does not count.
  await api.send("PATCH", "triggers/check", { paths: ["nowhere/**"] });
  const merged = (await api.send("POST", "proposals/118/merge", merge)).body as Proposal;
  expect([merged.state, merged.isMerged]).toEqual(["closed", true]);
  const build = merged.jobs.find((job) => job.trigger === "build");
  expect([build?.event, build?.runs.map((run) => run.name)]).toEqual(["merged", ["build"]]);
  const triggers = (await api.send("GET", "triggers")).body as Triggers;
  expect(triggers.baseJobs.map((job) => [job.trigger, job.proposal])).toEqual([["build", 118]]);
});

test("a run of a trigger has its name, and a closed proposal runs the triggers on closed", async () => {
  const api = createApi();
  await api.send("POST", "triggers", { name: "bye", events: ["closed"], commands: ["test"] });
  const closed = (await api.send("PUT", "proposals/118/state", { state: "closed" }))
    .body as Proposal;
  const bye = closed.jobs.find((job) => job.trigger === "bye");
  expect(bye?.event).toBe("closed");
  const run = (await api.send("GET", `runs/${bye?.runs[0]?.id}`)).body as RunWithLog;
  expect([run.origin, run.trigger, run.proposal]).toEqual(["trigger", "bye", 118]);
  expect((await api.send("POST", "proposals/118/check")).status).toBe(409);
});

test("deleting an open proposal runs the triggers on closed", async () => {
  const api = createApi();
  await api.send("POST", "triggers", { name: "bye", events: ["closed"], commands: ["test"] });
  const { branches } = (await api.send("GET", "branches")).body as { branches: Branch[] };
  const free = branches.find(({ issue, proposal }) => issue !== null && proposal === null);
  const made = (await api.send("POST", "proposals", { branch: free?.name })).body as Proposal;
  const deleted = (await api.send("DELETE", `proposals/${made.id}`)).body as Proposal;
  expect(deleted.isDeleted).toBe(true);
  expect(deleted.jobs.some((job) => job.trigger === "bye")).toBe(true);
});

test("the merge settings choose the required triggers among those on proposal", async () => {
  const api = createApi();
  const set = (requiredTriggers: unknown) => api.send("PATCH", "settings", { requiredTriggers });
  const chosen = (await set(["WEB", "check"])).body as Repository;
  expect(chosen.settings.requiredTriggers).toEqual(["check", "web"]);
  for (const wrong of [["nothing"], ["build"]]) expect((await set(wrong)).status).toBe(400);
  const { triggers } = (await api.send("GET", "triggers")).body as Triggers;
  expect(triggers.map((trigger) => trigger.isRequired)).toEqual([true, true, false]);
  const cleared = (await set([])).body as Repository;
  expect(cleared.settings.requiredTriggers).toEqual([]);
});

test("a trigger with two events keeps the newest job of each", async () => {
  const api = createApi();
  const events = ["proposal", "approved"];
  await api.send("POST", "triggers", { name: "both", events, commands: ["test"] });
  const checked = (await api.send("POST", "proposals/118/check")).body as Proposal;
  api.wait();
  await api.send("POST", "proposals/118/verdicts", {
    verdict: "approved",
    commit: checked.headCommit,
  });
  const approved = (await api.send("GET", "proposals/118")).body as Proposal;
  const jobs = approved.jobs.filter((job) => job.trigger === "both");
  expect(jobs.map((job) => [job.event, job.state])).toEqual([
    ["proposal", "succeeded"],
    ["approved", "running"],
  ]);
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
