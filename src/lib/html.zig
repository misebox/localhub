//! HTML building blocks for the pages `--web` writes: escaping, the page
//! frame with the top bar, a small Markdown renderer, and opening a browser.

const std = @import("std");
const builtin = @import("builtin");
const ids = @import("ids.zig");
const refs = @import("refs.zig");
const Io = std.Io;

pub fn escaped(w: *Io.Writer, s: []const u8) !void {
    var start: usize = 0;
    for (s, 0..) |c, i| {
        const rep: []const u8 = switch (c) {
            '&' => "&amp;",
            '<' => "&lt;",
            '>' => "&gt;",
            '"' => "&quot;",
            '\'' => "&#39;",
            else => continue,
        };
        try w.writeAll(s[start..i]);
        try w.writeAll(rep);
        start = i + 1;
    }
    try w.writeAll(s[start..]);
}

test escaped {
    var buf: [64]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    try escaped(&w, "<a href=\"x\">&'</a>");
    try std.testing.expectEqualStrings("&lt;a href=&quot;x&quot;&gt;&amp;&#39;&lt;/a&gt;", w.buffered());
}

pub const Section = enum { home, issues, reviews };

/// Everything up to the page's own content: head, styles and the top bar
/// with "LocalHub", the repository name and links to the other pages.
pub fn pageStart(w: *Io.Writer, title: []const u8, repository: []const u8, current: ?Section) !void {
    try w.writeAll("<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n<title>");
    try escaped(w, title);
    try w.writeAll(" · LocalHub</title>\n<style>" ++ css ++ "</style>\n</head>\n<body>\n<header class=\"top\"><div class=\"inner\">\n<a class=\"brand\" href=\"/\"><span class=\"mark\"></span>LocalHub</a>");
    if (repository.len > 0) {
        try w.writeAll("<span class=\"repo\">");
        try escaped(w, repository);
        try w.writeAll("</span>");
    }
    try w.writeAll("\n<nav>");
    for ([_]struct { Section, []const u8, []const u8 }{
        .{ .home, "/", "Overview" },
        .{ .issues, "/issues?status=open", "Issues" },
        .{ .reviews, "/reviews?state=all", "Reviews" },
    }) |item| {
        try w.print("<a href=\"{s}\"{s}>{s}</a>", .{ item[1], if (item[0] == current) " class=\"current\"" else "", item[2] });
    }
    try w.writeAll("</nav>\n</div></header>\n<main>\n");
}

/// mermaid stays on one major version, whose API the script below uses;
/// rusterd follows its latest release.
const mermaid_url = "https://cdn.jsdelivr.net/npm/mermaid@12/dist/mermaid.esm.min.mjs";
const rusterd_url = "https://cdn.jsdelivr.net/npm/rusterd@latest/rusterd.js";
/// Colors code; its grammars load on demand.
const shiki_url = "https://esm.sh/shiki@3";

/// Closes the page. The script draws ```mermaid and ```erd blocks, loading
/// mermaid or rusterd from the CDN only when the page has such a block; a
/// block it cannot draw keeps its source and gets the reason below it. It
/// also asks the server every 2 seconds whether .localhub/ changed, and
/// reloads the page when it did.
pub fn pageEnd(w: *Io.Writer) !void {
    try w.writeAll(
        \\</main>
        \\<script type="module">
        \\function failed(el, message) {
        \\  const p = document.createElement("p");
        \\  p.className = "muted";
        \\  p.textContent = message;
        \\  el.appendChild(p);
        \\}
        \\async function drawMermaid(blocks) {
        \\  let mermaid;
        \\  try {
        \\    mermaid = (await import("
    ++ mermaid_url ++
        \\")).default;
        \\  } catch (e) {
        \\    blocks.forEach((el) => failed(el, "mermaid could not be loaded"));
        \\    return;
        \\  }
        \\  const dark = matchMedia("(prefers-color-scheme: dark)").matches;
        \\  mermaid.initialize({ startOnLoad: false, securityLevel: "strict", theme: dark ? "dark" : "default" });
        \\  let n = 0;
        \\  for (const el of blocks) {
        \\    try {
        \\      const { svg } = await mermaid.render("lh-mermaid-" + n++, el.textContent);
        \\      el.innerHTML = svg;
        \\    } catch (e) {
        \\      failed(el, String((e && e.message) || e));
        \\    }
        \\  }
        \\}
        \\async function drawErd(blocks) {
        \\  let rusterd;
        \\  try {
        \\    rusterd = await import("
    ++ rusterd_url ++
        \\");
        \\    await rusterd.default();
        \\  } catch (e) {
        \\    blocks.forEach((el) => failed(el, "rusterd could not be loaded"));
        \\    return;
        \\  }
        \\  for (const el of blocks) {
        \\    try {
        \\      el.innerHTML = rusterd.erdToSvg(el.textContent);
        \\    } catch (message) {
        \\      failed(el, String(message));
        \\    }
        \\  }
        \\}
        \\// Put shiki's tokens for one line into `el`, as text in colored spans.
        \\function paint(el, tokens) {
        \\  el.textContent = "";
        \\  for (const t of tokens) {
        \\    const span = document.createElement("span");
        \\    span.textContent = t.content;
        \\    if (t.color) span.style.color = t.color;
        \\    if (t.fontStyle & 1) span.style.fontStyle = "italic";
        \\    if (t.fontStyle & 2) span.style.fontWeight = "600";
        \\    el.appendChild(span);
        \\  }
        \\}
        \\// Code blocks with a language, and the lines of a file page. Code in a
        \\// language shiki does not know stays as it is.
        \\async function highlight(blocks, table) {
        \\  let shiki;
        \\  try {
        \\    shiki = await import("
    ++ shiki_url ++
        \\");
        \\  } catch (e) {
        \\    return;
        \\  }
        \\  const theme = matchMedia("(prefers-color-scheme: dark)").matches ? "github-dark" : "github-light";
        \\  for (const code of blocks) {
        \\    try {
        \\      const { tokens } = await shiki.codeToTokens(code.textContent.replace(/\n$/, ""), { lang: code.dataset.lang, theme });
        \\      code.textContent = "";
        \\      tokens.forEach((line, i) => {
        \\        const span = document.createElement("span");
        \\        paint(span, line);
        \\        code.appendChild(span);
        \\        if (i < tokens.length - 1) code.appendChild(document.createTextNode("\n"));
        \\      });
        \\    } catch (e) {}
        \\  }
        \\  if (table) {
        \\    const cells = [...table.querySelectorAll("td.code")];
        \\    try {
        \\      const { tokens } = await shiki.codeToTokens(cells.map((c) => c.textContent).join("\n"), { lang: table.dataset.lang, theme });
        \\      cells.forEach((c, i) => { if (tokens[i]) paint(c, tokens[i]); });
        \\    } catch (e) {}
        \\  }
        \\}
        \\const codeBlocks = [...document.querySelectorAll("pre code[data-lang]")];
        \\const fileTable = document.querySelector("table.blob[data-lang]");
        \\if (codeBlocks.length > 0 || fileTable) highlight(codeBlocks, fileTable);
        \\const mermaidBlocks = [...document.querySelectorAll('.diagram[data-kind="mermaid"]')];
        \\const erdBlocks = [...document.querySelectorAll('.diagram[data-kind="erd"]')];
        \\if (mermaidBlocks.length > 0) drawMermaid(mermaidBlocks);
        \\if (erdBlocks.length > 0) drawErd(erdBlocks);
        \\</script>
        \\<script>
        \\(() => {
        \\  let last = null;
        \\  // Something typed or a form opened: reload once it is done with.
        \\  const busy = () =>
        \\    [...document.querySelectorAll("textarea")].some((t) => t.value.trim() !== "") ||
        \\    document.querySelector("details.merge[open]") !== null;
        \\  async function poll() {
        \\    try {
        \\      const res = await fetch("/_state", { cache: "no-store" });
        \\      if (res.ok) {
        \\        const now = await res.text();
        \\        if (last !== null && now !== last && !busy()) location.reload();
        \\        if (last === null || !busy()) last = now;
        \\      }
        \\    } catch (e) {
        \\      // lh serve is stopped or restarting; keep asking.
        \\    }
        \\    setTimeout(poll, 2000);
        \\  }
        \\  poll();
        \\})();
        \\// Cmd+Enter or Ctrl+Enter posts the form; not while an IME converts.
        \\document.addEventListener("keydown", (e) => {
        \\  if (e.key !== "Enter" || !(e.metaKey || e.ctrlKey) || e.isComposing || e.repeat) return;
        \\  if (!e.target.matches("form.composer textarea")) return;
        \\  e.preventDefault();
        \\  e.target.form.requestSubmit();
        \\});
        \\</script>
        \\</body>
        \\</html>
        \\
    );
}

/// A branch name, linked to its files ("/tree/<branch>").
pub fn branchLink(w: *Io.Writer, branch: []const u8) !void {
    try w.writeAll("<a class=\"branch\" href=\"/tree/");
    try refs.writeEncoded(w, branch);
    try w.writeAll("\"><code>");
    try escaped(w, branch);
    try w.writeAll("</code></a>");
}

/// A file in a tree drawn by `writeFileTree`.
pub const TreeFile = struct {
    path: []const u8,
    href: []const u8,
    /// "added", "modified", "deleted" or "renamed" for a file the review
    /// covers; "" for one it does not.
    change: []const u8 = "",
    /// Findings on it.
    count: usize = 0,
};

const TreeDir = struct {
    name: []const u8,
    dirs: std.ArrayList(*TreeDir) = .empty,
    files: std.ArrayList(TreeFile) = .empty,
    /// It holds a changed file somewhere below: shown open.
    changed: bool = false,

    fn dir(self: *TreeDir, arena: std.mem.Allocator, name: []const u8) !*TreeDir {
        for (self.dirs.items) |d| {
            if (std.mem.eql(u8, d.name, name)) return d;
        }
        const d = try arena.create(TreeDir);
        d.* = .{ .name = name };
        try self.dirs.append(arena, d);
        return d;
    }
};

/// `list` as a tree of directories, each folded unless it holds a changed
/// file. A directory with only one directory in it shares its line ("src/cmd/").
/// `scroll`: limit the height and scroll.
pub fn writeFileTree(arena: std.mem.Allocator, w: *Io.Writer, list: []const TreeFile, scroll: bool) !void {
    var root: TreeDir = .{ .name = "" };
    for (list) |f| {
        var d = &root;
        var it = std.mem.splitScalar(u8, f.path, '/');
        var part = it.first();
        while (it.next()) |next| : (part = next) {
            if (f.change.len > 0) d.changed = true;
            d = try d.dir(arena, part);
        }
        if (f.change.len > 0) d.changed = true;
        try d.files.append(arena, f);
    }
    try w.print("<div class=\"tree{s}\">\n", .{if (scroll) " scroll" else ""});
    try writeTreeDir(w, &root);
    try w.writeAll("</div>\n");
}

fn writeTreeDir(w: *Io.Writer, d: *TreeDir) !void {
    std.mem.sort(*TreeDir, d.dirs.items, {}, struct {
        fn lt(_: void, a: *TreeDir, b: *TreeDir) bool {
            return std.mem.lessThan(u8, a.name, b.name);
        }
    }.lt);
    std.mem.sort(TreeFile, d.files.items, {}, struct {
        fn lt(_: void, a: TreeFile, b: TreeFile) bool {
            return std.mem.lessThan(u8, a.path, b.path);
        }
    }.lt);
    try w.writeAll("<ul>\n");
    for (d.dirs.items) |first| {
        var sub = first;
        try w.print("<li><details{s}><summary>", .{if (first.changed) " open" else ""});
        try escaped(w, sub.name);
        while (sub.files.items.len == 0 and sub.dirs.items.len == 1) {
            sub = sub.dirs.items[0];
            try w.writeAll("/");
            try escaped(w, sub.name);
        }
        try w.writeAll("/</summary>\n");
        try writeTreeDir(w, sub);
        try w.writeAll("</details></li>\n");
    }
    for (d.files.items) |f| {
        const name = f.path[if (std.mem.findScalarLast(u8, f.path, '/')) |i| i + 1 else 0..];
        try w.print("<li class=\"f{s}\"><a href=\"", .{if (f.change.len > 0) " changed" else ""});
        try escaped(w, f.href);
        try w.writeAll("\">");
        try escaped(w, name);
        try w.writeAll("</a>");
        if (f.change.len > 0) try w.print(" <span class=\"chg {s}\" title=\"{s}\">{c}</span>", .{ f.change, f.change, std.ascii.toUpper(f.change[0]) });
        if (f.count > 0) try w.print(" <span class=\"count\">{d}</span>", .{f.count});
        try w.writeAll("</li>\n");
    }
    try w.writeAll("</ul>\n");
}

test writeFileTree {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var aw: Io.Writer.Allocating = .init(arena);
    try writeFileTree(arena, &aw.writer, &.{
        .{ .path = "src/cmd/b.zig", .href = "#f1", .change = "modified", .count = 2 },
        .{ .path = "README.md", .href = "/blob/x/README.md" },
        .{ .path = "src/cmd/a.zig", .href = "#f0", .change = "added" },
        .{ .path = "docs/x.md", .href = "/blob/x/docs/x.md" },
    }, true);
    try std.testing.expectEqualStrings(
        \\<div class="tree scroll">
        \\<ul>
        \\<li><details><summary>docs/</summary>
        \\<ul>
        \\<li class="f"><a href="/blob/x/docs/x.md">x.md</a></li>
        \\</ul>
        \\</details></li>
        \\<li><details open><summary>src/cmd/</summary>
        \\<ul>
        \\<li class="f changed"><a href="#f0">a.zig</a> <span class="chg added" title="added">A</span></li>
        \\<li class="f changed"><a href="#f1">b.zig</a> <span class="chg modified" title="modified">M</span> <span class="count">2</span></li>
        \\</ul>
        \\</details></li>
        \\<li class="f"><a href="/blob/x/README.md">README.md</a></li>
        \\</ul>
        \\</div>
        \\
    , aw.written());
}

/// A status word as a colored label.
pub fn label(w: *Io.Writer, text: []const u8) !void {
    try w.writeAll("<span class=\"label s-");
    try escaped(w, text);
    try w.writeAll("\">");
    try escaped(w, text);
    try w.writeAll("</span>");
}

// ── Markdown ───────────────────────────────────────────────────────

/// Headings, paragraphs (line breaks kept), "-"/"*" and "1." lists, fenced
/// code, and inline `code`, **bold**, [links](https://...) and references
/// such as issue#3 or @src/a.zig:10 (see refs.zig), whose left-out parts
/// come from `ctx`. Everything else is shown as text; raw HTML is escaped.
pub fn markdown(w: *Io.Writer, text: []const u8, ctx: refs.Context) !void {
    const List = enum { none, ul, ol };
    var list: List = .none;
    var in_para = false;
    var in_code = false;
    var in_diagram = false;
    var in_indent = false;
    // Blank lines inside an indented code block, written if it goes on.
    var blank_lines: usize = 0;

    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        const trimmed = std.mem.trim(u8, line, " \t");

        if (std.mem.startsWith(u8, trimmed, "```")) {
            if (in_code) {
                try w.writeAll(if (in_diagram) "</code></pre></div>\n" else "</code></pre>\n");
                in_code = false;
                in_diagram = false;
            } else {
                try closeBlocks(w, &in_para, &list);
                const lang = std.mem.trim(u8, trimmed[3..], " \t");
                // The page script draws these; the source stays if it cannot.
                in_diagram = std.mem.eql(u8, lang, "mermaid") or std.mem.eql(u8, lang, "erd");
                if (in_diagram) {
                    try w.print("<div class=\"diagram\" data-kind=\"{s}\"><pre><code>", .{lang});
                } else if (codeLang(lang)) |l| {
                    // The page script colors it when it knows the language.
                    try w.print("<pre><code data-lang=\"{s}\">", .{l});
                } else {
                    try w.writeAll("<pre><code>");
                }
                in_code = true;
            }
            continue;
        }
        if (in_code) {
            try escaped(w, line);
            try w.writeAll("\n");
            continue;
        }
        // Lines indented by 4 spaces or a tab, not inside a paragraph or list.
        if (indentedCode(line)) |code| {
            if (in_indent or (!in_para and list == .none)) {
                if (!in_indent) try w.writeAll("<pre><code>");
                for (0..blank_lines) |_| try w.writeAll("\n");
                blank_lines = 0;
                in_indent = true;
                try escaped(w, code);
                try w.writeAll("\n");
                continue;
            }
        }
        if (trimmed.len == 0) {
            if (in_indent) {
                blank_lines += 1;
                continue;
            }
            try closeBlocks(w, &in_para, &list);
            continue;
        }
        if (in_indent) {
            try w.writeAll("</code></pre>\n");
            in_indent = false;
            blank_lines = 0;
        }
        // A table: a row of cells, then a row of dashes under them.
        if (std.mem.findScalar(u8, trimmed, '|') != null) {
            var aligns: [max_cells]Align = undefined;
            if (it.peek()) |next| if (delimiterRow(std.mem.trim(u8, next, " \t\r"), &aligns)) |columns| {
                _ = it.next();
                try closeBlocks(w, &in_para, &list);
                try w.writeAll("<table class=\"md\">\n<thead>");
                try tableRow(w, trimmed, aligns[0..columns], "th", ctx);
                try w.writeAll("</thead>\n<tbody>\n");
                while (it.peek()) |row_raw| {
                    const row = std.mem.trim(u8, row_raw, " \t\r");
                    if (row.len == 0 or std.mem.findScalar(u8, row, '|') == null) break;
                    _ = it.next();
                    try tableRow(w, row, aligns[0..columns], "td", ctx);
                }
                try w.writeAll("</tbody>\n</table>\n");
                continue;
            };
        }
        if (headingLevel(trimmed)) |level| {
            try closeBlocks(w, &in_para, &list);
            try w.print("<h{d}>", .{level + 1});
            try inline_(w, std.mem.trim(u8, trimmed[level + 1 ..], " \t"), ctx);
            try w.print("</h{d}>\n", .{level + 1});
            continue;
        }
        const item: ?struct { List, []const u8 } = if (std.mem.startsWith(u8, trimmed, "- ") or std.mem.startsWith(u8, trimmed, "* "))
            .{ .ul, trimmed[2..] }
        else if (orderedItem(trimmed)) |rest| .{ .ol, rest } else null;
        if (item) |it_| {
            if (in_para) {
                try w.writeAll("</p>\n");
                in_para = false;
            }
            if (list != it_[0]) {
                try closeList(w, &list);
                try w.writeAll(if (it_[0] == .ul) "<ul>\n" else "<ol>\n");
                list = it_[0];
            }
            try w.writeAll("<li>");
            try inline_(w, it_[1], ctx);
            try w.writeAll("</li>\n");
            continue;
        }
        try closeList(w, &list);
        if (in_para) {
            try w.writeAll("<br>\n");
        } else {
            try w.writeAll("<p>");
            in_para = true;
        }
        try inline_(w, trimmed, ctx);
    }
    if (in_code) try w.writeAll(if (in_diagram) "</code></pre></div>\n" else "</code></pre>\n");
    if (in_indent) try w.writeAll("</code></pre>\n");
    try closeBlocks(w, &in_para, &list);
}

/// The language of a code block from its fence ("zig title=x" -> "zig"),
/// if it is a plain name.
fn codeLang(info: []const u8) ?[]const u8 {
    const name = info[0 .. std.mem.findAny(u8, info, " \t{") orelse info.len];
    if (name.len == 0 or name.len > 32) return null;
    for (name) |c| {
        if (!std.ascii.isAlphanumeric(c) and std.mem.findScalar(u8, "+-_#.", c) == null) return null;
    }
    return name;
}

/// The code in a line indented by 4 spaces or a tab, or null.
fn indentedCode(line: []const u8) ?[]const u8 {
    if (std.mem.startsWith(u8, line, "    ")) return line[4..];
    if (std.mem.startsWith(u8, line, "\t")) return line[1..];
    return null;
}

const max_cells = 64;
const Align = enum { none, left, center, right };

/// The cells of "| a | b |" or "a | b"; "\|" does not split.
fn splitCells(row: []const u8, out: *[max_cells][]const u8) usize {
    var s = row;
    if (std.mem.startsWith(u8, s, "|")) s = s[1..];
    if (std.mem.endsWith(u8, s, "|") and !std.mem.endsWith(u8, s, "\\|")) s = s[0 .. s.len - 1];
    var n: usize = 0;
    var start: usize = 0;
    var i: usize = 0;
    while (i <= s.len) : (i += 1) {
        if (i < s.len and s[i] == '\\') {
            i += 1;
            continue;
        }
        if (i == s.len or s[i] == '|') {
            if (n == max_cells) break;
            out[n] = std.mem.trim(u8, s[start..@min(i, s.len)], " \t");
            n += 1;
            start = i + 1;
        }
    }
    return n;
}

/// The number of columns of a row such as "|---|:-:|--:|", with their
/// alignment in `aligns`; null if it is not one.
fn delimiterRow(row: []const u8, aligns: *[max_cells]Align) ?usize {
    if (std.mem.findScalar(u8, row, '-') == null) return null;
    var cells: [max_cells][]const u8 = undefined;
    const n = splitCells(row, &cells);
    if (n == 0) return null;
    for (cells[0..n], aligns[0..n]) |c, *a| {
        if (c.len == 0) return null;
        const left = c[0] == ':';
        const right = c[c.len - 1] == ':';
        const dashes = c[@intFromBool(left) .. c.len - @intFromBool(right and c.len > 1)];
        if (dashes.len == 0) return null;
        for (dashes) |d| if (d != '-') return null;
        a.* = if (left and right) .center else if (right) .right else if (left) .left else .none;
    }
    return n;
}

fn tableRow(w: *Io.Writer, row: []const u8, aligns: []const Align, tag: []const u8, ctx: refs.Context) !void {
    var cells: [max_cells][]const u8 = undefined;
    const n = splitCells(row, &cells);
    try w.writeAll("<tr>");
    for (aligns, 0..) |a, i| {
        if (a == .none) {
            try w.print("<{s}>", .{tag});
        } else {
            try w.print("<{s} class=\"al-{s}\">", .{ tag, @tagName(a) });
        }
        if (i < n) {
            // "\|" is a "|" in the cell, also inside `code`.
            var buf: [4096]u8 = undefined;
            const cell = cells[i];
            if (cell.len <= buf.len) {
                const len = std.mem.replace(u8, cell, "\\|", "|", &buf);
                try inline_(w, buf[0 .. cell.len - len], ctx);
            } else {
                try inline_(w, cell, ctx);
            }
        }
        try w.print("</{s}>", .{tag});
    }
    try w.writeAll("</tr>\n");
}

fn closeBlocks(w: *Io.Writer, in_para: *bool, list: anytype) !void {
    if (in_para.*) {
        try w.writeAll("</p>\n");
        in_para.* = false;
    }
    try closeList(w, list);
}

fn closeList(w: *Io.Writer, list: anytype) !void {
    switch (list.*) {
        .none => {},
        .ul => try w.writeAll("</ul>\n"),
        .ol => try w.writeAll("</ol>\n"),
    }
    list.* = .none;
}

/// 0 for "# x" up to 5 for "###### x"; null if not a heading.
fn headingLevel(line: []const u8) ?usize {
    var n: usize = 0;
    while (n < line.len and line[n] == '#') n += 1;
    if (n == 0 or n > 6 or n >= line.len or line[n] != ' ') return null;
    return n - 1;
}

/// "12. text" -> "text".
fn orderedItem(line: []const u8) ?[]const u8 {
    var n: usize = 0;
    while (n < line.len and std.ascii.isDigit(line[n])) n += 1;
    if (n == 0 or n + 1 >= line.len or line[n] != '.' or line[n + 1] != ' ') return null;
    return line[n + 2 ..];
}

/// One line or paragraph of Markdown: `code`, **bold**, [links](...) and references.
pub fn inline_(w: *Io.Writer, s: []const u8, ctx: refs.Context) !void {
    var i: usize = 0;
    var plain: usize = 0;
    while (i < s.len) {
        const c = s[i];
        const word_start = i == 0 or !(std.ascii.isAlphanumeric(s[i - 1]) or s[i - 1] == '_');
        if ((c == 'i' or c == 'r' or c == '@') and word_start) {
            var id_buf: ids.Buf = undefined;
            if (refs.parse(s[i..], &id_buf)) |r| {
                if (try reference(w, s[plain..i], s[i .. i + r.len], r, ctx)) {
                    i += r.len;
                    plain = i;
                    continue;
                }
            }
        }
        if (c == '`') {
            if (std.mem.findScalarPos(u8, s, i + 1, '`')) |end| {
                try escaped(w, s[plain..i]);
                try w.writeAll("<code>");
                try escaped(w, s[i + 1 .. end]);
                try w.writeAll("</code>");
                i = end + 1;
                plain = i;
                continue;
            }
        } else if (c == '*' and i + 1 < s.len and s[i + 1] == '*') {
            if (std.mem.findPos(u8, s, i + 2, "**")) |end| {
                if (end > i + 2) {
                    try escaped(w, s[plain..i]);
                    try w.writeAll("<strong>");
                    try escaped(w, s[i + 2 .. end]);
                    try w.writeAll("</strong>");
                    i = end + 2;
                    plain = i;
                    continue;
                }
            }
        } else if (c == '[') {
            if (link(s[i..])) |l| {
                try escaped(w, s[plain..i]);
                try w.writeAll("<a href=\"");
                try escaped(w, l.url);
                try w.writeAll("\">");
                try escaped(w, l.text);
                try w.writeAll("</a>");
                i += l.len;
                plain = i;
                continue;
            }
        }
        i += 1;
    }
    try escaped(w, s[plain..]);
}

/// Write `before` and then `text` as a link to what `r` points at. False,
/// writing nothing, if no branch is known for a file reference.
fn reference(w: *Io.Writer, before: []const u8, text: []const u8, r: refs.Ref, ctx: refs.Context) !bool {
    if (r.path) |path| {
        const branch = ctx.branchFor(r) orelse return false;
        try escaped(w, before);
        try w.writeAll("<a class=\"ref\" href=\"");
        try refs.writeBlobHref(w, branch, path, r.first, r.last);
    } else {
        const kind = r.kind orelse return false;
        try escaped(w, before);
        try w.print("<a class=\"ref\" href=\"/{s}s/{d}", .{ @tagName(kind), std.fmt.parseInt(u32, r.id, 10) catch 0 });
    }
    try w.writeAll("\">");
    try escaped(w, text);
    try w.writeAll("</a>");
    return true;
}

/// "[text](url)" at the start of `s`.
fn link(s: []const u8) ?struct { text: []const u8, url: []const u8, len: usize } {
    const close = std.mem.find(u8, s, "](") orelse return null;
    const end = std.mem.findScalarPos(u8, s, close + 2, ')') orelse return null;
    const url = s[close + 2 .. end];
    if (!safeUrl(url)) return null;
    if (std.mem.findScalar(u8, s[1..close], ']') != null) return null;
    return .{ .text = s[1..close], .url = url, .len = end + 1 };
}

/// http and https URLs, and paths on the site such as "/issues/2" or
/// "/blob/main/src/x.zig#L3". These carry no host, so they keep working
/// when lh serve's address changes. Other schemes, and "//host" which
/// leaves the site, are refused.
fn safeUrl(url: []const u8) bool {
    if (std.mem.startsWith(u8, url, "https://") or std.mem.startsWith(u8, url, "http://")) return true;
    if (url.len == 0 or url[0] == '\\' or std.mem.startsWith(u8, url, "//") or std.mem.startsWith(u8, url, "/\\")) return false;
    for (url) |c| switch (c) {
        ':' => return false,
        '/', '?', '#' => return true,
        else => if (std.ascii.isControl(c)) return false,
    };
    return true;
}

test safeUrl {
    try std.testing.expect(safeUrl("https://example.com"));
    try std.testing.expect(safeUrl("/blob/main/src/a.zig#L3-L5"));
    try std.testing.expect(safeUrl("/issues/2"));
    try std.testing.expect(safeUrl("/blob/x/a:b.txt"));
    try std.testing.expect(!safeUrl("javascript:x"));
    try std.testing.expect(!safeUrl("//evil.example"));
    try std.testing.expect(!safeUrl("/\\evil.example"));
    try std.testing.expect(!safeUrl(""));
}

test markdown {
    var buf: [1024]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    try markdown(&w,
        \\## Description
        \\
        \\Line one
        \\line <two> with `a<b` and **bold**
        \\- item [site](https://example.com) [a.zig:3](/blob/main/a.zig#L3)
        \\- [bad](javascript:x)
        \\1. first, see issue#2 and review#3@src/a.zig:4-6, not myissue#2 or `issue#2`
        \\
        \\```
        \\<raw>
        \\```
        \\```mermaid
        \\graph TD; A-->B
        \\```
    , .{ .branch = "feature/x" });
    try std.testing.expectEqualStrings(
        \\<h2>Description</h2>
        \\<p>Line one<br>
        \\line &lt;two&gt; with <code>a&lt;b</code> and <strong>bold</strong></p>
        \\<ul>
        \\<li>item <a href="https://example.com">site</a> <a href="/blob/main/a.zig#L3">a.zig:3</a></li>
        \\<li>[bad](javascript:x)</li>
        \\</ul>
        \\<ol>
        \\<li>first, see <a class="ref" href="/issues/2">issue#2</a> and <a class="ref" href="/blob/feature/x/src/a.zig#L4-L6">review#3@src/a.zig:4-6</a>, not myissue#2 or <code>issue#2</code></li>
        \\</ol>
        \\<pre><code>&lt;raw&gt;
        \\</code></pre>
        \\<div class="diagram" data-kind="mermaid"><pre><code>graph TD; A--&gt;B
        \\</code></pre></div>
        \\
    , w.buffered());
}

test "markdown tables and code" {
    var buf: [2048]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    try markdown(&w,
        \\| Name | Count | Note |
        \\|:-----|------:|:----:|
        \\| `a\|b` | 2 | issue#1 |
        \\| short |
        \\
        \\a | b
        \\--|--
        \\x | y
        \\not | a table
        \\
        \\Text
        \\    not code: in a paragraph
        \\
        \\    code <1>
        \\
        \\    code 2
        \\after
        \\```zig title=x
        \\const a = 1;
        \\```
        \\```bad"lang
        \\x
        \\```
    , .{});
    try std.testing.expectEqualStrings(
        \\<table class="md">
        \\<thead><tr><th class="al-left">Name</th><th class="al-right">Count</th><th class="al-center">Note</th></tr>
        \\</thead>
        \\<tbody>
        \\<tr><td class="al-left"><code>a|b</code></td><td class="al-right">2</td><td class="al-center"><a class="ref" href="/issues/1">issue#1</a></td></tr>
        \\<tr><td class="al-left">short</td><td class="al-right"></td><td class="al-center"></td></tr>
        \\</tbody>
        \\</table>
        \\<table class="md">
        \\<thead><tr><th>a</th><th>b</th></tr>
        \\</thead>
        \\<tbody>
        \\<tr><td>x</td><td>y</td></tr>
        \\<tr><td>not</td><td>a table</td></tr>
        \\</tbody>
        \\</table>
        \\<p>Text<br>
        \\not code: in a paragraph</p>
        \\<pre><code>code &lt;1&gt;
        \\
        \\code 2
        \\</code></pre>
        \\<p>after</p>
        \\<pre><code data-lang="zig">const a = 1;
        \\</code></pre>
        \\<pre><code>x
        \\</code></pre>
        \\
    , w.buffered());
}

// ── browser ────────────────────────────────────────────────────────

/// Open `path` with the desktop's default handler. False if that failed.
pub fn openInBrowser(allocator: std.mem.Allocator, io: Io, path: []const u8) bool {
    const opener = if (builtin.os.tag == .macos) "open" else "xdg-open";
    const result = std.process.run(allocator, io, .{ .argv = &.{ opener, path } }) catch return false;
    return switch (result.term) {
        .exited => |code| code == 0,
        else => false,
    };
}

const css =
    // Palette: cool paper and white sheets, ultramarine for links and the
    // brand, and one color per state. The state color is the page's one
    // strong device: a rail on headings, list rows, counts and the timeline.
    \\:root{color-scheme:light dark;--page:#eef0f3;--sheet:#fff;--ink:#1a1f2b;--muted:#5f6878;--rule:#d8dce3;--soft:#f5f6f8;--signal:#3949c8;
    \\--open:#1f7a4c;--blocked:#b0530c;--closed:#6d4fc4;--danger:#c0362c;--add:#e3f5e8;--del:#fbe8e6;--hunk:#e8ebfa;--note:#fff8e3;--sel:#fff0bf;
    \\--ui:system-ui,-apple-system,"Segoe UI","Hiragino Sans","Noto Sans JP",sans-serif;--mono:ui-monospace,"SF Mono",Menlo,Consolas,monospace}
    \\@media (prefers-color-scheme:dark){:root{--page:#101318;--sheet:#171b22;--ink:#e4e8ef;--muted:#9aa3b2;--rule:#2a303b;--soft:#1d222b;--signal:#9aa6ff;
    \\--open:#4cc38a;--blocked:#e3954a;--closed:#a993ff;--danger:#ff7b72;--add:#15271e;--del:#2c1a1b;--hunk:#1b2140;--note:#29251a;--sel:#3a3218}}
    \\*{box-sizing:border-box}
    \\body{margin:0;background:var(--page);color:var(--ink);font:14.5px/1.55 var(--ui)}
    \\a{color:var(--signal);text-underline-offset:2px}
    \\:focus-visible{outline:2px solid var(--signal);outline-offset:2px}
    \\code{font-family:var(--mono);font-size:.86em;background:var(--soft);padding:1px 5px;border-radius:4px}
    \\pre{background:var(--soft);padding:12px 14px;border-radius:8px;overflow:auto;font-size:13px;line-height:1.5}pre code{padding:0;background:none;font-size:inherit}
    \\header.top{background:var(--sheet);border-bottom:1px solid var(--rule);position:sticky;top:0;z-index:5}
    \\header.top .inner{max-width:1240px;margin:0 auto;padding:0 20px;display:flex;align-items:center;gap:14px;height:52px}
    \\.brand{display:flex;align-items:center;gap:10px;color:var(--ink);font-weight:700;font-size:15px;text-decoration:none;letter-spacing:-.01em}
    \\.mark{width:12px;height:12px;border-radius:3px;background:var(--signal);box-shadow:5px 5px 0 0 var(--open)}
    \\.repo{color:var(--muted);font:13px var(--mono);padding-left:14px;border-left:1px solid var(--rule)}
    \\header.top nav{margin-left:auto;display:flex;align-self:stretch}
    \\header.top nav a{display:flex;align-items:center;padding:0 14px;color:var(--muted);text-decoration:none;border-bottom:2px solid transparent}
    \\header.top nav a:hover{color:var(--ink)}header.top nav a.current{color:var(--ink);border-bottom-color:var(--signal);font-weight:600}
    \\main{max-width:1240px;margin:0 auto;padding:28px 20px 64px}
    \\h1{font-size:26px;line-height:1.25;font-weight:650;letter-spacing:-.015em;margin:0 0 6px;overflow-wrap:anywhere}
    \\h2{font-size:15px;font-weight:650;margin:28px 0 10px}
    \\.muted{color:var(--muted);font-weight:normal}
    \\.s-open,.s-approve{--s:var(--open)}.s-blocked{--s:var(--blocked)}.s-closed,.s-merged{--s:var(--closed)}
    \\.s-active{--s:var(--signal)}.s-request-changes{--s:var(--danger)}.s-cancelled,.s-done{--s:var(--muted)}
    \\.label{display:inline-block;font:600 12px/1.6 var(--ui);padding:0 9px;border-radius:999px;white-space:nowrap;vertical-align:middle;
    \\color:var(--s,var(--muted));background:color-mix(in srgb,var(--s,var(--muted)) 12%,transparent);border:1px solid color-mix(in srgb,var(--s,var(--muted)) 38%,transparent)}
    \\.head{border-left:4px solid var(--s,var(--rule));padding:2px 0 2px 18px;margin:0 0 24px}
    \\.head .id{color:var(--muted);font-family:var(--mono);font-weight:500;margin-right:10px}
    \\.head .sub{display:flex;flex-wrap:wrap;gap:6px 14px;align-items:center;color:var(--muted);margin:0}
    \\.cols{display:grid;grid-template-columns:minmax(0,1fr) 280px;gap:32px;align-items:start}
    \\.cols.files-left{grid-template-columns:270px minmax(0,1fr)}
    \\.side{position:sticky;top:76px}
    \\.side section{padding:0 0 14px;margin:0 0 14px;border-bottom:1px solid var(--rule)}.side section:last-child{border-bottom:0}
    \\.side h2{font-size:13px;color:var(--muted);font-weight:600;margin:0 0 8px}
    \\dl.meta{margin:0 0 20px;display:grid;grid-template-columns:auto 1fr;gap:6px 14px}dl.meta dt{color:var(--muted)}dl.meta dd{margin:0;min-width:0;overflow-wrap:anywhere}
    \\.side dl.meta{margin:0;font-size:13.5px}
    \\ul.mini{list-style:none;padding:0;margin:0}ul.mini li{display:flex;gap:8px;align-items:center;padding:3px 0;font-size:13.5px}
    \\@media (max-width:900px){.cols,.cols.files-left{grid-template-columns:1fr}.side{position:static}}
    \\.box,.group,.file,.tree,form.composer,table.list{background:var(--sheet);border:1px solid var(--rule);border-radius:8px}
    \\.box{padding:6px 20px;margin:0 0 16px}
    \\.tree{padding:8px 12px;margin:0 0 16px;font-size:13px}
    \\.tree.scroll{max-height:min(60vh,520px);overflow:auto}.side .tree.scroll{max-height:calc(100vh - 200px)}
    \\.tree ul{list-style:none;margin:0;padding-left:16px}.tree>ul{padding-left:0}
    \\.tree li{margin:2px 0}.tree summary{cursor:pointer;color:var(--muted)}
    \\.tree li.f a{color:var(--muted)}.tree li.changed a{color:var(--ink);font-weight:600}
    \\.chg{--c:var(--muted);font:600 11px var(--mono);padding:0 4px;border-radius:4px;color:var(--c);background:color-mix(in srgb,var(--c) 14%,transparent)}
    \\.chg.added{--c:var(--open)}.chg.modified{--c:var(--blocked)}.chg.deleted{--c:var(--danger)}.chg.renamed{--c:var(--signal)}
    \\.listbar{display:flex;flex-wrap:wrap;gap:12px;justify-content:space-between;align-items:center;margin:0 0 14px}
    \\nav.tabs{display:inline-flex;flex-wrap:wrap;background:var(--sheet);border:1px solid var(--rule);border-radius:8px;overflow:hidden}
    \\.tab{padding:6px 14px;color:var(--muted);text-decoration:none;border-right:1px solid var(--rule)}.tab:last-child{border-right:0}
    \\.tab.on{color:var(--ink);font-weight:600;background:var(--soft);box-shadow:inset 0 -2px var(--signal)}
    \\form.filters{display:flex;gap:8px;flex-wrap:wrap}
    \\input,select,textarea{font:inherit;color:var(--ink);background:var(--sheet);border:1px solid var(--rule);border-radius:6px;padding:5px 10px}
    \\form.filters input[type=search]{min-width:220px}
    \\nav.pager{display:flex;gap:18px;align-items:center;justify-content:center;margin:16px 0;color:var(--muted)}
    \\table.list{border-collapse:separate;border-spacing:0;width:100%;overflow:hidden}
    \\table.list th{font-size:12.5px;color:var(--muted);font-weight:600;background:var(--soft);text-align:left;padding:8px 12px;border-bottom:1px solid var(--rule)}
    \\table.list td{padding:9px 12px;border-bottom:1px solid var(--rule);vertical-align:top}table.list tr:last-child td{border-bottom:0}
    \\table.list tr.r td:first-child{box-shadow:inset 3px 0 var(--s)}table.list td:first-child a{font-family:var(--mono);font-size:13px}
    \\.stats{display:grid;grid-template-columns:repeat(auto-fill,minmax(170px,1fr));gap:12px;margin:0 0 8px}
    \\.stat{display:block;background:var(--sheet);border:1px solid var(--rule);border-left:4px solid var(--s,var(--rule));border-radius:8px;padding:10px 16px;color:var(--muted);text-decoration:none}
    \\.stat:hover{border-color:var(--s)}.stat b{display:block;font-size:26px;line-height:1.2;color:var(--ink);font-weight:650;font-variant-numeric:tabular-nums}
    \\details>summary{cursor:pointer}
    \\.count{display:inline-block;min-width:20px;padding:0 6px;border-radius:999px;background:var(--blocked);color:var(--sheet);font:600 11.5px/18px var(--ui);text-align:center}
    \\.group{padding:2px 16px 14px;margin:0 0 16px}.group h2{margin:12px 0 10px}
    \\.file{margin:0 0 16px;overflow:hidden}
    \\.file>summary{padding:9px 14px;font:13px var(--mono);background:var(--soft);border-bottom:1px solid var(--rule)}
    \\.file:not([open])>summary{border-bottom:0}
    \\.file>.finding{margin:10px 14px}.file>p{margin:10px 14px}
    \\.tag{font:600 11px var(--ui);padding:1px 6px;border-radius:4px}.tag.add{color:var(--open);background:var(--add)}.tag.del{color:var(--danger);background:var(--del)}
    \\table.diff{border-collapse:collapse;width:100%;font:12.5px/1.5 var(--mono)}
    \\table.diff td{padding:0 8px;vertical-align:top}
    \\td.n{width:1%;text-align:right;color:var(--muted);user-select:none;white-space:nowrap}
    \\td.code{white-space:pre-wrap;word-break:break-all;tab-size:4}
    \\tr.add{background:var(--add)}tr.del{background:var(--del)}
    \\tr.hunk td{background:var(--hunk);color:var(--muted);padding:3px 8px}
    \\tr.nonl td{color:var(--muted)}
    \\tr.note-row td{padding:8px 14px 8px 96px;font:14.5px/1.55 var(--ui);white-space:normal}
    \\.addc{visibility:hidden;width:18px;height:18px;margin-right:6px;padding:0;border:0;border-radius:4px;background:var(--signal);color:var(--sheet);font:700 13px/18px var(--ui);cursor:pointer;vertical-align:top}
    \\tr:hover .addc,.addc:focus-visible{visibility:visible}
    \\.finding{background:var(--note);border:1px solid color-mix(in srgb,var(--blocked) 28%,var(--rule));border-radius:8px;padding:10px 14px;margin:0 0 10px}
    \\.finding:last-child{margin-bottom:0}
    \\.fhead{display:flex;flex-wrap:wrap;align-items:center;gap:4px 8px}.fid{font:12.5px var(--mono);color:var(--muted)}
    \\form.resolve{margin-left:auto;display:flex;align-items:center;gap:8px}
    \\.finding.resolved{background:var(--sheet);border-color:var(--rule)}.finding.resolved .text{color:var(--muted)}
    \\ul.replies{list-style:none;margin:8px 0 0;padding:0 0 0 12px;border-left:2px solid var(--rule)}ul.replies li{margin:6px 0}
    \\ul.replies .when{color:var(--muted);font-size:12px;font-variant-numeric:tabular-nums}ul.replies .text{margin-top:0}
    \\details.reply{margin-top:6px}details.reply>summary{list-style:none;display:inline-flex}details.reply>summary::-webkit-details-marker{display:none}
    \\details.reply form.composer{margin:6px 0 0}
    \\.btn.small{padding:2px 10px;font-size:12.5px}
    \\.warn{color:var(--blocked);align-self:center}
    \\.group.earlier{border-left:4px solid var(--blocked)}
    \\.badge{font:600 12px/1.6 var(--ui);padding:0 9px;border-radius:999px;color:#fff;background:var(--p,#5f6878)}
    \\.p0{--p:#c0362c}.p1{--p:#3949c8}.p2{--p:#6d4fc4}.p3{--p:#1f7a4c}.p4{--p:#b0530c}.p5{--p:#5f6878}
    \\.loc{font:12.5px var(--mono);color:var(--muted)}
    \\.text{white-space:pre-wrap;margin-top:4px}
    \\.btn{display:inline-flex;align-items:center;gap:6px;padding:6px 14px;border:1px solid var(--rule);border-radius:6px;background:var(--sheet);color:var(--ink);font:500 14px var(--ui);cursor:pointer;text-decoration:none}
    \\.btn:hover{border-color:var(--muted)}
    \\.btn.primary{--b:var(--open)}.btn.danger{--b:var(--danger)}
    \\.btn.primary,.btn.danger{background:var(--b);border-color:var(--b);color:var(--sheet);font-weight:600}.btn.primary:hover,.btn.danger:hover{filter:brightness(1.08)}
    \\form.verdict{display:flex;flex-wrap:wrap;gap:8px;margin:0 0 24px}
    \\details.merge{margin:0 0 24px}details.merge>summary{list-style:none;display:inline-flex}details.merge>summary::-webkit-details-marker{display:none}
    \\details.merge form{background:var(--sheet);border:1px solid var(--rule);border-left:4px solid var(--open);border-radius:8px;padding:10px 18px;margin-top:10px;max-width:620px}
    \\details.merge label{display:block;margin:4px 0}
    \\form.composer{padding:12px;margin:16px 0}
    \\form.composer textarea{display:block;width:100%;min-height:88px;padding:8px 10px;background:var(--page);resize:vertical}
    \\form.composer .row{display:flex;flex-wrap:wrap;gap:8px 12px;justify-content:space-between;align-items:center;margin-top:8px}
    \\form.composer .row>span{display:flex;gap:8px;align-items:center}
    \\form.composer input[name=perspective]{font:13px var(--mono);width:9.5em;padding:4px 8px}
    \\tr.note-row form.composer{margin:0;max-width:760px}
    \\table.md{border-collapse:collapse;margin:8px 0;display:block;overflow:auto}
    \\table.md th,table.md td{border:1px solid var(--rule);padding:4px 10px}table.md th{background:var(--soft);font-weight:600}
    \\.al-left{text-align:left}.al-center{text-align:center}.al-right{text-align:right}
    \\.diagram{overflow:auto;margin:8px 0}.diagram svg{max-width:100%;height:auto}
    \\a.ref{font-family:var(--mono);font-size:.86em}
    \\a.branch{text-decoration:none}a.branch code{color:var(--signal)}a.branch:hover code{text-decoration:underline}
    \\h1.crumbs{font-size:19px;font-weight:500}h1.crumbs code{font-size:16px}
    \\table.list.tree{padding:0;font-size:inherit}
    \\td.n a{color:inherit;text-decoration:none}tr.sel td{background:var(--sel)}
    \\.blobbar{display:flex;align-items:center;gap:12px;margin:8px 0 14px}
    \\.blobbar button{font:inherit;padding:3px 12px;border:1px solid var(--rule);border-radius:6px;background:var(--sheet);color:inherit;cursor:pointer}
    \\table.blob{background:var(--sheet);border:1px solid var(--rule);border-radius:8px}
    \\.timeline{list-style:none;padding:0;margin:0 0 8px;position:relative}
    \\.timeline::before{content:"";position:absolute;left:5px;top:8px;bottom:8px;width:2px;background:var(--rule)}
    \\.timeline>li{position:relative;padding:0 0 12px 26px}
    \\.timeline>li::before{content:"";position:absolute;left:0;top:5px;width:12px;height:12px;border-radius:50%;background:var(--sheet);border:2px solid var(--s,var(--muted))}
    \\.timeline>li.k-comment::before{background:var(--signal);border-color:var(--signal)}
    \\.timeline .when{color:var(--muted);font-size:12.5px;font-variant-numeric:tabular-nums;margin-right:10px}
    \\.timeline .num{color:var(--muted);font-size:12px}
    \\.timeline .box{margin:6px 0 0}
;
