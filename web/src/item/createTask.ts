import { createSignal, type Accessor } from "solid-js";
import { errorMessage } from "../api/client.ts";

export interface Task {
  isBusy: Accessor<boolean>;
  error: Accessor<string | null>;
  /** Runs `work` unless one is running; false if it failed or did not run. */
  run: (work: () => Promise<unknown>) => Promise<boolean>;
}

export function createTask(): Task {
  const [isBusy, setIsBusy] = createSignal(false);
  const [error, setError] = createSignal<string | null>(null);
  let isRunning = false;

  return {
    isBusy,
    error,
    async run(work) {
      if (isRunning) return false;
      isRunning = true;
      setIsBusy(true);
      setError(null);
      try {
        await work();
        return true;
      } catch (reason) {
        setError(errorMessage(reason));
        return false;
      } finally {
        isRunning = false;
        setIsBusy(false);
      }
    },
  };
}
