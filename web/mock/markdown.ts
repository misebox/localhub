import type { ItemKind } from "../src/api/types.ts";

const IMAGE = /!\[([^\]]*)\]\((\/files\/[^)\s]+)\)/g;
const LINK = /(?<!!)\[([^\]]+)\]\((\/[^)\s]+|https?:\/\/[^)\s]+)\)/g;
const ITEM = /(^|[\s(])#(\d+)(?:\.(\d+))?\b/g;
const IMG_TAG = /(<img(?:\s+(?:src|alt|width|height)=(?:"[^"]*"|'[^']*'))+\s*\/?>)/;
const ATTRIBUTE = /(\w+)=(?:"([^"]*)"|'([^']*)')/g;
const DIMENSION = /^(\d+)(?:px)?$|^\d+%$/;
const RULE = /^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$/;
const DETAILS_OPEN = /^ {0,3}<details( open)?>[ \t]*(?:<summary>(.*)<\/summary>)?\s*$/;
const DETAILS_CLOSE = /^ {0,3}<\/details>\s*$/;
const SUMMARY = /^\s*<summary>(.*)<\/summary>\s*$/;
const STRONG = /(\*\*|__)(?=\S)(.+?)(?<=\S)\1/g;
const EM = /(?<![\w*])([*_])(?=\S)(.+?)(?<=\S)\1(?![\w*])/g;
const DEL = /~~(?=\S)(.+?)(?<=\S)~~/g;
const TASK = /^\[([ xX])\] /;

/** Where a reference's path goes in an href, till its kind is known. */
const REF = "\uE000";
const REF_HREF = /\uE000(\d+)/g;

/**
 * Enough Markdown for the mock data: paragraphs, lists, task lists, quotes, code, emphasis, links, images, rules, details.
 * "#3" goes to the page of its kind, or to "/3" if `kindOf` does not know it.
 */
export function renderMarkdown(
  source: string,
  kindOf: (id: number) => ItemKind | undefined = () => undefined,
): string {
  return renderSource(source).replace(REF_HREF, (_, id: string) => {
    const kind = kindOf(Number(id));
    return kind ? `/${kind}s/${id}` : `/${id}`;
  });
}

function renderSource(source: string): string {
  const lines = source.split("\n");
  let isCode = false;
  for (const [i, line] of lines.entries()) {
    if (line.trimStart().startsWith("```")) isCode = !isCode;
    const open = isCode ? null : DETAILS_OPEN.exec(line);
    if (open)
      return renderPlain(lines.slice(0, i).join("\n")) + renderDetails(open, lines.slice(i + 1));
  }
  return renderPlain(source);
}

/** Up to the `</details>` that closes it, then the rest. */
function renderDetails(open: RegExpExecArray, lines: string[]): string {
  let depth = 0;
  let isCode = false;
  let end = lines.length;
  for (const [i, line] of lines.entries()) {
    if (line.trimStart().startsWith("```")) isCode = !isCode;
    else if (isCode) continue;
    else if (DETAILS_OPEN.test(line)) depth++;
    else if (DETAILS_CLOSE.test(line) && depth-- === 0) {
      end = i;
      break;
    }
  }
  let body = lines.slice(0, end);
  let summary = open[2];
  if (summary === undefined) {
    const first = body.findIndex((line) => line.trim() !== "");
    const match = SUMMARY.exec(body[first] ?? "");
    if (match) {
      summary = match[1] ?? "";
      body = body.slice(first + 1);
    }
  }
  const title = summary === undefined ? "" : `<summary>${renderInline(summary)}</summary>`;
  const rest = renderSource(lines.slice(end + 1).join("\n"));
  return `<details${open[1] ?? ""}>${title}${renderSource(body.join("\n"))}</details>${rest}`;
}

function renderPlain(source: string): string {
  return source
    .split(/(```[\s\S]*?```)/)
    .map((part) => (part.startsWith("```") ? renderFence(part) : renderBlocks(part)))
    .join("");
}

export function escapeHtml(text: string): string {
  return text
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
}

function renderFence(fence: string): string {
  const code = fence.replace(/^```.*\n?/, "").replace(/```$/, "");
  const open = /^```mermaid\b/.test(fence) ? '<pre class="mermaid">' : "<pre>";
  return `${open}<code>${escapeHtml(code)}</code></pre>`;
}

function renderBlocks(text: string): string {
  return text
    .split(/\n{2,}/)
    .map((block) => block.trim())
    .filter(Boolean)
    .map(renderBlock)
    .join("");
}

function renderBlock(block: string): string {
  const lines = block.split("\n");
  const rule = lines.findIndex((line) => RULE.test(line));
  if (rule !== -1) {
    const before = renderBlocks(lines.slice(0, rule).join("\n"));
    return `${before}<hr>${renderBlocks(lines.slice(rule + 1).join("\n"))}`;
  }
  if (lines.every((line) => line.startsWith("- "))) {
    const items = lines.map((line) => line.slice(2));
    const open = items.some((item) => TASK.test(item)) ? '<ul class="contains-task-list">' : "<ul>";
    return `${open}${items.map(renderItem).join("")}</ul>`;
  }
  if (lines.every((line) => line.startsWith(">"))) {
    const quoted = lines.map((line) => line.replace(/^> ?/, "")).join("\n");
    return `<blockquote>${renderBlocks(quoted)}</blockquote>`;
  }
  const heading = /^(#{1,6}) (.+)$/.exec(block);
  if (heading?.[1] && heading[2]) {
    const level = heading[1].length;
    return `<h${level}>${renderInline(heading[2])}</h${level}>`;
  }
  return `<p>${lines.map(renderInline).join("<br>")}</p>`;
}

function renderItem(text: string): string {
  const task = TASK.exec(text);
  if (!task) return `<li>${renderInline(text)}</li>`;
  const checked = task[1] === " " ? "" : " checked";
  const rest = renderInline(text.slice(task[0].length));
  return `<li class="task"><input type="checkbox" disabled${checked}> ${rest}</li>`;
}

function renderInline(text: string): string {
  return text
    .split(/(`[^`]+`)/)
    .map((part) =>
      part.startsWith("`") && part.length > 1
        ? `<code>${escapeHtml(part.slice(1, -1))}</code>`
        : part
            .split(IMG_TAG)
            .map((piece, i) => (i % 2 === 1 ? renderImgTag(piece) : renderText(piece)))
            .join(""),
    )
    .join("");
}

function renderText(text: string): string {
  return escapeHtml(text)
    .replace(IMAGE, '<img src="$2" alt="$1">')
    .replace(LINK, '<a href="$2">$1</a>')
    .replace(ITEM, renderItemLink)
    .replace(STRONG, "<strong>$2</strong>")
    .replace(EM, "<em>$2</em>")
    .replace(DEL, "<del>$1</del>");
}

/** `<img>` of an attached file with alt, width and height, each once; otherwise text. */
function renderImgTag(tag: string): string {
  const values = new Map<string, string>();
  for (const [, name = "", double, single] of tag.matchAll(ATTRIBUTE)) {
    if (values.has(name)) return escapeHtml(tag);
    values.set(name, double ?? single ?? "");
  }
  const src = values.get("src") ?? "";
  if (!src.startsWith("/files/") || /[\s\\]/.test(src)) return escapeHtml(tag);
  let html = `<img src="${escapeHtml(src)}" alt="${escapeHtml(values.get("alt") ?? "")}"`;
  for (const name of ["width", "height"]) {
    const value = values.get(name);
    if (value === undefined) continue;
    const match = DIMENSION.exec(value);
    if (!match) return escapeHtml(tag);
    html += ` ${name}="${match[1] ?? value}"`;
  }
  return `${html}>`;
}

function renderItemLink(_: string, before: string, id: string, comment?: string): string {
  const label = comment ? `#${id}.${comment}` : `#${id}`;
  const href = comment ? `${REF}${id}#${comment}` : `${REF}${id}`;
  return `${before}<a href="${href}">${label}</a>`;
}
