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
    try w.writeAll(" · LocalHub</title>\n<style>" ++ css ++ "</style>\n</head>\n<body>\n<div class=\"topbar\"><div class=\"inner\">\n<a class=\"brand\" href=\"/\">LocalHub</a>");
    if (repository.len > 0) {
        try w.writeAll("<span class=\"repo\">");
        try escaped(w, repository);
        try w.writeAll("</span>");
    }
    try w.writeAll("\n<nav>");
    for ([_]struct { Section, []const u8, []const u8 }{
        .{ .home, "/", "Overview" },
        .{ .issues, "/issues", "Issues" },
        .{ .reviews, "/reviews", "Reviews" },
    }) |item| {
        try w.print("<a href=\"{s}\"{s}>{s}</a>", .{ item[1], if (item[0] == current) " class=\"current\"" else "", item[2] });
    }
    try w.writeAll("</nav>\n</div></div>\n<main>\n");
}

/// mermaid stays on one major version, whose API the script below uses;
/// rusterd follows its latest release.
const mermaid_url = "https://cdn.jsdelivr.net/npm/mermaid@12/dist/mermaid.esm.min.mjs";
const rusterd_url = "https://cdn.jsdelivr.net/npm/rusterd@latest/rusterd.js";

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
        \\const mermaidBlocks = [...document.querySelectorAll('.diagram[data-kind="mermaid"]')];
        \\const erdBlocks = [...document.querySelectorAll('.diagram[data-kind="erd"]')];
        \\if (mermaidBlocks.length > 0) drawMermaid(mermaidBlocks);
        \\if (erdBlocks.length > 0) drawErd(erdBlocks);
        \\</script>
        \\<script>
        \\(() => {
        \\  let last = null;
        \\  async function poll() {
        \\    try {
        \\      const res = await fetch("/_state", { cache: "no-store" });
        \\      if (res.ok) {
        \\        const now = await res.text();
        \\        if (last !== null && now !== last) location.reload();
        \\        last = now;
        \\      }
        \\    } catch (e) {
        \\      // lh serve is stopped or restarting; keep asking.
        \\    }
        \\    setTimeout(poll, 2000);
        \\  }
        \\  poll();
        \\})();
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

/// A status word as a colored label.
pub fn label(w: *Io.Writer, text: []const u8) !void {
    try w.writeAll("<span class=\"label l-");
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
        if (trimmed.len == 0) {
            try closeBlocks(w, &in_para, &list);
            continue;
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
    try closeBlocks(w, &in_para, &list);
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
    \\:root{color-scheme:light dark;--bg:#fff;--fg:#1f2328;--muted:#656d76;--line:#d0d7de;--soft:#f6f8fa;--add:#e6ffec;--del:#ffebe9;--hunk:#ddf4ff;--card:#fff8c5;--bar:#24292f}
    \\@media (prefers-color-scheme:dark){:root{--bg:#0d1117;--fg:#e6edf3;--muted:#8d96a0;--line:#30363d;--soft:#161b22;--add:#12261e;--del:#25171c;--hunk:#121d2f;--card:#2b2611;--bar:#010409}}
    \\body{margin:0;background:var(--bg);color:var(--fg);font:14px/1.5 -apple-system,"Segoe UI",sans-serif}
    \\a{color:#0969da}
    \\.topbar{background:var(--bar);color:#fff}
    \\.topbar .inner{max-width:1200px;margin:0 auto;padding:10px 16px;display:flex;align-items:center;gap:16px}
    \\.brand{color:#fff;font-weight:700;font-size:16px;text-decoration:none}
    \\.repo{color:#c9d1d9;font-family:ui-monospace,Menlo,monospace}
    \\.topbar nav{margin-left:auto;display:flex;gap:4px}
    \\.topbar nav a{color:#c9d1d9;text-decoration:none;padding:4px 10px;border-radius:6px}
    \\.topbar nav a.current,.topbar nav a:hover{background:rgba(255,255,255,.12);color:#fff}
    \\main{max-width:1200px;margin:0 auto;padding:8px 16px 40px}
    \\h1{font-size:22px;margin:16px 0 4px}h2{font-size:16px;margin:16px 0 8px}
    \\.muted,.state{color:var(--muted);font-weight:normal}
    \\code{font-family:ui-monospace,Menlo,monospace;font-size:12px;background:var(--soft);padding:1px 4px;border-radius:4px}
    \\pre{background:var(--soft);padding:12px;border-radius:6px;overflow:auto}pre code{padding:0;background:none}
    \\.label{font-size:12px;padding:1px 8px;border-radius:10px;border:1px solid var(--line);white-space:nowrap}
    \\.l-open{background:#1a7f37;color:#fff;border-color:#1a7f37}.l-blocked{background:#bc4c00;color:#fff;border-color:#bc4c00}.l-closed{background:#8250df;color:#fff;border-color:#8250df}
    \\.l-active{background:#0969da;color:#fff;border-color:#0969da}.l-approve{background:#1a7f37;color:#fff;border-color:#1a7f37}.l-request-changes{background:#cf222e;color:#fff;border-color:#cf222e}.l-cancelled{color:var(--muted)}
    \\table.list{border-collapse:collapse;width:100%;border:1px solid var(--line);border-radius:6px}
    \\table.list th,table.list td{text-align:left;padding:6px 10px;border-bottom:1px solid var(--line);vertical-align:top}
    \\table.list th{background:var(--soft);font-weight:600}
    \\table.meta td{padding:2px 16px 2px 0;vertical-align:top}table.meta td:first-child{color:var(--muted)}
    \\.box{border:1px solid var(--line);border-radius:6px;padding:4px 16px;margin:12px 0}
    \\.stats{display:flex;gap:12px;flex-wrap:wrap;margin:12px 0}
    \\.stat{border:1px solid var(--line);border-radius:6px;padding:8px 16px;min-width:120px}
    \\.stat b{display:block;font-size:22px}
    \\details>summary{cursor:pointer}
    \\.files{list-style:none;padding:0;margin:8px 0 16px;columns:2}
    \\.files a{color:inherit}
    \\.count{display:inline-block;min-width:18px;padding:0 6px;border-radius:9px;background:#d4a72c;color:#000;font-size:12px;text-align:center}
    \\.group,.file{border:1px solid var(--line);border-radius:6px;margin:0 0 16px;padding:12px}
    \\.file{padding:0}
    \\.file>summary{padding:8px 12px;font-family:ui-monospace,Menlo,monospace;border-bottom:1px solid var(--line)}
    \\.file>.finding{margin:8px 12px}
    \\.file>p{margin:8px 12px}
    \\.tag{font-size:12px;padding:0 6px;border-radius:4px}.tag.add{background:var(--add)}.tag.del{background:var(--del)}
    \\table.diff{border-collapse:collapse;width:100%;font:12px/1.45 ui-monospace,Menlo,monospace}
    \\table.diff td{padding:0 8px;vertical-align:top}
    \\td.n{width:1%;text-align:right;color:var(--muted);user-select:none;white-space:nowrap}
    \\td.code{white-space:pre-wrap;word-break:break-all;tab-size:4}
    \\tr.add{background:var(--add)}tr.del{background:var(--del)}
    \\tr.hunk td{background:var(--hunk);color:var(--muted)}
    \\tr.nonl td{color:var(--muted)}
    \\tr.note-row td{padding:6px 8px 6px 80px;font:14px/1.5 -apple-system,"Segoe UI",sans-serif}
    \\.finding{background:var(--card);border:1px solid var(--line);border-left:4px solid #d4a72c;border-radius:6px;padding:8px 12px;margin:0 0 8px}
    \\.finding:last-child{margin-bottom:0}
    \\.badge{font-size:12px;font-weight:600;padding:1px 8px;border-radius:10px;color:#fff;background:#57606a}
    \\.p0 .badge{background:#cf222e}.p1 .badge{background:#0969da}.p2 .badge{background:#8250df}.p3 .badge{background:#1a7f37}.p4 .badge{background:#bc4c00}.p5 .badge{background:#57606a}
    \\.loc{font-family:ui-monospace,Menlo,monospace;font-size:12px;color:var(--muted)}
    \\.text{white-space:pre-wrap;margin-top:4px}
    \\.diagram{overflow:auto;margin:8px 0}.diagram svg{max-width:100%;height:auto}
    \\a.ref{font-family:ui-monospace,Menlo,monospace;font-size:12px}
    \\a.branch{text-decoration:none}a.branch code{color:#0969da}
    \\h1.crumbs{font-size:18px;font-weight:normal}h1.crumbs code{font-size:16px}
    \\table.tree td{padding:4px 10px}
    \\td.n a{color:inherit;text-decoration:none}tr.sel td{background:var(--card)}
    \\.blobbar{display:flex;align-items:center;gap:12px;margin:8px 0}
    \\.blobbar button{font:inherit;padding:2px 10px;border:1px solid var(--line);border-radius:6px;background:var(--soft);color:inherit;cursor:pointer}
    \\.timeline{list-style:none;padding:0;margin:8px 0;border-left:2px solid var(--line)}
    \\.timeline>li{margin:0 0 10px;padding-left:14px}
    \\.timeline .when{color:var(--muted);font-size:12px;margin-right:8px}
    \\.timeline .num{color:var(--muted);font-size:12px}
    \\.timeline .box{margin:4px 0 0}
;
