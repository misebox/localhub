/** The text as a Markdown quote, with a blank line after it for the answer. */
export function quoteText(text: string): string {
  const lines = text.trim().split(/\r?\n/);
  if (lines.length === 1 && lines[0] === "") return "";
  return `${lines.map((line) => (line === "" ? ">" : `> ${line}`)).join("\n")}\n\n`;
}

/** The selected text of the comment in `thread` where the selection starts, or "". */
export function selectedText(thread: Element): string {
  const selection = document.getSelection();
  if (!selection || selection.rangeCount === 0 || selection.isCollapsed) return "";
  const range = selection.getRangeAt(0);
  const { startContainer } = range;
  const start = startContainer instanceof Element ? startContainer : startContainer.parentElement;
  const comment = start?.closest(".prose");
  if (!comment || !thread.contains(comment)) return "";
  // A triple click selects up to the start of the element after the comment.
  if (!comment.contains(range.endContainer)) range.setEnd(comment, comment.childNodes.length);
  return selection.toString();
}
