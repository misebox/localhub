import { render } from "@solidjs/web";
import { App } from "./App.tsx";
import "./soluid.css";
import "./app.css";
import { drawMermaidBlocks } from "./mermaid.ts";

const root = document.getElementById("app");
if (!root) throw new Error("index.html has no #app");
render(() => <App />, root);
drawMermaidBlocks(root);
