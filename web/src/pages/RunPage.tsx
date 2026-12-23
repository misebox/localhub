import { useParams } from "@solidjs/router";
import { createSignal, Loading, onCleanup, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { RunWithLog } from "../api/types.ts";
import { AnsiText } from "../commands/AnsiText.tsx";
import { plainText } from "../commands/ansi.ts";
import { commandHref, describeOrigin } from "../commands/runs.ts";
import { AuthorName } from "../components/AuthorName.tsx";
import { CommitLink } from "../components/CommitLink.tsx";
import { CopyButton } from "../components/CopyButton.tsx";
import { ErrorText } from "../components/ErrorText.tsx";
import { SettingsHeader } from "../components/SettingsHeader.tsx";
import { StateLabel } from "../components/StateLabel.tsx";
import { Time } from "../components/Time.tsx";
import { createTask } from "../item/createTask.ts";
import { itemHref } from "../paths.ts";
import { Button, Skeleton } from "../ui";

/** How often a running run is read again. */
const POLL_MS = 1000;

export function RunPage() {
  const params = useParams<{ id: string }>();
  const [tick, setTick] = createSignal(0);
  const run = createRemote<RunWithLog>(() => `/api/runs/${params.id}?read=${tick()}`);
  /** False while it is read, which throws until the answer comes. */
  const isUnfinished = () => {
    try {
      return run().state === "waiting" || run().state === "running";
    } catch {
      return false;
    }
  };
  const timer = setInterval(() => {
    if (isUnfinished()) setTick((n) => n + 1);
  }, POLL_MS);
  onCleanup(() => clearInterval(timer));
  const cancel = createTask();

  return (
    <>
      <SettingsHeader tab="Commands" />
      <Loading fallback={<Skeleton height="16rem" />}>
        <h2>
          Run {run().id}:{" "}
          <Show when={run().commandName} fallback={run().name}>
            {(name) => <a href={commandHref(name())}>{name()}</a>}
          </Show>{" "}
          <StateLabel state={run().state} />
        </h2>
        <p>
          <code>{run().line}</code>
        </p>
        <p class="muted">
          {describeOrigin(run())}
          <Show when={run().commit}>
            {(commit) => (
              <>
                {" "}
                <CommitLink hash={commit()} />
              </>
            )}
          </Show>
          <Show when={run().proposal}>
            {(id) => (
              <>
                {" "}
                <a href={itemHref("proposal", id())}>#{id()}</a>
              </>
            )}
          </Show>
          , by <AuthorName author={run().author} />, started <Time at={run().startedAt} />
          <Show when={run().exitCode !== null}>, exit code {run().exitCode}</Show>
        </p>
        <div class="row-actions">
          <Show when={isUnfinished()}>
            <Button
              variant="danger"
              loading={cancel.isBusy()}
              onClick={() => cancel.run(() => sendJson("POST", `/api/runs/${run().id}/cancel`))}
            >
              Cancel
            </Button>
          </Show>
          <Show when={run().log !== ""}>
            <CopyButton class="push-end" text={() => plainText(run().log)} label="the output" />
          </Show>
        </div>
        <ErrorText message={cancel.error()} />
        <pre class="run-log" aria-label="Output">
          {run().log === "" ? "No output" : <AnsiText text={run().log} />}
        </pre>
      </Loading>
    </>
  );
}
