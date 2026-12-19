import type { JSX } from "@solidjs/web";
import { createSignal, Show } from "solid-js";
import { Dialog } from "../ui";

/** The images that open larger when clicked: those in written text and in file previews, but not inside links. */
const ZOOMABLE = ".prose img, .preview img";

function zoomableImage(target: EventTarget | null): HTMLImageElement | null {
  if (!(target instanceof HTMLImageElement)) return null;
  if (!target.matches(ZOOMABLE) || target.closest("a")) return null;
  return target;
}

/** Wraps the page: a click on one of its images shows the image as large as the window allows. */
export function ImageViewer(props: { children: JSX.Element }) {
  const [shown, setShown] = createSignal<{ src: string; alt: string } | null>(null);
  return (
    <div
      onClick={(event) => {
        const image = zoomableImage(event.target);
        if (image) setShown({ src: image.currentSrc || image.src, alt: image.alt });
      }}
    >
      {props.children}
      <Dialog
        open={shown() !== null}
        onClose={() => setShown(null)}
        class="image-viewer"
        aria-label="Image"
      >
        <Show when={shown()}>
          {(image) => (
            <button type="button" class="image-viewer-close" onClick={() => setShown(null)}>
              <img src={image().src} alt={image().alt} />
            </button>
          )}
        </Show>
      </Dialog>
    </div>
  );
}
