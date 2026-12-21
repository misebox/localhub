const IMAGE = /!\[([^\]]*)\]\((\/files\/[^)\s]+)\)/g;
const LINK = /(?<!!)\[([^\]]+)\]\((\/[^)\s]+|https?:\/\/[^)\s]+)\)/g;
const ITEM = /(^|[\s(])#(\d+)(?:\.(\d+))?\b/g;
const IMG_TAG = /(<img(?:\s+(?:src|alt|width|height)=(?:"[^"]*"|'[^']*'))+\s*\/?>)/;
const ATTRIBUTE = /(\w+)=(?:"([^"]*)"|'([^']*)')/g;
const DIMENSION = /^(\d+)(?:px)?$|^\d+%$/;
const RULE = /^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$/;

/** Enough Markdown for the mock data: paragraphs, lists, quotes, code, links, images, rules. */
export function renderMarkdown(source: string): string {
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
    return `<ul>${lines.map((line) => `<li>${renderInline(line.slice(2))}</li>`).join("")}</ul>`;
  }
  if (lines.every((line) => line.startsWith(">"))) {
    const quoted = lines.map((line) => line.replace(/^> ?/, "")).join("\n");
    return `<blockquote>${renderBlocks(quoted)}</blockquote>`;
  }
  const heading = /^(#{1,4}) (.+)$/.exec(block);
  if (heading?.[1] && heading[2]) {
    const level = heading[1].length;
    return `<h${level}>${renderInline(heading[2])}</h${level}>`;
  }
  return `<p>${lines.map(renderInline).join("<br>")}</p>`;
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
    .replace(ITEM, renderItemLink);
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
  const href = comment ? `/${id}#${comment}` : `/${id}`;
  return `${before}<a href="${href}">${label}</a>`;
}
