import type {
  Commit,
  ConflictFile,
  FileDiff,
  FileResolution,
  TextConflict,
} from "../src/api/types.ts";
import { AGENT, fakeHash, minutesAfterStart, USER, type ItemRecord } from "./data.ts";
import { CHANGES, FIRST_FILES, type Changes } from "./files.ts";
import { diffHunks, matchLines, mergeTexts, splitLines } from "./textDiff.ts";

export const BASE_BRANCH = "main";
const RENAME_SIMILARITY = 0.5;

type Files = ReadonlyMap<string, string>;

export interface CommitRecord extends Commit {
  body: string;
  author: string;
  parents: string[];
  files: Files;
}

/** The commits and branches behind the items: enough of git for the pages. */
export class Repository {
  readonly branches = new Map<string, string>();
  private readonly commits = new Map<string, CommitRecord>();

  constructor(items: readonly ItemRecord[]) {
    const first = {
      hash: fakeHash("first"),
      subject: "Start the project",
      isReplaced: false,
      isMerge: false,
    };
    this.add({ ...first, committedAt: minutesAfterStart(0) }, [], FIRST_FILES, USER.name);
    this.branches.set(BASE_BRANCH, first.hash);

    const finished = items.filter((item) => item.state === "closed");
    for (const item of finished) this.addProposal(item, this.head(BASE_BRANCH));
    const fork = this.head(BASE_BRANCH);
    const subjects = ["Keep sessions for 30 days", "Remove the old API notes", "Redraw the logo"];
    for (const [i, subject] of subjects.entries()) this.addToBase(subject, 111 * 600 + i * 30);

    for (const item of items.filter((i) => !finished.includes(i))) {
      this.addProposal(item, [113, 114, 118].includes(item.id) ? fork : this.head(BASE_BRANCH));
    }
    for (const name of items.flatMap((item) => item.branches)) {
      const isGone = finished.some((item) => item.mergeCommit !== null && item.branch === name);
      if (!isGone && !this.branches.has(name)) this.branches.set(name, this.head(BASE_BRANCH).hash);
    }
  }

  /** The commit of a branch, or of a whole or short hash. */
  find(ref: string): CommitRecord | null {
    const hash = this.branches.get(ref) ?? ref;
    if (hash.length < 7) return null;
    return (
      this.commits.get(hash) ??
      [...this.commits.values()].find((commit) => commit.hash.startsWith(hash)) ??
      null
    );
  }

  head(branch: string): CommitRecord {
    const commit = this.find(branch);
    if (!commit) throw new Error(`There is no branch ${branch}`);
    return commit;
  }

  /** The commit and all before it, newest first. */
  log(from: CommitRecord): CommitRecord[] {
    const found = new Set<CommitRecord>();
    const queue = [from];
    for (let commit = queue.pop(); commit; commit = queue.pop()) {
      if (found.has(commit)) continue;
      found.add(commit);
      queue.push(...commit.parents.flatMap((hash) => this.commits.get(hash) ?? []));
    }
    return [...found].toSorted((a, b) => Date.parse(b.committedAt) - Date.parse(a.committedAt));
  }

  mergeBase(a: CommitRecord, b: CommitRecord): CommitRecord {
    const others = new Set(this.log(b));
    const commit = this.log(a).find((candidate) => others.has(candidate));
    if (!commit) throw new Error("The branches share no commit");
    return commit;
  }

  diff(from: Files, to: Files): FileDiff[] {
    const removed = [...from.keys()].filter((path) => !to.has(path));
    const oldPathOf = (path: string): string | null => {
      if (from.has(path)) return path;
      const text = to.get(path) ?? "";
      return (
        removed.find((old) => similarity(from.get(old) ?? "", text) > RENAME_SIMILARITY) ?? null
      );
    };
    const files = [...to.keys()]
      .filter((path) => from.get(path) !== to.get(path))
      .map((path) => {
        const oldPath = oldPathOf(path);
        return diffFile(oldPath, path, from.get(oldPath ?? "") ?? "", to.get(path) ?? "");
      });
    const renamed = files.map((file) => file.oldPath);
    const deleted = removed
      .filter((path) => !renamed.includes(path))
      .map((path) => ({
        ...diffFile(path, path, from.get(path) ?? "", ""),
        change: "deleted" as const,
        blob: null,
      }));
    return [...files, ...deleted].toSorted((x, y) => x.path.localeCompare(y.path, "en"));
  }

  /** The files after a merge, with the conflicts that are left out of them. */
  merge(branch: CommitRecord, base: CommitRecord): { files: Files; conflicts: ConflictFile[] } {
    const origin = this.mergeBase(branch, base);
    const files = new Map<string, string>();
    const conflicts: ConflictFile[] = [];
    const paths = new Set([...origin.files.keys(), ...branch.files.keys(), ...base.files.keys()]);
    for (const path of paths) {
      const [o, a, b] = [origin, branch, base].map((commit) => commit.files.get(path));
      if (a === b || b === o) setFile(files, path, a);
      else if (a === o) setFile(files, path, b);
      else {
        const about = {
          path,
          segments: [],
          deletedBy: null,
          branchCommits: this.changesOf(path, branch, origin),
          baseCommits: this.changesOf(path, base, origin),
        };
        if (a === undefined || b === undefined) {
          const deletedBy = a === undefined ? "branch" : "base";
          conflicts.push({ ...about, kind: "deletion", deletedBy });
        } else if (isBinary(a) || isBinary(b)) {
          conflicts.push({ ...about, kind: "binary" });
        } else {
          const segments = mergeTexts(o ?? "", a, b);
          if (segments.some(isConflict)) conflicts.push({ ...about, kind: "text", segments });
          else files.set(path, segments.map((s) => (isConflict(s) ? "" : s.text)).join(""));
        }
      }
    }
    return { files, conflicts };
  }

  /** The files of a merge whose conflicts are settled by `resolutions`. */
  resolve(branch: CommitRecord, base: CommitRecord, resolutions: readonly FileResolution[]): Files {
    const files = new Map(this.merge(branch, base).files);
    for (const resolution of resolutions) {
      const { path } = resolution;
      if ("content" in resolution) files.set(path, resolution.content);
      else setFile(files, path, (resolution.side === "branch" ? branch : base).files.get(path));
    }
    return files;
  }

  /** Puts a merge commit on a branch. */
  addMerge(branch: string, commit: Commit, parents: readonly CommitRecord[], files: Files): void {
    const hashes = parents.map(({ hash }) => hash);
    this.commits.set(commit.hash, {
      ...commit,
      body: "",
      author: USER.name,
      parents: hashes,
      files,
    });
    this.branches.set(branch, commit.hash);
  }

  /** Where a line of one commit is in another; null if it was changed or removed. */
  followLine(
    from: CommitRecord,
    to: CommitRecord,
    place: { path: string; line: number },
  ): { path: string; line: number } | null {
    const path = to.files.has(place.path)
      ? place.path
      : this.diff(from.files, to.files).find((file) => file.oldPath === place.path)?.path;
    if (path === undefined) return null;
    const before = splitLines(from.files.get(place.path) ?? "");
    const match = matchLines(before, splitLines(to.files.get(path) ?? ""))[place.line - 1] ?? -1;
    return match === -1 ? null : { path, line: match + 1 };
  }

  private changesOf(path: string, side: CommitRecord, origin: CommitRecord): Commit[] {
    const shared = new Set(this.log(origin));
    return this.log(side)
      .filter((commit) => !shared.has(commit))
      .filter((commit) => {
        const parent = this.commits.get(commit.parents[0] ?? "");
        return parent?.files.get(path) !== commit.files.get(path);
      })
      .map(toCommit);
  }

  private add(commit: Commit, parents: CommitRecord[], changes: Changes, author: string): void {
    const files = new Map(parents[0]?.files);
    for (const [path, text] of Object.entries(changes)) setFile(files, path, text ?? undefined);
    const hashes = parents.map(({ hash }) => hash);
    this.commits.set(commit.hash, { ...commit, body: "", author, parents: hashes, files });
  }

  private addToBase(subject: string, minute: number): void {
    const commit = { hash: fakeHash(subject), subject, isReplaced: false, isMerge: false };
    const committedAt = minutesAfterStart(minute);
    this.add(
      { ...commit, committedAt },
      [this.head(BASE_BRANCH)],
      CHANGES[subject] ?? {},
      USER.name,
    );
    this.branches.set(BASE_BRANCH, commit.hash);
  }

  private addProposal(item: ItemRecord, fork: CommitRecord): void {
    let parent = fork;
    for (const commit of item.commits) {
      if (commit.isMerge) {
        const base = this.head(BASE_BRANCH);
        this.addMerge(item.branch ?? "", commit, [parent, base], this.merge(parent, base).files);
        parent = this.head(commit.hash);
        continue;
      }
      const tasks = `${fork.files.get("docs/tasks.md") ?? ""}- ${commit.subject}\n`;
      const changes = CHANGES[commit.subject] ?? { "docs/tasks.md": tasks };
      this.add(commit, [parent], changes, AGENT.name);
      if (!commit.isReplaced) parent = this.head(commit.hash);
    }
    if (item.branch !== null && item.mergeCommit === null)
      this.branches.set(item.branch, parent.hash);
    if (item.mergeCommit === null) return;
    const merge = {
      hash: item.mergeCommit,
      subject: `Merge ${item.branch}`,
      committedAt: item.updatedAt,
      isReplaced: false,
      isMerge: true,
    };
    this.addMerge(BASE_BRANCH, merge, [fork, parent], parent.files);
  }
}

export function toCommit({
  hash,
  subject,
  committedAt,
  isReplaced,
  isMerge,
}: CommitRecord): Commit {
  return { hash, subject, committedAt, isReplaced, isMerge };
}

export function isBinary(text: string): boolean {
  return text.includes("\0");
}

function isConflict(segment: ConflictFile["segments"][number]): segment is TextConflict {
  return segment.kind === "conflict";
}

function setFile(files: Map<string, string>, path: string, text: string | undefined): void {
  if (text === undefined) files.delete(path);
  else files.set(path, text);
}

function similarity(a: string, b: string): number {
  if (isBinary(a) || isBinary(b)) return Number(a === b);
  const [before, after] = [splitLines(a), splitLines(b)];
  const same = matchLines(before, after).filter((match) => match !== -1).length;
  return same / Math.max(before.length, after.length, 1);
}

function diffFile(oldPath: string | null, path: string, before: string, after: string): FileDiff {
  const isBinaryFile = isBinary(before) || isBinary(after);
  const hunks = isBinaryFile ? [] : diffHunks(before, after);
  const count = (kind: string) =>
    hunks.flatMap((hunk) => hunk.lines).filter((line) => line.kind === kind).length;
  const isRenamed = oldPath !== null && oldPath !== path;
  return {
    path,
    oldPath: isRenamed ? oldPath : null,
    change: oldPath === null ? "added" : isRenamed ? "renamed" : "modified",
    blob: fakeHash(after),
    isBinary: isBinaryFile,
    addedCount: count("added"),
    removedCount: count("removed"),
    folded: null,
    hunks,
  };
}
