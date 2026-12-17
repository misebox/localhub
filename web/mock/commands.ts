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
  Triggers,
} from "../src/api/types.ts";
import { USER } from "./data.ts";
import { RequestError } from "./errors.ts";

export const MAX_COMMANDS = 16;
/** How long a run of the mock runs. */
export const RUN_MS = 2000;
const NAME = /^[A-Za-z0-9][A-Za-z0-9_.-]*$/;
const RESERVED = ["list", "show", "cancel"];

type CommandRecord = Omit<Command, "triggers" | "lastRun">;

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
  proposal: number | null;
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

/** Commands, their runs and the triggers. Runs take `RUN_MS` of `clock`; a line with `exit 1` fails. */
export class Commands {
  readonly commands: CommandRecord[] = [];
  readonly runs: RunRecord[] = [];
  readonly jobs: JobRecord[] = [];
  readonly triggers: Record<Trigger, number[]> = { proposal_check: [], after_merge: [] };
  isCheckRequired = false;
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
    triggers: (["proposal_check", "after_merge"] as const).filter((t) =>
      this.triggers[t].includes(command.id),
    ),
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
    for (const trigger of ["proposal_check", "after_merge"] as const) {
      if (this.triggers[trigger].includes(command.id)) {
        throw new RequestError(
          409,
          "command_in_use",
          `${label(trigger)} runs ${command.name}: take it out of ${label(trigger)} first`,
        );
      }
    }
    if (this.runs.some((run) => run.commandId === command.id && this.stateOf(run) === "running")) {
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
    for (const path of [dir, ...envFiles]) {
      if (path.startsWith("/") || path.split("/").includes("..")) {
        throw invalid(`${path} is outside the repository`);
      }
    }
    const bad = env.find((variable: EnvVar) => !/^[A-Za-z_][A-Za-z0-9_]*$/.test(variable.name));
    if (bad) throw invalid(`${bad.name} cannot be the name of a variable`);
  }

  // ---- Triggers ----

  viewTriggers(): Triggers {
    const latest = this.jobs.findLast((job) => job.origin === "after_merge");
    return {
      proposalCheck: { commands: this.namesOf("proposal_check"), isRequired: this.isCheckRequired },
      afterMerge: {
        commands: this.namesOf("after_merge"),
        latest: latest ? this.viewJob(latest) : null,
      },
    };
  }

  private namesOf(trigger: Trigger): string[] {
    return this.commandsOf(trigger).map((command) => command.name);
  }

  private commandsOf(trigger: Trigger): CommandRecord[] {
    return this.triggers[trigger]
      .map((id) => this.commands.find((c) => c.id === id))
      .filter((c) => c !== undefined);
  }

  setTrigger(trigger: Trigger, body: { commands?: unknown; isRequired?: unknown }): Triggers {
    if (Array.isArray(body.commands)) {
      const ids = body.commands.map((name) => this.find(String(name)).id);
      if (new Set(ids).size < ids.length) throw invalid("a command is in the list twice");
      this.triggers[trigger] = ids;
    }
    if (typeof body.isRequired === "boolean") {
      if (trigger !== "proposal_check") throw invalid("only Proposal Check can be required");
      this.isCheckRequired = body.isRequired;
    }
    return this.viewTriggers();
  }

  // ---- Runs ----

  /** Runs one command. */
  /** The time of `clock`, as the API writes times. */
  stamp(): string {
    return new Date(this.clock()).toISOString().replace(/\.\d+Z$/, "Z");
  }

  start(command: CommandRecord, where: Where, at = this.stamp()): RunWithLog {
    const job = this.newJob(where, [command], at);
    const run = this.next(job, where.branch, at);
    if (!run) throw new Error("A job of one command has a run");
    return this.viewRunWithLog(run.id);
  }

  /** Starts Proposal Check and cancels the one that runs. Null if it has no commands. */
  startCheck(where: Where, at = this.stamp()): Job | null {
    for (const job of this.activeJobs("proposal_check", where.proposal)) this.cancelJob(job, at);
    return this.startTrigger("proposal_check", where, at);
  }

  startAfterMerge(where: Where, at = this.stamp()): Job | null {
    return this.startTrigger("after_merge", where, at);
  }

  private startTrigger(trigger: Trigger, where: Where, at: string): Job | null {
    const commands = this.commandsOf(trigger);
    if (commands.length === 0) return null;
    const job = this.newJob(where, commands, at);
    this.next(job, where.branch, at);
    return this.viewJob(job);
  }

  private newJob(where: Where, queue: CommandRecord[], at: string): JobRecord {
    const job = {
      id: this.nextId++,
      ...where,
      createdAt: at,
      isCancelled: false,
      queue: [...queue],
    };
    this.jobs.push(job);
    return job;
  }

  /** Starts the next command of a job. */
  private next(job: JobRecord, branch: string, at: string): RunRecord | null {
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
      branch,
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

  /** Ends runs whose time is up, and starts the next of their jobs. */
  advance(): void {
    for (const run of this.runs.filter((r) => r.end === null)) {
      const endsAt = Date.parse(run.startedAt) + RUN_MS;
      if (this.clock() < endsAt) continue;
      const at = new Date(endsAt).toISOString().replace(/\.\d+Z$/, "Z");
      run.end = run.willFail
        ? { state: "failed", exitCode: 1, at }
        : { state: "succeeded", exitCode: 0, at };
      const job = this.jobs.find((j) => j.id === run.jobId);
      if (job && !run.willFail) this.next(job, run.branch ?? "", at);
    }
  }

  countEnded(): number {
    this.advance();
    return this.runs.filter((run) => run.end !== null).length;
  }

  private stateOf(run: RunRecord): RunState {
    this.advance();
    return run.end?.state ?? "running";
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

  private activeJobs(origin: RunOrigin, proposal: number | null): JobRecord[] {
    return this.jobs.filter(
      (job) =>
        job.origin === origin && job.proposal === proposal && !isFinished(this.viewJob(job).state),
    );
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
    return {
      id: job.id,
      state,
      proposal: job.proposal,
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

  /** The newest job of a trigger for a proposal. */
  latestOf(proposal: number, origin: Trigger): Job | null {
    const job = this.jobs.findLast((j) => j.proposal === proposal && j.origin === origin);
    return job ? this.viewJob(job) : null;
  }

  /** Refuses a merge of `head` unless Proposal Check passed it, when it is required. */
  checkPassed(proposal: number, head: string): void {
    if (!this.isCheckRequired || this.triggers.proposal_check.length === 0) return;
    const job = this.latestOf(proposal, "proposal_check");
    if (job?.commit === head && job.state === "succeeded") return;
    const what =
      job === null
        ? "has not run"
        : job.commit !== head
          ? "has not run on the newest commit"
          : `is ${job.state}`;
    throw new RequestError(
      409,
      "check_not_passed",
      `#${proposal}: Proposal Check is required and ${what}`,
    );
  }
}

function isFinished(state: JobState): boolean {
  return state !== "waiting" && state !== "running";
}

function label(trigger: Trigger): string {
  return trigger === "proposal_check" ? "Proposal Check" : "After Merge";
}

function invalid(message: string): RequestError {
  return new RequestError(400, "invalid_request", message);
}
