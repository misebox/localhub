import { escapeHtml } from "./markdown.ts";

const TOKEN =
  /(?<comment>\/\/.*)|(?<string>"(?:[^"\\]|\\.)*")|(?<keyword>\b(?:async|await|const|export|function|if|import|from|interface|let|new|return|throw)\b)|(?<number>\b\d+\b)/g;

/** A line of code as HTML. */
export function highlight(line: string): string {
  const text = line.replace(/\n$/, "");
  let html = "";
  let end = 0;
  for (const match of text.matchAll(TOKEN)) {
    const kind = Object.entries(match.groups ?? {}).find(([, value]) => value !== undefined)?.[0];
    html += escapeHtml(text.slice(end, match.index));
    html += `<span class="hl-${kind}">${escapeHtml(match[0])}</span>`;
    end = match.index + match[0].length;
  }
  return html + escapeHtml(text.slice(end));
}
