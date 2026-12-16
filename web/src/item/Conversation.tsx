import { useLocation, useNavigate } from "@solidjs/router";
import { createEffect, createMemo, For, Match, Show, Switch } from "solid-js";
import { CommitLine } from "./CommitLine.tsx";
import { CommentNav } from "./CommentNav.tsx";
import { Composer } from "./Composer.tsx";
import { EventLine } from "./EventLine.tsx";
import { useItem } from "./ItemContext.ts";
import { ThreadView } from "./ThreadView.tsx";
import { buildTimeline, listThreads, nextUnresolved, type TimelineEntry } from "./timeline.ts";

/** The timeline of threads and events, and the field for a new comment. */
export function Conversation() {
  const session = useItem();
  const location = useLocation();
  const navigate = useNavigate();

  const timeline = createMemo(() => buildTimeline(session.item));
  const threads = createMemo(() => listThreads(session.item));
  const target = createMemo(() => {
    const number = Number(location.hash.slice(1));
    return session.item.comments.some((comment) => comment.number === number) ? number : null;
  });

  const goTo = (comment: number) =>
    navigate(`/${session.item.id}#${comment}`, { replace: true, scroll: false });

  createEffect(target, (number) => {
    if (number === null) return;
    const frame = requestAnimationFrame(() =>
      document.getElementById(String(number))?.scrollIntoView({ block: "center" }),
    );
    return () => cancelAnimationFrame(frame);
  });

  function goToNextUnresolved(resolved: number): void {
    const next = nextUnresolved(threads(), resolved);
    if (next !== null) goTo(next);
  }

  return (
    <>
      <div class="timeline">
        <For each={timeline()} keyed={(entry: TimelineEntry) => entry.key}>
          {(entry) => (
            <Switch>
              <Match when={threadOf(entry())}>
                {(thread) => (
                  <ThreadView
                    thread={thread()}
                    target={target()}
                    onResolved={() => goToNextUnresolved(thread().root.number)}
                  />
                )}
              </Match>
              <Match when={commitOf(entry())}>{(commit) => <CommitLine commit={commit()} />}</Match>
              <Match when={eventOf(entry())}>{(event) => <EventLine event={event()} />}</Match>
            </Switch>
          )}
        </For>
      </div>
      <Show when={!session.item.isDeleted}>
        <Composer
          label="Write a comment"
          submitLabel="Comment"
          onSubmit={(body) => session.send("POST", "/comments", { body })}
        />
      </Show>
      <CommentNav threads={threads()} target={target()} onMove={goTo} />
    </>
  );
}

function threadOf(entry: TimelineEntry) {
  return "thread" in entry ? entry.thread : null;
}

function commitOf(entry: TimelineEntry) {
  return "commit" in entry ? entry.commit : null;
}

function eventOf(entry: TimelineEntry) {
  return "event" in entry ? entry.event : null;
}
