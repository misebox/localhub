import { useLocation, useNavigate } from "@solidjs/router";
import { createEffect, createMemo, type Accessor } from "solid-js";
import { findThread, isUnresolved, nextUnresolved, type Thread } from "./timeline.ts";

/** The hash that stands for the first unresolved comment. */
export const FIRST_UNRESOLVED = "#unresolved";

/** The comment in the URL, if the page shows it. The page scrolls to it. */
export function createCommentTarget(threads: Accessor<readonly Thread[]>) {
  const location = useLocation();
  const navigate = useNavigate();

  const target = createMemo(() => {
    if (location.hash === FIRST_UNRESOLVED) {
      return threads().find(isUnresolved)?.root.number ?? null;
    }
    const number = Number(location.hash.slice(1));
    return findThread(threads(), number) === -1 ? null : number;
  });

  const goTo = (comment: number) =>
    navigate(`${location.pathname}${location.search}#${comment}`, {
      replace: true,
      scroll: false,
    });

  createEffect(target, (number) => {
    if (number === null) return;
    const frame = requestAnimationFrame(() => {
      const element = document.getElementById(String(number));
      const folded = element?.closest("details");
      if (folded) folded.open = true;
      element?.scrollIntoView({ block: "center" });
    });
    return () => cancelAnimationFrame(frame);
  });

  return {
    target,
    goTo,
    goToNextUnresolved(resolved: number): void {
      const next = nextUnresolved(threads(), resolved);
      if (next !== null) goTo(next);
    },
  };
}
