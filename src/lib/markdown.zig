//! Markdown as HTML: headings, paragraphs with their line breaks, lists, quotes,
//! tables, code, folded sections (`<details>` and `<summary>` on their own lines),
//! bold text, links, images and references (see refs.zig). Other text, with raw
//! HTML, is shown as it is, except an `<img>` of an attached file with a size
//! (see parseImgTag).

const std = @import("std");
const db_mod = @import("db.zig");
const highlight = @import("highlight.zig");
const refs = @import("refs.zig");

const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const escape = highlight.escape;

pub const Context = struct {
    /// The branch or commit that "@src/a.zig" is in.
    at: ?[]const u8 = null,
    /// Null: references to the branch of an item, and to reviews, stay text.
    db: ?*db_mod.Db = null,
    /// Put before paths on this site, which are from the project's pages: "/projects/x".
    base: []const u8 = "",
};

pub fn render(arena: Allocator, text: []const u8, context: Context) ![]const u8 {
    var out: Writer.Allocating = .init(arena);
    var renderer: Renderer = .{ .arena = arena, .w = &out.writer, .context = context };
    try renderer.blocks(text);
    return out.written();
}

const List = enum { ul, ol };
const Align = enum { none, left, center, right };
const Lines = std.mem.SplitIterator(u8, .scalar);

const Renderer = struct {
    arena: Allocator,
    w: *Writer,
    context: Context,

    const Error = Writer.Error || db_mod.Error || Allocator.Error;

    fn blocks(r: *Renderer, text: []const u8) Error!void {
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.peek()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            if (line.len == 0) {
                _ = lines.next();
            } else if (std.mem.startsWith(u8, line, "```")) {
                try r.fence(&lines);
            } else if (indentedCode(raw) != null) {
                try r.indented(&lines);
            } else if (detailsOpen(raw)) |open| {
                try r.details(&lines, open);
            } else if (line[0] == '>') {
                try r.quote(&lines);
            } else if (isRule(raw)) {
                _ = lines.next();
                try r.w.writeAll("<hr>");
            } else if (listItem(line) != null) {
                try r.list(&lines);
            } else if (headingLevel(line)) |level| {
                _ = lines.next();
                try r.w.print("<h{d}>", .{level});
                try r.inlines(std.mem.trim(u8, line[level..], " \t"));
                try r.w.print("</h{d}>", .{level});
            } else if (try r.tableColumns(lines)) |aligns| {
                try r.table(&lines, aligns);
            } else {
                try r.paragraph(&lines);
            }
        }
    }

    fn fence(r: *Renderer, lines: *Lines) Error!void {
        const info = std.mem.trim(u8, lines.next() orelse return, " \t\r`");
        const name = info[0 .. std.mem.findAny(u8, info, " \t{") orelse info.len];
        const language = highlight.languageOf(name);
        // The pages draw a Mermaid block as a diagram; without them it stays code.
        try r.w.writeAll(if (std.mem.eql(u8, name, "mermaid")) "<pre class=\"mermaid\"><code>" else "<pre><code>");
        while (lines.next()) |raw| {
            const line = std.mem.trimEnd(u8, raw, "\r");
            if (std.mem.startsWith(u8, std.mem.trimStart(u8, line, " \t"), "```")) break;
            try highlight.writeLine(r.w, line, language);
            try r.w.writeByte('\n');
        }
        try r.w.writeAll("</code></pre>");
    }

    fn indented(r: *Renderer, lines: *Lines) Error!void {
        try r.w.writeAll("<pre><code>");
        var blank_count: usize = 0;
        while (lines.peek()) |raw| : (_ = lines.next()) {
            const line = std.mem.trimEnd(u8, raw, "\r");
            if (indentedCode(line)) |code| {
                for (0..blank_count) |_| try r.w.writeByte('\n');
                blank_count = 0;
                try escape(r.w, code);
                try r.w.writeByte('\n');
            } else if (std.mem.trim(u8, line, " \t").len == 0) {
                blank_count += 1;
            } else break;
        }
        try r.w.writeAll("</code></pre>");
    }

    fn quote(r: *Renderer, lines: *Lines) Error!void {
        var text: std.ArrayList(u8) = .empty;
        while (lines.peek()) |raw| : (_ = lines.next()) {
            const line = std.mem.trimStart(u8, raw, " \t");
            if (!std.mem.startsWith(u8, line, ">")) break;
            const start: usize = if (std.mem.startsWith(u8, line, "> ")) 2 else 1;
            try text.print(r.arena, "{s}\n", .{line[start..]});
        }
        try r.w.writeAll("<blockquote>");
        try r.blocks(text.items);
        try r.w.writeAll("</blockquote>");
    }

    /// The lines up to the `</details>` that closes it, or to the end.
    fn details(r: *Renderer, lines: *Lines, open: Details) Error!void {
        _ = lines.next();
        var summary = open.summary;
        if (summary == null) {
            var next = lines.*;
            while (next.next()) |raw| {
                const line = std.mem.trim(u8, raw, " \t\r");
                if (line.len == 0) continue;
                summary = summaryText(line);
                if (summary != null) lines.* = next;
                break;
            }
        }
        var text: std.ArrayList(u8) = .empty;
        var depth: usize = 0;
        var is_code = false;
        while (lines.next()) |raw| {
            if (std.mem.startsWith(u8, std.mem.trim(u8, raw, " \t\r"), "```")) {
                is_code = !is_code;
            } else if (!is_code and detailsOpen(raw) != null) {
                depth += 1;
            } else if (!is_code and isDetailsClose(raw)) {
                if (depth == 0) break;
                depth -= 1;
            }
            try text.print(r.arena, "{s}\n", .{raw});
        }
        try r.w.writeAll(if (open.is_open) "<details open>" else "<details>");
        if (summary) |title| {
            try r.w.writeAll("<summary>");
            try r.inlines(title);
            try r.w.writeAll("</summary>");
        }
        try r.blocks(text.items);
        try r.w.writeAll("</details>");
    }

    fn list(r: *Renderer, lines: *Lines) Error!void {
        const first = listItem(std.mem.trim(u8, lines.peek() orelse return, " \t\r")) orelse return;
        try r.w.print("<{t}>", .{first.list});
        while (lines.peek()) |raw| : (_ = lines.next()) {
            const item = listItem(std.mem.trim(u8, raw, " \t\r")) orelse break;
            if (item.list != first.list or isRule(raw)) break;
            try r.w.writeAll("<li>");
            try r.inlines(item.text);
            try r.w.writeAll("</li>");
        }
        try r.w.print("</{t}>", .{first.list});
    }

    fn paragraph(r: *Renderer, lines: *Lines) Error!void {
        try r.w.writeAll("<p>");
        var is_first = true;
        while (lines.peek()) |raw| : (_ = lines.next()) {
            const line = std.mem.trim(u8, raw, " \t\r");
            if (line.len == 0 or line[0] == '>' or std.mem.startsWith(u8, line, "```")) break;
            if (listItem(line) != null or headingLevel(line) != null or isRule(raw)) break;
            // A `</details>` with no section open is text.
            if (!is_first and (detailsOpen(raw) != null or isDetailsClose(raw))) break;
            if (!is_first) try r.w.writeAll("<br>");
            is_first = false;
            try r.inlines(line);
        }
        try r.w.writeAll("</p>");
    }

    // ---- Tables ----

    /// The columns if a row of cells and a row of dashes are next. `lines` is a copy.
    fn tableColumns(r: *Renderer, lines: Lines) Error!?[]const Align {
        var next = lines;
        if (std.mem.findScalar(u8, next.next() orelse return null, '|') == null) return null;
        const dashes = std.mem.trim(u8, next.next() orelse return null, " \t\r");
        if (std.mem.findScalar(u8, dashes, '-') == null) return null;
        const cells = try r.splitCells(dashes);
        const aligns = try r.arena.alloc(Align, cells.len);
        for (cells, aligns) |cell, *column| column.* = columnAlign(cell) orelse return null;
        return aligns;
    }

    fn table(r: *Renderer, lines: *Lines, aligns: []const Align) Error!void {
        try r.w.writeAll("<table><thead>");
        try r.row(lines.next() orelse "", aligns, "th");
        _ = lines.next();
        try r.w.writeAll("</thead><tbody>");
        while (lines.peek()) |line| : (_ = lines.next()) {
            if (std.mem.findScalar(u8, line, '|') == null) break;
            try r.row(line, aligns, "td");
        }
        try r.w.writeAll("</tbody></table>");
    }

    fn row(r: *Renderer, line: []const u8, aligns: []const Align, tag: []const u8) Error!void {
        const cells = try r.splitCells(std.mem.trim(u8, line, " \t\r"));
        try r.w.writeAll("<tr>");
        for (aligns, 0..) |column, i| {
            try r.w.print("<{s}", .{tag});
            if (column != .none) try r.w.print(" align=\"{t}\"", .{column});
            try r.w.writeByte('>');
            if (i < cells.len) try r.inlines(cells[i]);
            try r.w.print("</{s}>", .{tag});
        }
        try r.w.writeAll("</tr>");
    }

    /// The cells of "| a | b |" or "a | b". "\|" is a "|" in a cell.
    fn splitCells(r: *Renderer, line: []const u8) Error![]const []const u8 {
        var cells: std.ArrayList([]const u8) = .empty;
        var cell: std.ArrayList(u8) = .empty;
        const rest = if (std.mem.startsWith(u8, line, "|")) line[1..] else line;
        var i: usize = 0;
        while (i < rest.len) : (i += 1) {
            if (rest[i] == '\\' and i + 1 < rest.len and rest[i + 1] == '|') {
                i += 1;
            } else if (rest[i] == '|') {
                try cells.append(r.arena, std.mem.trim(u8, cell.items, " \t"));
                cell = .empty;
                continue;
            }
            try cell.append(r.arena, rest[i]);
        }
        const last = std.mem.trim(u8, cell.items, " \t");
        if (last.len > 0) try cells.append(r.arena, last);
        return cells.items;
    }

    // ---- Text in a block ----

    fn inlines(r: *Renderer, text: []const u8) Error!void {
        var plain_start: usize = 0;
        var i: usize = 0;
        while (i < text.len) {
            const length = try r.span(text, plain_start, i);
            i += @max(length, 1);
            if (length > 0) plain_start = i;
        }
        try escape(r.w, text[plain_start..]);
    }

    /// Writes the plain text from `plain_start` and the element at `i`. Returns the
    /// length of the element, or 0 and writes nothing if there is none.
    fn span(r: *Renderer, text: []const u8, plain_start: usize, i: usize) Error!usize {
        const rest = text[i..];
        const plain = text[plain_start..i];
        switch (rest[0]) {
            '`' => {
                const end = std.mem.findScalarPos(u8, rest, 1, '`') orelse return 0;
                try escape(r.w, plain);
                try r.w.writeAll("<code>");
                try escape(r.w, rest[1..end]);
                try r.w.writeAll("</code>");
                return end + 1;
            },
            '*' => {
                if (!std.mem.startsWith(u8, rest, "**")) return 0;
                const end = std.mem.findPos(u8, rest, 2, "**") orelse return 0;
                if (end == 2) return 0;
                try escape(r.w, plain);
                try r.w.writeAll("<strong>");
                try r.inlines(rest[2..end]);
                try r.w.writeAll("</strong>");
                return end + 2;
            },
            '!' => {
                const image = parseLink(rest[1..]) orelse return 0;
                if (!isImageUrl(image.url)) return 0;
                try escape(r.w, plain);
                try r.writeImage(.{ .src = image.url, .alt = image.text, .len = 1 + image.len });
                return 1 + image.len;
            },
            '<' => {
                const image = parseImgTag(rest) orelse return 0;
                try escape(r.w, plain);
                try r.writeImage(image);
                return image.len;
            },
            '[' => {
                const link = parseLink(rest) orelse return 0;
                try escape(r.w, plain);
                try r.w.writeAll("<a href=\"");
                try r.writeUrl(link.url);
                try r.w.writeAll("\">");
                try escape(r.w, link.text);
                try r.w.writeAll("</a>");
                return link.len;
            },
            '#', '@', 'i', 'p', 'r' => {
                if (i > 0 and isWordEnd(text[i - 1])) return 0;
                const ref = refs.parse(rest) orelse return 0;
                const href = try r.hrefOf(ref) orelse return 0;
                try escape(r.w, plain);
                try r.w.writeAll("<a href=\"");
                try r.writeUrl(href);
                try r.w.writeAll("\">");
                try escape(r.w, rest[0..ref.len]);
                try r.w.writeAll("</a>");
                return ref.len;
            },
            else => return 0,
        }
    }

    /// Built from its parts: the text it came from is never copied through.
    fn writeImage(r: *Renderer, image: Image) Error!void {
        try r.w.writeAll("<img src=\"");
        try r.writeUrl(image.src);
        try r.w.writeAll("\" alt=\"");
        try escape(r.w, image.alt);
        try r.w.writeByte('"');
        if (image.width) |width| try r.w.print(" width=\"{s}\"", .{width});
        if (image.height) |height| try r.w.print(" height=\"{s}\"", .{height});
        try r.w.writeByte('>');
    }

    /// A path on this site goes under the project's pages.
    fn writeUrl(r: *Renderer, url: []const u8) Error!void {
        if (url.len > 0 and url[0] == '/') try escape(r.w, r.context.base);
        try escape(r.w, url);
    }

    fn hrefOf(r: *Renderer, ref: refs.Ref) Error!?[]const u8 {
        var out: Writer.Allocating = .init(r.arena);
        const w = &out.writer;
        var id: ?u32 = null;
        if (ref.item) |item| {
            id = if (!item.is_review)
                item.id
            else if (r.context.db) |db|
                try db_mod.proposals.findByReview(db, r.arena, item.id) orelse return null
            else
                return null;
        }
        if (ref.path) |path| {
            const at = ref.branch orelse if (id) |owner| try r.branchOf(owner) else r.context.at;
            try refs.writeBlobHref(w, at orelse return null, path, ref.line);
        } else {
            try w.print("/{d}", .{id orelse return null});
            if (ref.item.?.comment) |number| try w.print("#{d}", .{number});
        }
        return out.written();
    }

    fn branchOf(r: *Renderer, id: u32) Error!?[]const u8 {
        const db = r.context.db orelse return null;
        return db_mod.items.findGitRef(db, r.arena, id);
    }
};

/// "x" for "# x" is 1, up to 6.
fn headingLevel(line: []const u8) ?usize {
    const level = std.mem.findNone(u8, line, "#") orelse return null;
    return if (level >= 1 and level <= 6 and line[level] == ' ') level else null;
}

/// "---", "***" or "___": three or more of one of them, with spaces between.
fn isRule(raw: []const u8) bool {
    const line = std.mem.trimEnd(u8, raw, " \t\r");
    const start = std.mem.findNone(u8, line, " ") orelse return false;
    if (start > 3 or std.mem.findScalar(u8, "-*_", line[start]) == null) return false;
    var count: usize = 0;
    for (line[start..]) |c| {
        if (c == line[start]) count += 1 else if (c != ' ' and c != '\t') return false;
    }
    return count >= 3;
}

const Details = struct { is_open: bool, summary: ?[]const u8 };

/// "<details>" or "<details open>", with "<summary>…</summary>" after it or not.
fn detailsOpen(raw: []const u8) ?Details {
    if ((std.mem.findNone(u8, raw, " ") orelse return null) > 3) return null;
    const line = std.mem.trim(u8, raw, " \t\r");
    const is_open = std.mem.startsWith(u8, line, "<details open>");
    const tag = if (is_open) "<details open>" else "<details>";
    if (!std.mem.startsWith(u8, line, tag)) return null;
    const rest = std.mem.trimStart(u8, line[tag.len..], " \t");
    if (rest.len == 0) return .{ .is_open = is_open, .summary = null };
    return .{ .is_open = is_open, .summary = summaryText(rest) orelse return null };
}

fn isDetailsClose(raw: []const u8) bool {
    const start = std.mem.findNone(u8, raw, " ") orelse return false;
    return start <= 3 and std.mem.eql(u8, std.mem.trim(u8, raw, " \t\r"), "</details>");
}

/// "x" for "<summary>x</summary>".
fn summaryText(line: []const u8) ?[]const u8 {
    const open = "<summary>";
    const close = "</summary>";
    if (line.len < open.len + close.len) return null;
    if (!std.mem.startsWith(u8, line, open) or !std.mem.endsWith(u8, line, close)) return null;
    return line[open.len .. line.len - close.len];
}

fn listItem(line: []const u8) ?struct { list: List, text: []const u8 } {
    if (std.mem.startsWith(u8, line, "- ") or std.mem.startsWith(u8, line, "* ")) return .{ .list = .ul, .text = line[2..] };
    const end = std.mem.findNone(u8, line, "0123456789") orelse return null;
    if (end == 0 or !std.mem.startsWith(u8, line[end..], ". ")) return null;
    return .{ .list = .ol, .text = line[end + 2 ..] };
}

fn indentedCode(line: []const u8) ?[]const u8 {
    if (std.mem.startsWith(u8, line, "    ")) return line[4..];
    if (std.mem.startsWith(u8, line, "\t")) return line[1..];
    return null;
}

/// From ":--", "--:", ":-:" or "---".
fn columnAlign(cell: []const u8) ?Align {
    const dashes = std.mem.trim(u8, cell, ":");
    if (dashes.len == 0 or std.mem.findNone(u8, dashes, "-") != null) return null;
    const is_left = cell[0] == ':';
    const is_right = cell[cell.len - 1] == ':';
    return if (is_left and is_right) .center else if (is_right) .right else if (is_left) .left else .none;
}

fn isWordEnd(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '&' or c == '/';
}

/// "[text](url)" at the start of `text`.
fn parseLink(text: []const u8) ?struct { text: []const u8, url: []const u8, len: usize } {
    if (text.len == 0 or text[0] != '[') return null;
    const close = std.mem.findScalar(u8, text, ']') orelse return null;
    if (!std.mem.startsWith(u8, text[close..], "](")) return null;
    const end = std.mem.findScalarPos(u8, text, close + 2, ')') orelse return null;
    const url = text[close + 2 .. end];
    return if (isSafeUrl(url)) .{ .text = text[1..close], .url = url, .len = end + 1 } else null;
}

const Image = struct {
    src: []const u8,
    alt: []const u8 = "",
    /// Digits, or digits and "%".
    width: ?[]const u8 = null,
    height: ?[]const u8 = null,
    /// Of the text it came from.
    len: usize,
};

/// `<img src="…" alt="…" width="…" height="…">` at the start of `text`, or with "/>":
/// only these attributes, each at most once, quoted with " or '. Anything else is null.
fn parseImgTag(text: []const u8) ?Image {
    if (!std.mem.startsWith(u8, text, "<img")) return null;
    var src: ?[]const u8 = null;
    var alt: ?[]const u8 = null;
    var width: ?[]const u8 = null;
    var height: ?[]const u8 = null;
    var i: usize = "<img".len;
    while (true) {
        const space_start = i;
        while (i < text.len and (text[i] == ' ' or text[i] == '\t')) i += 1;
        if (std.mem.startsWith(u8, text[i..], ">")) {
            i += 1;
            break;
        }
        if (std.mem.startsWith(u8, text[i..], "/>")) {
            i += 2;
            break;
        }
        if (i == space_start) return null;
        const equals = std.mem.findScalarPos(u8, text, i, '=') orelse return null;
        const name = text[i..equals];
        const slot = if (std.mem.eql(u8, name, "src"))
            &src
        else if (std.mem.eql(u8, name, "alt"))
            &alt
        else if (std.mem.eql(u8, name, "width"))
            &width
        else if (std.mem.eql(u8, name, "height"))
            &height
        else
            return null;
        if (slot.* != null or equals + 1 == text.len) return null;
        const quote = text[equals + 1];
        if (quote != '"' and quote != '\'') return null;
        const close = std.mem.findScalarPos(u8, text, equals + 2, quote) orelse return null;
        slot.* = text[equals + 2 .. close];
        i = close + 1;
    }
    const url = src orelse return null;
    if (!isImageUrl(url)) return null;
    return .{
        .src = url,
        .alt = alt orelse "",
        .width = if (width) |value| dimension(value) orelse return null else null,
        .height = if (height) |value| dimension(value) orelse return null else null,
        .len = i,
    };
}

/// "100" for "100" and "100px", "50%" for "50%".
fn dimension(value: []const u8) ?[]const u8 {
    const digits_end = std.mem.findNone(u8, value, "0123456789") orelse value.len;
    if (digits_end == 0) return null;
    const unit = value[digits_end..];
    if (unit.len == 0 or std.mem.eql(u8, unit, "px")) return value[0..digits_end];
    return if (std.mem.eql(u8, unit, "%")) value else null;
}

/// Only attached files: an image of another site would tell it who reads this.
fn isImageUrl(url: []const u8) bool {
    return isSafeUrl(url) and std.mem.startsWith(u8, url, "/files/");
}

/// http, https, and paths on this site. Not "//host", which leaves it.
fn isSafeUrl(url: []const u8) bool {
    for (url) |c| if (std.ascii.isControl(c) or c == ' ' or c == '\\') return false;
    if (std.mem.startsWith(u8, url, "https://") or std.mem.startsWith(u8, url, "http://")) return true;
    return std.mem.startsWith(u8, url, "/") and !std.mem.startsWith(u8, url, "//");
}

const testing = std.testing;

fn expectHtml(expected: []const u8, text: []const u8, context: Context) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings(expected, try render(arena.allocator(), text, context));
}

test "blocks" {
    const cases = [_][2][]const u8{
        .{ "## A <b>\n\none\ntwo\n\nthree", "<h2>A &lt;b&gt;</h2><p>one<br>two</p><p>three</p>" },
        .{ "- a\n* b\n1. c\ntext", "<ul><li>a</li><li>b</li></ul><ol><li>c</li></ol><p>text</p>" },
        .{ "> a\n> > b\n>\n> c\nd", "<blockquote><p>a</p><blockquote><p>b</p></blockquote><p>c</p></blockquote><p>d</p>" },
        .{ "```zig x\nconst a\n\n# <\n```\nb", "<pre><code><span class=\"hl-keyword\">const</span> a\n\n# &lt;\n</code></pre><p>b</p>" },
        .{ "```\nopen", "<pre><code>open\n</code></pre>" },
        .{ "```mermaid\ngraph LR\n  a --> b\n```", "<pre class=\"mermaid\"><code>graph LR\n  a --&gt; b\n</code></pre>" },
        .{ "    a\n\n    b\n\nc\n    d", "<pre><code>a\n\nb\n</code></pre><p>c<br>d</p>" },
        .{ "#no heading\n####### no", "<p>#no heading<br>####### no</p>" },
        .{ "a|b\n:-|-:\n`x\\|y`|\nend", "<table><thead><tr><th align=\"left\">a</th><th align=\"right\">b</th></tr></thead><tbody><tr><td align=\"left\"><code>x|y</code></td><td align=\"right\"></td></tr></tbody></table><p>end</p>" },
        .{ "a | b\nc", "<p>a | b<br>c</p>" },
        .{ "a\n---\n* * *\n- a\n   _ _ _\n--\n    ---", "<p>a</p><hr><hr><ul><li>a</li></ul><hr><p>--<br>---</p>" },
        .{ "a|b\n---|---\n---", "<table><thead><tr><th>a</th><th>b</th></tr></thead><tbody></tbody></table><hr>" },
        .{ "", "" },
    };
    for (cases) |case| try expectHtml(case[1], case[0], .{});
}

test "text in a block" {
    const cases = [_][2][]const u8{
        .{ "**b `c`** 2**3 `<i>` `", "<p><strong>b <code>c</code></strong> 2**3 <code>&lt;i&gt;</code> `</p>" },
        .{ "[a](https://example.com/?a&b) [b](/3#2) [c](javascript:x) [d](//evil.example)", "<p><a href=\"https://example.com/?a&amp;b\">a</a> <a href=\"/3#2\">b</a> [c](javascript:x) [d](//evil.example)</p>" },
        .{ "![x\"](/files/5/a.webp) ![y](https://example.com/y.png)", "<p><img src=\"/files/5/a.webp\" alt=\"x&quot;\"> !<a href=\"https://example.com/y.png\">y</a></p>" },
        .{ "#3, (#3.2) issue#4 a#5 `#6` &#39; review#1 mail@example.com", "<p><a href=\"/3\">#3</a>, (<a href=\"/3#2\">#3.2</a>) <a href=\"/4\">issue#4</a> a#5 <code>#6</code> &amp;#39; review#1 mail@example.com</p>" },
        .{ "@src/a b.ts:3 #3@main:x.ts:2-4", "<p><a href=\"/blob/feature/x/src/a\">@src/a</a> b.ts:3 <a href=\"/blob/main/x.ts#L2\">#3@main:x.ts:2-4</a></p>" },
    };
    for (cases) |case| try expectHtml(case[1], case[0], .{ .at = "feature/x" });
    try expectHtml(
        "<p><a href=\"/projects/x/3\">#3</a> <a href=\"/projects/x/4\">b</a> <img src=\"/projects/x/files/5/a.webp\" alt=\"c\"> <a href=\"https://example.com/\">d</a></p>",
        "#3 [b](/4) ![c](/files/5/a.webp) [d](https://example.com/)",
        .{ .base = "/projects/x" },
    );
}

test "details" {
    const cases = [_][2][]const u8{
        .{ "<details>\n<summary>Logs</summary>\n\n- a\n\n</details>\nb", "<details><summary>Logs</summary><ul><li>a</li></ul></details><p>b</p>" },
        .{ "<details open>\n\n<summary>A</summary>\nx", "<details open><summary>A</summary><p>x</p></details>" },
        .{ "<details><summary>`a` **b** #3</summary>\nx\n</details>", "<details><summary><code>a</code> <strong>b</strong> <a href=\"/3\">#3</a></summary><p>x</p></details>" },
        .{ "<details>\nx\ny\n</details>", "<details><p>x<br>y</p></details>" },
        .{ "<details>\n<details>\n<summary>B</summary>\nb\n</details>\na\n</details>\nc", "<details><details><summary>B</summary><p>b</p></details><p>a</p></details><p>c</p>" },
        .{ "<details>\n```\n</details>\n```\n</details>", "<details><pre><code>&lt;/details&gt;\n</code></pre></details>" },
        .{ "```\n<details>\n```", "<pre><code>&lt;details&gt;\n</code></pre>" },
        .{ "<details>\n<details>\na", "<details><details><p>a</p></details></details>" },
        .{ "<details class=\"x\">\na\n</details>", "<p>&lt;details class=&quot;x&quot;&gt;<br>a</p><p>&lt;/details&gt;</p>" },
        .{ "<details>\n<summary><script>x</script></summary>\n<script>y</script>\n</details>", "<details><summary>&lt;script&gt;x&lt;/script&gt;</summary><p>&lt;script&gt;y&lt;/script&gt;</p></details>" },
        .{ "</details>\na", "<p>&lt;/details&gt;<br>a</p>" },
        .{ "    <details>", "<pre><code>&lt;details&gt;\n</code></pre>" },
    };
    for (cases) |case| try expectHtml(case[1], case[0], .{});
}

test "img tag" {
    const cases = [_][2][]const u8{
        .{ "a <img src=\"/files/5/a.webp\" width=\"100\"> b", "<p>a <img src=\"/files/5/a.webp\" alt=\"\" width=\"100\"> b</p>" },
        .{ "<img src=\"/files/5/a.webp\" width=\"100px\">", "<p><img src=\"/files/5/a.webp\" alt=\"\" width=\"100\"></p>" },
        .{ "<img src=\"/files/5/a.webp\" width=\"50%\">", "<p><img src=\"/files/5/a.webp\" alt=\"\" width=\"50%\"></p>" },
        .{ "<img height=\"80px\" src=\"/files/5/a.webp\">", "<p><img src=\"/files/5/a.webp\" alt=\"\" height=\"80\"></p>" },
        .{ "<img src=\"/files/5/a.webp\" alt=\"A cat\" width=\"100\">", "<p><img src=\"/files/5/a.webp\" alt=\"A cat\" width=\"100\"></p>" },
        .{ "<img alt='a \"<b>' src=\"/files/5/a.webp\" />", "<p><img src=\"/files/5/a.webp\" alt=\"a &quot;&lt;b&gt;\"></p>" },
        .{ "<img src='/files/5/a.webp' width='100' height='50'/>", "<p><img src=\"/files/5/a.webp\" alt=\"\" width=\"100\" height=\"50\"></p>" },
        // Refused: they stay text.
        .{ "<img src=\"javascript:alert(1)\">", "<p>&lt;img src=&quot;javascript:alert(1)&quot;&gt;</p>" },
        .{ "<img src=\"data:image/png;base64,AA\">", "<p>&lt;img src=&quot;data:image/png;base64,AA&quot;&gt;</p>" },
        .{ "<img src=\"https://example.com/a.png\">", "<p>&lt;img src=&quot;https://example.com/a.png&quot;&gt;</p>" },
        .{ "<img src=\"//example.com/files/a.png\">", "<p>&lt;img src=&quot;//example.com/files/a.png&quot;&gt;</p>" },
        .{ "<img src=\"/files/5/a.webp\" onerror=\"x\">", "<p>&lt;img src=&quot;/files/5/a.webp&quot; onerror=&quot;x&quot;&gt;</p>" },
        .{ "<img alt=\"a \"&lt;b&gt;\" src=\"/files/5/a.webp\">", "<p>&lt;img alt=&quot;a &quot;&amp;lt;b&amp;gt;&quot; src=&quot;/files/5/a.webp&quot;&gt;</p>" },
        .{ "<img src=/files/5/a.webp>", "<p>&lt;img src=/files/5/a.webp&gt;</p>" },
        .{ "<img src=\"/files/5/a.webp\" src=\"/files/6/b.webp\">", "<p>&lt;img src=&quot;/files/5/a.webp&quot; src=&quot;/files/6/b.webp&quot;&gt;</p>" },
        .{ "<img src=\"/files/5/a.webp\"width=\"1\">", "<p>&lt;img src=&quot;/files/5/a.webp&quot;width=&quot;1&quot;&gt;</p>" },
        .{ "<img src=\"/files/5/a.webp\" width=\"1em\">", "<p>&lt;img src=&quot;/files/5/a.webp&quot; width=&quot;1em&quot;&gt;</p>" },
        .{ "<img src=\"/files/5/a.webp\" width=\"\">", "<p>&lt;img src=&quot;/files/5/a.webp&quot; width=&quot;&quot;&gt;</p>" },
        .{ "<img src=\"/files/5/a.webp\" alt=\"x\"", "<p>&lt;img src=&quot;/files/5/a.webp&quot; alt=&quot;x&quot;</p>" },
        .{ "<img width=\"100\">", "<p>&lt;img width=&quot;100&quot;&gt;</p>" },
        .{ "<imgx src=\"/files/5/a.webp\">", "<p>&lt;imgx src=&quot;/files/5/a.webp&quot;&gt;</p>" },
        .{ "<IMG src=\"/files/5/a.webp\">", "<p>&lt;IMG src=&quot;/files/5/a.webp&quot;&gt;</p>" },
        .{ "<b>x</b>", "<p>&lt;b&gt;x&lt;/b&gt;</p>" },
        // In code it stays code.
        .{ "`<img src=\"/files/5/a.webp\">`", "<p><code>&lt;img src=&quot;/files/5/a.webp&quot;&gt;</code></p>" },
        .{ "```\n<img src=\"/files/5/a.webp\">\n```", "<pre><code>&lt;img src=&quot;/files/5/a.webp&quot;&gt;\n</code></pre>" },
        .{ "    <img src=\"/files/5/a.webp\">", "<pre><code>&lt;img src=&quot;/files/5/a.webp&quot;&gt;\n</code></pre>" },
    };
    for (cases) |case| try expectHtml(case[1], case[0], .{});
    try expectHtml(
        "<p><img src=\"/projects/x/files/5/a.webp\" alt=\"\" width=\"100\"></p>",
        "<img src=\"/files/5/a.webp\" width=\"100\">",
        .{ .base = "/projects/x" },
    );
}
