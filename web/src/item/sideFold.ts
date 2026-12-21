import { createSignal } from "solid-js";

const KEY = "lh.sideFolded";

const [isSideFolded, setIsSideFolded] = createSignal(readFolded());

/** Whether the side column of issues and proposals is folded, kept in this browser. */
export { isSideFolded };

export function setSideFolded(isFolded: boolean) {
  setIsSideFolded(isFolded);
  try {
    if (isFolded) localStorage.setItem(KEY, "1");
    else localStorage.removeItem(KEY);
  } catch {
    // Without storage the choice lasts until the page reloads.
  }
}

function readFolded(): boolean {
  try {
    return localStorage.getItem(KEY) === "1";
  } catch {
    return false;
  }
}
