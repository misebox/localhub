import { createContext, createSignal, onSettled, type Accessor } from "solid-js";
import { ApiError, getJson } from "./client.ts";

const POLL_INTERVAL_MS = 2000;

/** Changes when the data behind the pages changes; reading it refetches them. */
export const RevisionContext = createContext<Accessor<number>>();

export function createRevision(): { revision: Accessor<number>; isOffline: Accessor<boolean> } {
  const [revision, setRevision] = createSignal(0);
  const [isOffline, setIsOffline] = createSignal(false);
  let latest: string | undefined;

  async function poll(): Promise<void> {
    if (document.hidden) return;
    try {
      const { revision: next } = await getJson<{ revision: string }>("/api/revision");
      if (latest !== undefined && next !== latest) setRevision((count) => count + 1);
      latest = next;
      setIsOffline(false);
    } catch (error) {
      setIsOffline(!(error instanceof ApiError));
    }
  }

  onSettled(() => {
    void poll();
    const timer = setInterval(poll, POLL_INTERVAL_MS);
    document.addEventListener("visibilitychange", poll);
    return () => {
      clearInterval(timer);
      document.removeEventListener("visibilitychange", poll);
    };
  });

  return { revision, isOffline };
}
