/**
 * Draws each Mermaid block (`pre.mermaid`, from the server's Markdown) in a frame of
 * `/mermaid.html` beside it. The frame is sandboxed without allow-same-origin, so the
 * Mermaid code it loads from a CDN cannot reach lh. The block shows until the diagram is
 * drawn, and stays if it cannot be (offline, or a mistake in the diagram).
 */
export function drawMermaidBlocks(root: HTMLElement): void {
  const drawAll = () => {
    for (const block of root.querySelectorAll<HTMLElement>("pre.mermaid:not([data-drawn])")) {
      block.dataset["drawn"] = "";
      draw(block);
    }
  };
  new MutationObserver(drawAll).observe(root, { childList: true, subtree: true });
  drawAll();
}

function draw(block: HTMLElement): void {
  const frame = document.createElement("iframe");
  frame.className = "mermaid-frame";
  frame.title = "Diagram";
  frame.setAttribute("sandbox", "allow-scripts");
  frame.loading = "eager";
  frame.src = "/mermaid.html";
  frame.hidden = true;

  const answer = (event: MessageEvent) => {
    if (event.source !== frame.contentWindow) return;
    const data: unknown = event.data;
    if (typeof data !== "object" || data === null) return;
    if ("ready" in data) {
      frame.contentWindow?.postMessage({ source: block.textContent }, "*");
    } else if ("height" in data && typeof data.height === "number") {
      frame.style.height = `${data.height}px`;
      frame.hidden = false;
      block.hidden = true;
    } else if ("error" in data) {
      removeEventListener("message", answer);
      frame.remove();
    }
  };
  addEventListener("message", answer);
  // The frame goes when its block does, and stops listening then.
  new MutationObserver((_, observer) => {
    if (block.isConnected) return;
    observer.disconnect();
    removeEventListener("message", answer);
    frame.remove();
  }).observe(document.body, { childList: true, subtree: true });
  block.after(frame);
}
