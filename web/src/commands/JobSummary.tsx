import { For, Show } from "solid-js";
import type { Job } from "../api/types.ts";
import { CommitLink } from "../components/CommitLink.tsx";
import { StateLabel } from "../components/StateLabel.tsx";
import { runHref } from "./runs.ts";

/** Why a success says less than it did. */
export interface Staleness {
  /** Whether it no longer counts as a success. */
  isOutdated: boolean;
  reason: string;
}

interface JobSummaryProps {
  title?: string;
  job: Job;
  head?: string | null;
  staleness?: Staleness | null;
}

/** How a run of a trigger went, command by command. */
export function JobSummary(props: JobSummaryProps) {
  const isOld = () => typeof props.head === "string" && props.job.commit !== props.head;
  return (
    <div class={["job", { "is-stale": Boolean(props.staleness) }]}>
      <p>
        <Show when={props.title}>{(title) => <>{title()}: </>}</Show>
        <StateLabel state={props.staleness?.isOutdated ? "outdated" : props.job.state} />
        <Show when={props.job.commit}>
          {(commit) => (
            <>
              {" at "}
              <CommitLink hash={commit()} />
            </>
          )}
        </Show>
        <Show when={isOld()}>
          <span class="muted"> (not the newest commit)</span>
        </Show>
        <Show when={props.staleness}>
          {(staleness) => <span class="muted"> ({staleness().reason})</span>}
        </Show>
      </p>
      <Show when={props.job.note}>{(note) => <p class="error-text">{note()}</p>}</Show>
      <ul>
        <For each={props.job.runs}>
          {(run) => (
            <li>
              <a href={runHref(run.id)}>{run.name}</a> <StateLabel state={run.state} />
            </li>
          )}
        </For>
      </ul>
    </div>
  );
}
