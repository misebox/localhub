import type {
  Command,
  CommandFields,
  EnvVar,
  Job,
  JobState,
  Run,
  RunOrigin,
  RunState,
  RunWithLog,
  Trigger,
  TriggerEvent,
  TriggerFields,
  Triggers,
} from "../src/api/types.ts";
import { TRIGGER_EVENTS } from "../src/api/types.ts";
import { USER } from "./data.ts";
import { RequestError } from "./errors.ts";
import { matches, matchesAny, problemOfList } from "./glob.ts";

export const MAX_COMMANDS = 16;
export const MAX_TRIGGERS = 16;
/** How long a run of the mock runs. */
export const RUN_MS = 2000;
const NAME = /^[A-Za-z0-9][A-Za-z0-9_.-]*$/;
const RESERVED = ["list", "show", "cancel"];

type CommandRecord = Omit<Command, "triggers" | "lastRun">;

interface TriggerRecord extends Omit<Trigger, "commands"> {
  commandIds: number[];
}

interface RunRecord extends Omit<Run, "state" | "exitCode" | "finishedAt"> {
  commandId: number | null;
  jobId: number;
  /** Whether it fails when it ends. */
  willFail: boolean;
  /** Set once it ends, or when it is cancelled. */
  end: { state: RunState; exitCode: number | null; at: string } | null;
}

interface JobRecord {
  id: number;
  origin: RunOrigin;
  triggerId: number | null;
  /** The name of the trigger when it started. */
  triggerName: string | null;
  event: TriggerEvent | null;
  proposal: number | null;
  branch: string;
  /** What the branch patterns matched: the base branch of the proposal. */
  target: string;
  commit: string | null;
  createdAt: string;
  isCancelled: boolean;
  /** The commands still to run; the run of each starts when the last one succeeds. */
  queue: CommandRecord[];
}

interface Where {
  origin: RunOrigin;
  branch: string;
  commit: string;
  proposal: number | null;
}

/** An event, with what the patterns of the triggers match. */
export interface Occasion {
  event: TriggerEvent;
  proposal: number;
  branch: string;
  target: string;
  commit: string;
  /** The changed files. */
  changed: readonly string[];
}

/** Commands, their runs and the triggers. Runs take `RUN_MS` of `clock`; a line with `exit 1` fails. */
export class Commands {
  readonly commands: CommandRecord[] = [];
  readonly triggers: TriggerRecord[] = [];
  readonly runs: RunRecord[] = [];
  readonly jobs: JobRecord[] = [];
  private nextId = 1;

  constructor(private readonly clock: () => number) {}

  // ---- Commands ----

  find(name: string): CommandRecord {
    const command = this.commands.find((c) => c.name.toLowerCase() === name.toLowerCase());
    if (!command) throw new RequestError(404, "not_found", `there is no command ${name}`);
    return command;
  }

  list(): Command[] {
    return this.commands.toSorted((a, b) => a.name.localeCompare(b.name, "en")).map(this.view);
  }

  view = (command: CommandRecord): Command => ({
    ...command,
    envFiles: [...command.envFiles],
    env: command.env.map((variable) => ({ ...variable })),
    triggers: this.triggers.filter((t) => t.commandIds.includes(command.id)).map((t) => t.name),
    lastRun: this.runsOf(command)[0] ?? null,
  });

  runsOf(command: CommandRecord): Run[] {
    return this.runs
      .filter((run) => run.commandId === command.id)
      .toReversed()
      .map((run) => this.viewRun(run));
  }

  create(fields: CommandFields): Command {
    if (this.commands.length >= MAX_COMMANDS) {
      throw invalid(`a project can have ${MAX_COMMANDS} commands at most`);
    }
    const command: CommandRecord = {
      id: this.nextId++,
      name: "",
      description: "",
      line: "",
      dir: "",
      envFiles: [],
      env: [],
      isShortcut: false,
    };
    this.check({ ...command, ...fields }, null);
    Object.assign(command, fields);
    this.commands.push(command);
    return this.view(command);
  }

  edit(name: string, fields: CommandFields): Command {
    const command = this.find(name);
    this.check({ ...command, ...fields }, command);
    Object.assign(command, fields);
    for (const run of this.runs) {
      if (run.commandId === command.id) run.commandName = command.name;
    }
    return this.view(command);
  }

  delete(name: string): void {
    const command = this.find(name);
    const trigger = this.triggers.find((t) => t.commandIds.includes(command.id));
    if (trigger) {
      throw new RequestError(
        409,
        "command_in_use",
        `the trigger ${trigger.name} runs ${command.name}: take it out of ${trigger.name} first`,
      );
    }
    const isQueued = this.jobs.some((job) => job.queue.includes(command));
    if (isQueued || this.runs.some((run) => run.commandId === command.id && this.isRunning(run))) {
      throw new RequestError(409, "command_in_use", `${command.name} is running`);
    }
    this.commands.splice(this.commands.indexOf(command), 1);
    for (const run of this.runs) {
      if (run.commandId === command.id) run.commandId = null;
    }
  }

  private check(command: CommandRecord, old: CommandRecord | null): void {
    const { name, line, dir, envFiles, env } = command;
    if (!NAME.test(name) || name.length > 64 || RESERVED.includes(name.toLowerCase())) {
      throw invalid(`${name} cannot be the name of a command`);
    }
    const other = this.commands.find(
      (c) => c !== old && c.name.toLowerCase() === name.toLowerCase(),
    );
    if (other) throw invalid(`there is a command ${other.name} already`);
    if (line.trim() === "" || line.includes("\n")) throw invalid("a command is one line");
    if (/[\r\n]/.test(command.description)) throw invalid("a description is one line");
    if ([...command.description].length > 200) {
      throw invalid("a description has up to 200 characters");
    }
    for (const path of [dir, ...envFiles]) {
      if (path.startsWith("/") || path.split("/").includes("..")) {
        throw invalid(`${path} is outside the repository`);
      }
    }
    const bad = env.find((variable: EnvVar) => !/^[A-Za-z_][A-Za-z0-9_]*$/.test(variable.name));
    if (bad) throw invalid(`${bad.name} cannot be the name of a variable`);
  }

  // ---- Triggers ----

  findTrigger(name: string): TriggerRecord {
    const trigger = this.triggers.find((t) => t.name.toLowerCase() === name.toLowerCase());
    if (!trigger) throw new RequestError(404, "not_found", `there is no trigger ${name}`);
    return trigger;
  }

  /** `baseBranch` is what the jobs on the base branch are of. */
  viewTriggers(baseBranch: string): Triggers {
    const baseJobs = this.triggers
      .filter((t) => t.events.includes("merged"))
      .map((t) =>
        this.jobs.findLast(
          (job) => job.triggerId === t.id && job.event === "merged" && job.target === baseBranch,
        ),
      )
      .filter((job) => job !== undefined)
      .map((job) => this.viewJob(job));
    return { triggers: this.triggers.map(this.viewTrigger), baseJobs, maxCount: MAX_TRIGGERS };
  }

  private viewTrigger = ({ commandIds, ...rest }: TriggerRecord): Trigger => ({
    ...rest,
    events: [...rest.events],
    branches: [...rest.branches],
    paths: [...rest.paths],
    commands: commandIds.map((id) => this.commands.find((c) => c.id === id)?.name ?? ""),
  });

  createTrigger(fields: TriggerFields): void {
    if (this.triggers.length >= MAX_TRIGGERS) {
      throw invalid(`a project can have ${MAX_TRIGGERS} triggers at most`);
    }
    if (fields.name === undefined) throw invalid("a trigger needs a name");
    if (fields.events === undefined) throw invalid("a trigger needs an event");
    if (fields.commands === undefined) throw invalid("a trigger needs a command");
    const trigger: TriggerRecord = {
      id: this.nextId++,
      name: "",
      events: [],
      branches: [],
      paths: [],
      commandIds: [],
      isRequired: false,
    };
    this.applyTrigger(trigger, fields);
    this.triggers.push(trigger);
  }

  editTrigger(name: string, fields: TriggerFields): void {
    this.applyTrigger(this.findTrigger(name), fields);
  }

  /** Its running jobs go on; those that wait are cancelled. */
  deleteTrigger(name: string, at = this.stamp()): void {
    const trigger = this.findTrigger(name);
    for (const job of this.jobs) {
      if (job.triggerId === trigger.id && this.viewJob(job).state === "waiting") {
        this.cancelJob(job, at);
      }
      if (job.triggerId === trigger.id) job.triggerId = null;
    }
    this.triggers.splice(this.triggers.indexOf(trigger), 1);
  }

  private applyTrigger(trigger: TriggerRecord, fields: TriggerFields): void {
    const { name, events, branches, paths, commands } = fields;
    if (name !== undefined) {
      if (!NAME.test(name) || name.length > 64) throw invalid(`${name} cannot be a name`);
      const other = this.triggers.find(
        (t) => t !== trigger && t.name.toLowerCase() === name.toLowerCase(),
      );
      if (other) throw invalid(`there is a trigger ${other.name} already`);
    }
    const unknown = events?.find((event) => !TRIGGER_EVENTS.includes(event));
    if (unknown !== undefined) throw invalid(`there is no event ${String(unknown)}`);
    if (events !== undefined && events.length === 0) throw invalid("a trigger needs an event");
    for (const [label, patterns] of [
      ["branches", branches],
      ["paths", paths],
    ] as const) {
      const problem = patterns === undefined ? null : problemOfList(patterns);
      if (problem) throw invalid(`${label}: ${problem}`);
    }
    const ids = commands?.map((command) => this.find(command).id);
    if (ids !== undefined && ids.length === 0) throw invalid("a trigger needs a command");
    const twice = commands?.find((command, i) => commands.indexOf(command) !== i);
    if (twice !== undefined) throw invalid(`${twice} is in the commands twice`);
    const nextEvents = events ? TRIGGER_EVENTS.filter((e) => events.includes(e)) : trigger.events;
    Object.assign(trigger, {
      name: name ?? trigger.name,
      events: nextEvents,
      branches: branches ?? trigger.branches,
      paths: paths ?? trigger.paths,
      commandIds: ids ?? trigger.commandIds,
      isRequired: trigger.isRequired && nextEvents.includes("proposal"),
    });
  }

  /** Makes the triggers named the ones required to merge; each needs `proposal`. */
  require(names: readonly string[]): void {
    const chosen = names.map((name) => {
      const trigger = this.triggers.find((t) => t.name.toLowerCase() === name.toLowerCase());
      if (!trigger) throw invalid(`there is no trigger ${name}`);
      if (!trigger.events.includes("proposal")) {
        throw invalid(
          `${trigger.name} is not on proposal: only a trigger on proposal can be required`,
        );
      }
      return trigger;
    });
    for (const trigger of this.triggers) trigger.isRequired = chosen.includes(trigger);
  }

  /** The names of the triggers required to merge, in the order they were made. */
  requiredNames(): string[] {
    return this.triggers.filter((t) => t.isRequired).map((t) => t.name);
  }

  /** The triggers with the event of `occasion` whose patterns match it. */
  private matching(occasion: Occasion, candidates: readonly TriggerRecord[]): TriggerRecord[] {
    return candidates.filter(
      (t) =>
        t.events.includes(occasion.event) &&
        matches(t.branches, occasion.target) &&
        matchesAny(t.paths, occasion.changed),
    );
  }

  /**
   * Starts a job for each trigger that matches. `proposal` cancels the job of the same
   * proposal; `merged` waits for the one that runs. With `skipsDone`, a trigger that ran on
   * `proposal` on the commit already is skipped. Returns the names of the triggers.
   */
  startTriggers(occasion: Occasion, skipsDone: boolean, at = this.stamp()): string[] {
    const names: string[] = [];
    for (const trigger of this.matching(occasion, this.triggers)) {
      const mine = this.jobs.filter(
        (job) => job.triggerId === trigger.id && job.event === occasion.event,
      );
      const latest = mine.findLast((job) => job.proposal === occasion.proposal);
      if (skipsDone && occasion.event === "proposal" && latest?.commit === occasion.commit) {
        continue;
      }
      const active = mine.filter((job) => !isFinished(this.viewJob(job).state));
      let waits = false;
      for (const job of active) {
        switch (occasion.event) {
          case "proposal":
            if (job.proposal === occasion.proposal) this.cancelJob(job, at);
            break;
          case "merged":
            if (this.isWaiting(job)) this.cancelJob(job, at);
            else waits = true;
            break;
        }
      }
      const job = this.newJob(
        {
          origin: "trigger",
          branch: occasion.branch,
          commit: occasion.commit,
          proposal: occasion.proposal,
        },
        trigger.commandIds.map((id) => this.commands.find((c) => c.id === id)).filter(isDefined),
        at,
        { trigger, event: occasion.event, target: occasion.target },
      );
      if (!waits) this.next(job, at);
      names.push(trigger.name);
    }
    return names;
  }

  /** Refuses a merge unless each required trigger on `proposal` that matches passed `head`. */
  checkRequired(occasion: Occasion): void {
    const required = this.triggers.filter((t) => t.isRequired);
    for (const trigger of this.matching(occasion, required)) {
      const job = this.jobs.findLast(
        (j) =>
          j.triggerId === trigger.id && j.event === "proposal" && j.proposal === occasion.proposal,
      );
      const state = job ? this.viewJob(job).state : null;
      if (job?.commit === occasion.commit && state === "succeeded") continue;
      const why =
        job === undefined
          ? "not run"
          : job.commit !== occasion.commit
            ? "not run at the newest commit"
            : state;
      throw new RequestError(
        409,
        "check_not_passed",
        `#${occasion.proposal}: the trigger ${trigger.name} is required and is ${why}`,
      );
    }
  }

  /** The newest job of each trigger and event for a proposal, also of triggers deleted since. */
  jobsOf(proposal: number): Job[] {
    const newest = new Map<string, JobRecord>();
    for (const job of this.jobs) {
      if (job.proposal !== proposal || job.origin !== "trigger") continue;
      const trigger = job.triggerId === null ? `name:${job.triggerName}` : String(job.triggerId);
      newest.set(`${trigger} ${job.event}`, job);
    }
    return [...newest.values()].toSorted((a, b) => a.id - b.id).map((job) => this.viewJob(job));
  }

  // ---- Runs ----

  /** The time of `clock`, as the API writes times. */
  stamp(): string {
    return new Date(this.clock()).toISOString().replace(/\.\d+Z$/, "Z");
  }

  /** Runs one command. */
  start(command: CommandRecord, where: Where, at = this.stamp()): RunWithLog {
    const job = this.newJob(where, [command], at, null);
    const run = this.next(job, at);
    if (!run) throw new Error("A job of one command has a run");
    return this.viewRunWithLog(run.id);
  }

  private newJob(
    where: Where,
    queue: CommandRecord[],
    at: string,
    of: { trigger: TriggerRecord; event: TriggerEvent; target: string } | null,
  ): JobRecord {
    const job: JobRecord = {
      id: this.nextId++,
      ...where,
      triggerId: of?.trigger.id ?? null,
      triggerName: of?.trigger.name ?? null,
      event: of?.event ?? null,
      target: of?.target ?? where.branch,
      createdAt: at,
      isCancelled: false,
      queue: [...queue],
    };
    this.jobs.push(job);
    return job;
  }

  /** Starts the next command of a job. */
  private next(job: JobRecord, at: string): RunRecord | null {
    const command = job.queue.shift();
    if (!command) return null;
    const run: RunRecord = {
      id: this.nextId++,
      commandId: command.id,
      jobId: job.id,
      name: command.name,
      line: command.line,
      commandName: command.name,
      origin: job.origin,
      trigger: job.triggerName,
      branch: job.branch,
      commit: job.commit,
      proposal: job.proposal,
      author: USER,
      startedAt: at,
      willFail: /\bexit [1-9]/.test(command.line),
      end: null,
    };
    this.runs.push(run);
    return run;
  }

  /** Ends runs whose time is up, and starts the next of their jobs, or the job that waits. */
  advance(): void {
    for (const run of this.runs.filter((r) => r.end === null)) {
      const endsAt = Date.parse(run.startedAt) + RUN_MS;
      if (this.clock() < endsAt) continue;
      const at = new Date(endsAt).toISOString().replace(/\.\d+Z$/, "Z");
      run.end = run.willFail
        ? { state: "failed", exitCode: 1, at }
        : { state: "succeeded", exitCode: 0, at };
      const job = this.jobs.find((j) => j.id === run.jobId);
      if (!job) continue;
      if (!run.willFail && this.next(job, at)) continue;
      const waiting = this.jobs.find(
        (j) => j.event === "merged" && j.triggerId === job.triggerId && this.isWaiting(j),
      );
      if (job.event === "merged" && waiting) this.next(waiting, at);
    }
  }

  countEnded(): number {
    this.advance();
    return this.runs.filter((run) => run.end !== null).length;
  }

  private isRunning(run: RunRecord): boolean {
    this.advance();
    return run.end === null;
  }

  private isWaiting(job: JobRecord): boolean {
    return !job.isCancelled && !this.runs.some((run) => run.jobId === job.id);
  }

  viewRun(run: RunRecord): Run {
    this.advance();
    const { commandId: _, jobId: __, willFail: ___, end, ...rest } = run;
    return {
      ...rest,
      state: end?.state ?? "running",
      exitCode: end?.exitCode ?? null,
      finishedAt: end?.at ?? null,
    };
  }

  viewRunWithLog(id: number): RunWithLog {
    const run = this.findRun(id);
    const view = this.viewRun(run);
    const lines = [`$ ${run.line}`, "working"];
    if (view.state === "succeeded") lines.push("done");
    if (view.state === "failed") lines.push("error: something failed");
    if (view.state === "cancelled") lines.push("lh: cancelled");
    return { ...view, log: `${lines.join("\n")}\n` };
  }

  private findRun(id: number): RunRecord {
    const run = this.runs.find((r) => r.id === id);
    if (!run) throw new RequestError(404, "not_found", `there is no run ${id}`);
    return run;
  }

  cancel(id: number, at = this.stamp()): RunWithLog {
    const run = this.findRun(id);
    const job = this.jobs.find((j) => j.id === run.jobId);
    if (job) this.cancelJob(job, at);
    return this.viewRunWithLog(id);
  }

  private cancelJob(job: JobRecord, at: string): void {
    this.advance();
    job.isCancelled = true;
    job.queue = [];
    for (const run of this.runs) {
      if (run.jobId === job.id && run.end === null)
        run.end = { state: "cancelled", exitCode: null, at };
    }
  }

  viewJob(job: JobRecord): Job {
    this.advance();
    const runs = this.runs.filter((run) => run.jobId === job.id).map((run) => this.viewRun(run));
    const last = runs.at(-1);
    const state: JobState = job.isCancelled
      ? "cancelled"
      : last === undefined
        ? "waiting"
        : last.state !== "succeeded" || job.queue.length === 0
          ? last.state
          : "running";
    const trigger = this.triggers.find((t) => t.id === job.triggerId);
    return {
      id: job.id,
      trigger: job.triggerName ?? "",
      event: job.event ?? "proposal",
      isRequired: job.event === "proposal" && (trigger?.isRequired ?? false),
      state,
      proposal: job.proposal,
      branch: job.branch,
      commit: job.commit,
      note: null,
      runs: runs.map(({ id, name, state: runState, exitCode }) => ({
        id,
        name,
        state: runState,
        exitCode,
      })),
      createdAt: job.createdAt,
      finishedAt: isFinished(state) ? (last?.finishedAt ?? job.createdAt) : null,
    };
  }
}

function isFinished(state: JobState): boolean {
  return state !== "waiting" && state !== "running";
}

function isDefined<T>(value: T | undefined): value is T {
  return value !== undefined;
}

function invalid(message: string): RequestError {
  return new RequestError(400, "invalid_request", message);
}
