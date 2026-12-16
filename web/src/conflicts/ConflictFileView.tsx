import { createSignal, For, Match, Show, Switch } from "solid-js";
import type { Commit, ConflictFile, ConflictSide, TextConflict } from "../api/types.ts";
import { CommitLink } from "../components/CommitLink.tsx";
import { formatCount } from "../format.ts";
import { Button, TextArea } from "../ui";
import {
  buildContent,
  chosenText,
  conflictKey,
  foldContext,
  resolveFile,
  type Choice,
  type Choices,
} from "./resolution.ts";

interface ConflictFileViewProps {
  file: ConflictFile;
  branch: string;
  baseBranch: string;
  choices: Choices;
  /** Null takes the choice back. */
  onChoose: (key: string, choice: Choice | null) => void;
}

export function ConflictFileView(props: ConflictFileViewProps) {
  const [isEditing, setIsEditing] = createSignal(false);
  const whole = () => props.choices[props.file.path];
  const wholeText = () => {
    const choice = whole();
    return typeof choice === "object" ? choice.text : null;
  };
  const isResolved = () => resolveFile(props.file, props.choices) !== null;
  const chooseWhole = (choice: Choice | null) => props.onChoose(props.file.path, choice);

  return (
    <section class="conflict-file">
      <header>
        <h2>{props.file.path}</h2>
        <span class={["label", isResolved() ? "s-approved" : "s-conflicts"]}>
          {isResolved() ? "resolved" : describe(props.file)}
        </span>
        <Show when={props.file.kind === "text" && !isEditing()}>
          <Button size="sm" variant="ghost" class="push-end" onClick={() => setIsEditing(true)}>
            Edit the whole file
          </Button>
        </Show>
      </header>
      <Switch>
        <Match when={props.file.kind === "unsupported"}>
          <p>This kind of conflict cannot be resolved here. Merge it in the worktree.</p>
        </Match>
        <Match when={props.file.kind === "deletion"}>
          <p>
            {sideName(props, props.file.deletedBy ?? "base")} deleted the file and{" "}
            {sideName(props, props.file.deletedBy === "branch" ? "base" : "branch")} changed it.
          </p>
          <SideButtons
            choice={whole()}
            labels={
              props.file.deletedBy === "branch"
                ? { branch: "Delete the file", base: "Keep the changed file" }
                : { branch: "Keep the changed file", base: "Delete the file" }
            }
            onChoose={chooseWhole}
          />
        </Match>
        <Match when={props.file.kind === "binary"}>
          <p>Both sides changed this binary file.</p>
          <SideButtons
            choice={whole()}
            labels={{ branch: `Use ${props.branch}`, base: `Use ${props.baseBranch}` }}
            onChoose={chooseWhole}
          />
        </Match>
        <Match when={isEditing()}>
          <TextEditor
            label={`The text of ${props.file.path}`}
            text={wholeText() ?? buildContent(props.file, props.choices)}
            rows={24}
            onSave={(text) => {
              chooseWhole({ text });
              setIsEditing(false);
            }}
            onCancel={() => setIsEditing(false)}
          />
        </Match>
        <Match when={wholeText() !== null}>
          <p>
            <Show when={isResolved()} fallback="The edited file still has conflict markers.">
              The whole file was edited.
            </Show>{" "}
            <Button size="sm" onClick={() => chooseWhole(null)}>
              Undo the edit
            </Button>
          </p>
        </Match>
        <Match when={props.file.kind === "text"}>
          <Segments {...props} />
        </Match>
      </Switch>
      <p class="conflict-commits">
        <CommitNames name={props.branch} commits={props.file.branchCommits} />
        <CommitNames name={props.baseBranch} commits={props.file.baseCommits} />
      </p>
    </section>
  );
}

function Segments(props: ConflictFileViewProps) {
  return (
    <For each={props.file.segments}>
      {(segment, i) => (
        <Show
          when={segment.kind === "conflict" ? segment : null}
          fallback={
            <Context
              text={segment.kind === "merged" ? segment.text : ""}
              isFirst={i() === 0}
              isLast={i() === props.file.segments.length - 1}
            />
          }
        >
          {(conflict) => (
            <ConflictView
              conflict={conflict()}
              branch={props.branch}
              baseBranch={props.baseBranch}
              choice={props.choices[conflictKey(props.file.path, i())]}
              onChoose={(choice) => props.onChoose(conflictKey(props.file.path, i()), choice)}
            />
          )}
        </Show>
      )}
    </For>
  );
}

function Context(props: { text: string; isFirst: boolean; isLast: boolean }) {
  const context = () => foldContext(props.text, props.isFirst, props.isLast);
  return (
    <div class="conflict-context">
      <Show when={context().head.length > 0}>
        <pre>{context().head.join("\n")}</pre>
      </Show>
      <Show when={context().hidden > 0}>
        <p class="muted">{formatCount(context().hidden, "line")} not shown</p>
      </Show>
      <Show when={context().tail.length > 0}>
        <pre>{context().tail.join("\n")}</pre>
      </Show>
    </div>
  );
}

interface ConflictViewProps {
  conflict: TextConflict;
  branch: string;
  baseBranch: string;
  choice: Choice | undefined;
  onChoose: (choice: Choice | null) => void;
}

function ConflictView(props: ConflictViewProps) {
  const [isEditing, setIsEditing] = createSignal(false);
  const editedText = () => (typeof props.choice === "object" ? props.choice.text : null);
  return (
    <div class="conflict">
      <div class="conflict-sides">
        <SideText
          title={`${props.branch}, line ${props.conflict.line}`}
          text={props.conflict.branch}
          isChosen={props.choice === "branch" || props.choice === "both"}
        />
        <SideText
          title={props.baseBranch}
          text={props.conflict.base}
          isChosen={props.choice === "base" || props.choice === "both"}
        />
      </div>
      <details>
        <summary>Before both changes</summary>
        <SideText text={props.conflict.origin} isChosen={false} />
      </details>
      <Show when={editedText() !== null && !isEditing()}>
        <SideText title="Edited" text={editedText() ?? ""} isChosen />
      </Show>
      <Show
        when={isEditing()}
        fallback={
          <SideButtons
            choice={props.choice}
            labels={{
              branch: `Use ${props.branch}`,
              base: `Use ${props.baseBranch}`,
              both: "Use both",
            }}
            onChoose={props.onChoose}
            onEdit={() => setIsEditing(true)}
          />
        }
      >
        <TextEditor
          label="The text to use here"
          text={chosenText(props.conflict, props.choice ?? "both")}
          rows={6}
          onSave={(text) => {
            props.onChoose({ text });
            setIsEditing(false);
          }}
          onCancel={() => setIsEditing(false)}
        />
      </Show>
    </div>
  );
}

function SideText(props: { title?: string; text: string; isChosen: boolean }) {
  return (
    <div class={["conflict-side", { "is-chosen": props.isChosen }]}>
      <Show when={props.title}>
        <p>{props.title}</p>
      </Show>
      <Show when={props.text !== ""} fallback={<p class="muted">No lines</p>}>
        <pre>{props.text}</pre>
      </Show>
    </div>
  );
}

interface SideButtonsProps {
  choice: Choice | undefined;
  labels: Record<ConflictSide, string> & { both?: string };
  onChoose: (choice: Choice | null) => void;
  onEdit?: () => void;
}

/** Pressing the chosen one again takes it back. */
function SideButtons(props: SideButtonsProps) {
  const sides = (): (ConflictSide | "both")[] =>
    props.labels.both === undefined ? ["branch", "base"] : ["branch", "base", "both"];
  return (
    <div class="choices">
      <For each={sides()}>
        {(side) => (
          <Button
            size="sm"
            aria-pressed={props.choice === side ? "true" : "false"}
            onClick={() => props.onChoose(props.choice === side ? null : side)}
          >
            {props.labels[side]}
          </Button>
        )}
      </For>
      <Show when={props.onEdit}>
        <Button
          size="sm"
          aria-pressed={typeof props.choice === "object" ? "true" : "false"}
          onClick={() => props.onEdit?.()}
        >
          Edit
        </Button>
      </Show>
    </div>
  );
}

interface TextEditorProps {
  label: string;
  text: string;
  rows: number;
  onSave: (text: string) => void;
  onCancel: () => void;
}

function TextEditor(props: TextEditorProps) {
  const [text, setText] = createSignal(() => props.text);
  return (
    <div class="text-editor">
      <TextArea
        aria-label={props.label}
        rows={props.rows}
        spellcheck="false"
        value={text()}
        onInput={setText}
      />
      <div class="choices">
        <Button size="sm" onClick={() => props.onCancel()}>
          Cancel
        </Button>
        <Button size="sm" variant="primary" onClick={() => props.onSave(text())}>
          Use this text
        </Button>
      </div>
    </div>
  );
}

function CommitNames(props: { name: string; commits: readonly Commit[] }) {
  return (
    <span>
      Changed on {props.name} by{" "}
      <For each={props.commits}>
        {(commit) => (
          <span>
            <CommitLink hash={commit.hash} /> {commit.subject}{" "}
          </span>
        )}
      </For>
    </span>
  );
}

function describe(file: ConflictFile): string {
  const count = file.segments.filter((segment) => segment.kind === "conflict").length;
  return file.kind === "text" ? formatCount(count, "conflict") : "1 conflict";
}

function sideName(
  { branch, baseBranch }: Pick<ConflictFileViewProps, "branch" | "baseBranch">,
  side: ConflictSide,
): string {
  return side === "branch" ? branch : baseBranch;
}
