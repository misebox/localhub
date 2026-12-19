// Draws one Mermaid diagram for the page that frames it. The frame is sandboxed
// without allow-same-origin, so the code from the CDN cannot reach lh or its API.
"use strict";

const MERMAID = "https://cdn.jsdelivr.net/npm/mermaid@13.0.0/dist/mermaid.esm.min.mjs";

let loaded = null;

function tell(message) {
  parent.postMessage(message, "*");
}

addEventListener("message", async (event) => {
  if (event.source !== parent || typeof event.data?.source !== "string") return;
  try {
    loaded ??= import(MERMAID).then((module) => module.default);
    const mermaid = await loaded;
    const isDark = matchMedia("(prefers-color-scheme: dark)").matches;
    mermaid.initialize({ startOnLoad: false, securityLevel: "strict", theme: isDark ? "dark" : "neutral" });
    const { svg } = await mermaid.render("diagram", event.data.source);
    document.body.innerHTML = svg;
    // Tell the height now: Chrome does not render a frame out of view, so a
    // ResizeObserver alone would not fire until the frame is scrolled to.
    const tellHeight = () => tell({ height: document.body.scrollHeight });
    tellHeight();
    new ResizeObserver(tellHeight).observe(document.body);
  } catch (error) {
    tell({ error: String(error) });
  }
});

tell({ ready: true });
