const waiting = new Map<Element, () => void>();
let observer: IntersectionObserver | null = null;

/** Calls `onNear` once `element` comes within a few screens of the window. Returns what stops waiting. */
export function whenNear(element: Element, onNear: () => void): () => void {
  observer ??= new IntersectionObserver(
    (entries) => {
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        waiting.get(entry.target)?.();
        stop(entry.target);
      }
    },
    { rootMargin: "2000px 0px" },
  );
  waiting.set(element, onNear);
  observer.observe(element);
  return () => stop(element);
}

function stop(element: Element): void {
  waiting.delete(element);
  observer?.unobserve(element);
}
