//! Markdown as HTML, close to GitHub's: headings, paragraphs with their line breaks,
//! lists (nested, task lists), quotes and alerts, tables, code, SVG images, folded
//! sections (`<details>` and `<summary>` on their own lines), emphasis, links,
//! autolinks, images and references (see refs.zig). Other text, with raw HTML, is
//! shown as it is, except an `<img>` of an attached file with a size (see parseImgTag).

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
    try renderer.blocks(text, false);
    return out.written();
}

const List = enum { ul, ol };
const Align = enum { none, left, center, right };
const Lines = std.mem.SplitIterator(u8, .scalar);

const Renderer = struct {
    arena: Allocator,
    w: *Writer,
    context: Context,
    /// Links are not nested.
    is_in_link: bool = false,

    const Error = Writer.Error || db_mod.Error || Allocator.Error;

    /// The paragraphs of a tight list item have no `<p>`.
    fn blocks(r: *Renderer, text: []const u8, is_tight: bool) Error!void {
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.peek()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            if (line.len == 0) {
                _ = lines.next();
            } else if (fenceOf(line) != null) {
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
            } else if (listItem(raw) != null) {
                try r.list(&lines);
            } else if (headingLevel(line)) |level| {
                _ = lines.next();
                try r.heading(level, headingText(line, level));
            } else if (setextLevel(lines)) |level| {
                _ = lines.next();
                _ = lines.next();
                try r.heading(level, line);
            } else if (try r.tableColumns(lines)) |aligns| {
                try r.table(&lines, aligns);
            } else {
                try r.paragraph(&lines, is_tight);
            }
        }
    }

    fn heading(r: *Renderer, level: usize, text: []const u8) Error!void {
        try r.w.print("<h{d}>", .{level});
        try r.inlines(text);
        try r.w.print("</h{d}>", .{level});
    }

    fn fence(r: *Renderer, lines: *Lines) Error!void {
        const open = fenceOf(std.mem.trim(u8, lines.next() orelse return, " \t\r")) orelse return;
        const name = open.info[0 .. std.mem.findAny(u8, open.info, " \t{") orelse open.info.len];
        if (std.mem.eql(u8, name, "svg")) return r.svg(lines, open);
        const language = highlight.languageOf(name);
        // The pages draw a Mermaid block as a diagram; without them it stays code.
        try r.w.writeAll(if (std.mem.eql(u8, name, "mermaid")) "<pre class=\"mermaid\"><code>" else "<pre><code>");
        while (lines.next()) |raw| {
            const line = std.mem.trimEnd(u8, raw, "\r");
            if (open.closes(line)) break;
            try highlight.writeLine(r.w, line, language);
            try r.w.writeByte('\n');
        }
        try r.w.writeAll("</code></pre>");
    }

    /// As an `<img>`, which runs no scripts and loads nothing.
    fn svg(r: *Renderer, lines: *Lines, open: Fence) Error!void {
        var source: std.ArrayList(u8) = .empty;
        while (lines.next()) |raw| {
            const line = std.mem.trimEnd(u8, raw, "\r");
            if (open.closes(line)) break;
            try source.print(r.arena, "{s}\n", .{line});
        }
        try r.w.writeAll("<img class=\"svg\" src=\"data:image/svg+xml;base64,");
        try std.base64.standard.Encoder.encodeWriter(r.w, source.items);
        try r.w.writeAll("\" alt=\"SVG image\"");
        if (viewBoxWidth(source.items)) |width| try r.w.print(" width=\"{d}\"", .{width});
        try r.w.writeByte('>');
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
        const first_end = std.mem.findScalar(u8, text.items, '\n') orelse text.items.len;
        if (alertOf(std.mem.trim(u8, text.items[0..first_end], " \t\r"))) |alert| {
            try r.w.print("<div class=\"alert alert-{s}\"><p class=\"alert-title\">{s}</p>", .{ alert.class, alert.title });
            try r.blocks(text.items[first_end..], false);
            return r.w.writeAll("</div>");
        }
        try r.w.writeAll("<blockquote>");
        try r.blocks(text.items, false);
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
        var code: ?Fence = null;
        while (lines.next()) |raw| {
            if (code) |block| {
                if (block.closes(raw)) code = null;
            } else if (fenceOf(std.mem.trim(u8, raw, " \t\r"))) |block| {
                code = block;
            } else if (detailsOpen(raw) != null) {
                depth += 1;
            } else if (isDetailsClose(raw)) {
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
        try r.blocks(text.items, false);
        try r.w.writeAll("</details>");
    }

    /// A blank line between items keeps the list. An item with a blank line in it is loose.
    fn list(r: *Renderer, lines: *Lines) Error!void {
        const first = listItem(lines.peek() orelse return) orelse return;
        var items: std.ArrayList(struct { task: ?bool, text: []const u8 }) = .empty;
        var has_task = false;
        while (lines.peek()) |raw| {
            const item = listItem(raw) orelse break;
            if (item.list != first.list or isRule(raw)) break;
            _ = lines.next();
            has_task = has_task or item.task != null;
            try items.append(r.arena, .{ .task = item.task, .text = try r.itemText(lines, item) });
        }
        try r.w.print("<{t}", .{first.list});
        if (first.list == .ol and first.number != 1) try r.w.print(" start=\"{d}\"", .{first.number});
        if (has_task) try r.w.writeAll(" class=\"contains-task-list\"");
        try r.w.writeByte('>');
        for (items.items) |item| {
            if (item.task) |is_checked| {
                try r.w.writeAll("<li class=\"task\"><input type=\"checkbox\" disabled");
                try r.w.writeAll(if (is_checked) " checked> " else "> ");
            } else try r.w.writeAll("<li>");
            try r.blocks(item.text, std.mem.find(u8, item.text, "\n\n") == null);
            try r.w.writeAll("</li>");
        }
        try r.w.print("</{t}>", .{first.list});
    }

    /// The lines of the item without the indentation of its content. A line with
    /// less indentation joins its paragraph, unless a block starts there.
    fn itemText(r: *Renderer, lines: *Lines, item: ListItem) Error![]const u8 {
        var text: std.ArrayList(u8) = .empty;
        try text.appendSlice(r.arena, item.text);
        var blank_count: usize = 0;
        while (lines.peek()) |raw| : (_ = lines.next()) {
            const line = std.mem.trimEnd(u8, raw, "\r");
            if (std.mem.trim(u8, line, " \t").len == 0) {
                blank_count += 1;
            } else if (isRule(raw)) {
                break;
            } else if (indentOf(line) >= item.content) {
                try text.appendNTimes(r.arena, '\n', blank_count + 1);
                blank_count = 0;
                var column: usize = 0;
                var i: usize = 0;
                while (column < item.content) : (i += 1) column += if (line[i] == '\t') 4 - column % 4 else 1;
                try text.appendNTimes(r.arena, ' ', column - item.content);
                try text.appendSlice(r.arena, line[i..]);
            } else if (blank_count > 0 or startsBlock(raw)) {
                break;
            } else {
                try text.print(r.arena, "\n{s}", .{std.mem.trim(u8, line, " \t")});
            }
        }
        return text.items;
    }

    fn paragraph(r: *Renderer, lines: *Lines, is_tight: bool) Error!void {
        if (!is_tight) try r.w.writeAll("<p>");
        var is_first = true;
        while (lines.peek()) |raw| : (_ = lines.next()) {
            const line = std.mem.trim(u8, raw, " \t\r");
            // The first line can be a `</details>` with no section open, which is text.
            if (line.len == 0 or (!is_first and startsBlock(raw))) break;
            if (!is_first) try r.w.writeAll("<br>");
            is_first = false;
            try r.inlines(line);
        }
        if (!is_tight) try r.w.writeAll("</p>");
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
            '\\' => {
                if (rest.len < 2 or !std.ascii.isPunctuation(rest[1])) return 0;
                try escape(r.w, plain);
                try escape(r.w, rest[1..2]);
                return 2;
            },
            '`' => {
                if (i > plain_start and text[i - 1] == '`') return 0;
                const code = codeSpan(rest) orelse return 0;
                try escape(r.w, plain);
                try r.w.writeAll("<code>");
                try escape(r.w, code.text);
                try r.w.writeAll("</code>");
                return code.len;
            },
            '*', '_', '~' => {
                const c = rest[0];
                if (i > plain_start and text[i - 1] == c) return 0;
                const n = std.mem.findNone(u8, rest, rest[0..1]) orelse rest.len;
                if (if (c == '~') n != 2 else n > 3) return 0;
                if (!flanking(text, i, n).opens) return 0;
                const end = closer(rest, n) orelse return 0;
                const tag = if (c == '~') "del" else if (n == 1) "em" else "strong";
                try escape(r.w, plain);
                if (n == 3) try r.w.writeAll("<em>");
                try r.w.print("<{s}>", .{tag});
                try r.inlines(rest[n..end]);
                try r.w.print("</{s}>", .{tag});
                if (n == 3) try r.w.writeAll("</em>");
                return end + n;
            },
            '!' => {
                const image = parseLink(rest[1..]) orelse return 0;
                if (!isImageUrl(image.url)) return 0;
                try escape(r.w, plain);
                try r.writeImage(.{ .src = image.url, .alt = image.text, .len = 1 + image.len });
                return 1 + image.len;
            },
            '<' => {
                if (parseImgTag(rest)) |image| {
                    try escape(r.w, plain);
                    try r.writeImage(image);
                    return image.len;
                }
                if (r.is_in_link) return 0;
                const url = angleUrl(rest) orelse return 0;
                try escape(r.w, plain);
                try r.writeLink(url, url);
                return url.len + 2;
            },
            '[' => {
                if (r.is_in_link) return 0;
                const link = parseLink(rest) orelse return 0;
                try escape(r.w, plain);
                try r.w.writeAll("<a href=\"");
                try r.writeUrl(link.url);
                try r.w.writeAll("\">");
                r.is_in_link = true;
                defer r.is_in_link = false;
                try r.inlines(link.text);
                try r.w.writeAll("</a>");
                return link.len;
            },
            'h' => {
                if (r.is_in_link) return 0;
                if (i > 0 and std.mem.findScalar(u8, " \t*_~(", text[i - 1]) == null) return 0;
                const url = bareUrl(rest) orelse return 0;
                try escape(r.w, plain);
                try r.writeLink(url, url);
                return url.len;
            },
            '#', '@', 'i', 'p', 'r' => {
                if (r.is_in_link) return 0;
                if (i > 0 and isWordEnd(text[i - 1])) return 0;
                const ref = refs.parse(rest) orelse return 0;
                const href = try r.hrefOf(ref) orelse return 0;
                try escape(r.w, plain);
                try r.writeLink(href, rest[0..ref.len]);
                return ref.len;
            },
            else => return 0,
        }
    }

    fn writeLink(r: *Renderer, href: []const u8, text: []const u8) Error!void {
        try r.w.writeAll("<a href=\"");
        try r.writeUrl(href);
        try r.w.writeAll("\">");
        try escape(r.w, text);
        try r.w.writeAll("</a>");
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

    /// A path on this site goes under the project's pages, and "/3" under those
    /// of the kind of #3. Without the kind it stays, for the server to look up.
    fn writeUrl(r: *Renderer, url: []const u8) Error!void {
        if (url.len > 0 and url[0] == '/') {
            try escape(r.w, r.context.base);
            if (itemOfPath(url)) |id| {
                if (try r.kindOf(id)) |kind| try r.w.print("/{t}s", .{kind});
            }
        }
        try escape(r.w, url);
    }

    /// 3 of "/3", "/3/files" and "/3#2".
    fn itemOfPath(path: []const u8) ?u32 {
        const end = std.mem.findAnyPos(u8, path, 1, "/?#") orelse path.len;
        const number = path[1..end];
        if (std.mem.findNone(u8, number, "0123456789") != null) return null;
        return std.fmt.parseInt(u32, number, 10) catch null;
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

    fn kindOf(r: *Renderer, id: u32) Error!?db_mod.items.Kind {
        const db = r.context.db orelse return null;
        return db_mod.items.findKind(db, r.arena, id);
    }

    fn branchOf(r: *Renderer, id: u32) Error!?[]const u8 {
        const db = r.context.db orelse return null;
        return db_mod.items.findGitRef(db, r.arena, id);
    }
};

/// The width of the viewBox of an `<svg>` with no width: without it, the image
/// would fill the column.
fn viewBoxWidth(source: []const u8) ?u32 {
    const start = std.mem.find(u8, source, "<svg") orelse return null;
    const end = std.mem.findScalarPos(u8, source, start, '>') orelse return null;
    const tag = source[start..end];
    if (std.mem.find(u8, tag, " width=") != null) return null;
    const attribute = "viewBox=\"";
    const at = std.mem.find(u8, tag, attribute) orelse return null;
    const value = tag[at + attribute.len ..];
    var numbers = std.mem.tokenizeAny(u8, value[0 .. std.mem.findScalar(u8, value, '"') orelse return null], " ,");
    _ = numbers.next();
    _ = numbers.next();
    const width = std.fmt.parseFloat(f64, numbers.next() orelse return null) catch return null;
    return if (width >= 1 and width <= 10000) @intFromFloat(@round(width)) else null;
}

/// "x" for "# x" is 1, up to 6.
fn headingLevel(line: []const u8) ?usize {
    const level = std.mem.findNone(u8, line, "#") orelse return null;
    return if (level >= 1 and level <= 6 and line[level] == ' ') level else null;
}

/// "a" for "## a ##": the "#"s at the end go when a space is before them.
fn headingText(line: []const u8, level: usize) []const u8 {
    const text = std.mem.trim(u8, line[level..], " \t");
    const rest = std.mem.trimEnd(u8, text, "#");
    if (rest.len == 0) return rest;
    if (rest.len == text.len or (rest[rest.len - 1] != ' ' and rest[rest.len - 1] != '\t')) return text;
    return std.mem.trimEnd(u8, rest, " \t");
}

/// 1 or 2 if the line after the next is "===" or "---". `lines` is a copy.
fn setextLevel(lines: Lines) ?usize {
    var next = lines;
    _ = next.next();
    const raw = next.next() orelse return null;
    if ((std.mem.findNone(u8, raw, " ") orelse return null) > 3) return null;
    const line = std.mem.trim(u8, raw, " \t\r");
    if (line.len == 0) return null;
    if (std.mem.findNone(u8, line, "=") == null) return 1;
    return if (std.mem.findNone(u8, line, "-") == null) 2 else null;
}

/// Whether a block other than a paragraph starts at the line, which ends a paragraph.
fn startsBlock(raw: []const u8) bool {
    const line = std.mem.trim(u8, raw, " \t\r");
    return line[0] == '>' or fenceOf(line) != null or listItem(raw) != null or headingLevel(line) != null or
        isRule(raw) or detailsOpen(raw) != null or isDetailsClose(raw);
}

const Fence = struct {
    char: u8,
    len: usize,
    info: []const u8,

    /// As many of its "`" or "~" or more, alone on the line.
    fn closes(fence: Fence, line: []const u8) bool {
        const text = std.mem.trim(u8, line, " \t\r");
        return text.len >= fence.len and std.mem.findNone(u8, text, &.{fence.char}) == null;
    }
};

/// "```zig" or "~~~zig": three or more of them. After "`"s the info has no "`".
fn fenceOf(line: []const u8) ?Fence {
    if (line.len < 3 or (line[0] != '`' and line[0] != '~')) return null;
    const len = std.mem.findNone(u8, line, line[0..1]) orelse line.len;
    if (len < 3) return null;
    const info = std.mem.trim(u8, line[len..], " \t\r");
    if (line[0] == '`' and std.mem.findScalar(u8, info, '`') != null) return null;
    return .{ .char = line[0], .len = len, .info = info };
}

const Alert = struct { class: []const u8, title: []const u8 };

const alerts = [_]Alert{
    .{ .class = "note", .title = "Note" },
    .{ .class = "tip", .title = "Tip" },
    .{ .class = "important", .title = "Important" },
    .{ .class = "warning", .title = "Warning" },
    .{ .class = "caution", .title = "Caution" },
};

/// "[!NOTE]" and the others, in any case.
fn alertOf(line: []const u8) ?Alert {
    if (line.len < 3 or !std.mem.startsWith(u8, line, "[!") or line[line.len - 1] != ']') return null;
    for (alerts) |alert| if (std.ascii.eqlIgnoreCase(line[2 .. line.len - 1], alert.class)) return alert;
    return null;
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

const ListItem = struct {
    list: List,
    number: u32 = 1,
    /// The column its content starts at.
    content: usize = 0,
    /// Whether the box is ticked, or null if it is not a task.
    task: ?bool = null,
    text: []const u8 = "",
};

/// "- a", "* a", "+ a", "1. a" or "1) a", indented or not. A task starts with "[ ]" or "[x]".
fn listItem(raw: []const u8) ?ListItem {
    const line = std.mem.trimEnd(u8, raw, " \t\r");
    const start = std.mem.findNone(u8, line, " \t") orelse return null;
    const rest = line[start..];
    var item: ListItem = .{ .list = .ul };
    var marker_len: usize = 1;
    if (std.mem.findScalar(u8, "-*+", rest[0]) == null) {
        const digits = std.mem.findNone(u8, rest, "0123456789") orelse return null;
        if (digits == 0 or digits > 9 or (rest[digits] != '.' and rest[digits] != ')')) return null;
        item.list = .ol;
        item.number = std.fmt.parseInt(u32, rest[0..digits], 10) catch return null;
        marker_len = digits + 1;
    }
    const after = rest[marker_len..];
    const pad = std.mem.findNone(u8, after, " \t") orelse return null;
    if (pad == 0) return null;
    item.content = indentOf(line[0..start]) + marker_len + pad;
    item.text = after[pad..];
    const text = item.text;
    if (text.len > 4 and text[0] == '[' and text[2] == ']' and (text[3] == ' ' or text[3] == '\t')) {
        if (std.mem.findScalar(u8, " xX", text[1]) == null) return item;
        item.task = text[1] != ' ';
        item.text = std.mem.trimStart(u8, text[4..], " \t");
    }
    return item;
}

/// Columns of the spaces and tabs at the start. A tab goes to the next multiple of 4.
fn indentOf(line: []const u8) usize {
    var column: usize = 0;
    for (line) |c| switch (c) {
        ' ' => column += 1,
        '\t' => column += 4 - column % 4,
        else => break,
    };
    return column;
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

/// "`a`" or "`` a`b ``" at the start of `text`: it ends at as many "`" as it starts with.
fn codeSpan(text: []const u8) ?struct { text: []const u8, len: usize } {
    const n = std.mem.findNone(u8, text, "`") orelse return null;
    var i = n;
    while (std.mem.findScalarPos(u8, text, i, '`')) |start| {
        const end = std.mem.findNonePos(u8, text, start, "`") orelse text.len;
        if (end - start == n) {
            const code = text[n..start];
            const is_padded = code.len >= 2 and code[0] == ' ' and code[code.len - 1] == ' ' and std.mem.findNone(u8, code, " ") != null;
            return .{ .text = if (is_padded) code[1 .. code.len - 1] else code, .len = end };
        }
        i = end;
    }
    return null;
}

/// Whether the run of `n` "*", "_" or "~" at `i` can open or close emphasis. As
/// with GitHub's "_", never inside a word: "2*3*4" stays text.
fn flanking(text: []const u8, i: usize, n: usize) struct { opens: bool, closes: bool } {
    const before = if (i > 0) text[i - 1] else ' ';
    const after = if (i + n < text.len) text[i + n] else ' ';
    const is_punct_before = std.ascii.isPunctuation(before);
    const is_punct_after = std.ascii.isPunctuation(after);
    const is_left = !std.ascii.isWhitespace(after) and (!is_punct_after or std.ascii.isWhitespace(before) or is_punct_before);
    const is_right = !std.ascii.isWhitespace(before) and (!is_punct_before or std.ascii.isWhitespace(after) or is_punct_after);
    return .{
        .opens = is_left and (!is_right or is_punct_before),
        .closes = is_right and (!is_left or is_punct_after),
    };
}

/// Where the run of `n` that closes the run at the start of `text` starts.
fn closer(text: []const u8, n: usize) ?usize {
    var i = n;
    while (i < text.len) {
        if (text[i] == '\\') {
            i += 2;
        } else if (text[i] == '`') {
            i = if (codeSpan(text[i..])) |code| i + code.len else std.mem.findNonePos(u8, text, i, "`") orelse text.len;
        } else if (text[i] == text[0]) {
            const end = std.mem.findNonePos(u8, text, i, text[0..1]) orelse text.len;
            if (end - i == n and flanking(text, i, n).closes) return i;
            i = end;
        } else i += 1;
    }
    return null;
}

/// "https://…" at the start of `text`, up to a space or "<", without the punctuation
/// at its end or a ")" that closes nothing in it.
fn bareUrl(text: []const u8) ?[]const u8 {
    const scheme_len: usize = if (std.mem.startsWith(u8, text, "https://")) 8 else if (std.mem.startsWith(u8, text, "http://")) 7 else return null;
    var url = text[0 .. std.mem.findAny(u8, text, " \t<") orelse text.len];
    while (url.len > scheme_len) {
        const last = url[url.len - 1];
        const is_unmatched = last == ')' and std.mem.countScalar(u8, url, '(') < std.mem.countScalar(u8, url, ')');
        if (!is_unmatched and std.mem.findScalar(u8, ".,:;!?'\"*_~", last) == null) break;
        url = url[0 .. url.len - 1];
    }
    return if (url.len > scheme_len and isSafeUrl(url)) url else null;
}

/// "https://…" for "<https://…>" at the start of `text`.
fn angleUrl(text: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, text, "<http://") and !std.mem.startsWith(u8, text, "<https://")) return null;
    const end = std.mem.findAnyPos(u8, text, 1, " \t<>") orelse return null;
    const url = text[1..end];
    return if (text[end] == '>' and isSafeUrl(url)) url else null;
}

/// "[text](url)" at the start of `text`. The text can have brackets in pairs.
fn parseLink(text: []const u8) ?struct { text: []const u8, url: []const u8, len: usize } {
    if (text.len == 0 or text[0] != '[') return null;
    var depth: usize = 0;
    var i: usize = 0;
    const close = while (i < text.len) : (i += 1) {
        switch (text[i]) {
            '\\' => i += 1,
            '[' => depth += 1,
            ']' => {
                depth -= 1;
                if (depth == 0) break i;
            },
            else => {},
        }
    } else return null;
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
        .{ "- a\n* b\n1. c\n\ntext", "<ul><li>a</li><li>b</li></ul><ol><li>c</li></ol><p>text</p>" },
        .{ "> a\n> > b\n>\n> c\nd", "<blockquote><p>a</p><blockquote><p>b</p></blockquote><p>c</p></blockquote><p>d</p>" },
        .{ "```zig x\nconst a\n\n# <\n```\nb", "<pre><code><span class=\"hl-keyword\">const</span> a\n\n# &lt;\n</code></pre><p>b</p>" },
        .{ "```\nopen", "<pre><code>open\n</code></pre>" },
        .{ "```mermaid\ngraph LR\n  a --> b\n```", "<pre class=\"mermaid\"><code>graph LR\n  a --&gt; b\n</code></pre>" },
        .{ "    a\n\n    b\n\nc\n    d", "<pre><code>a\n\nb\n</code></pre><p>c<br>d</p>" },
        .{ "#no heading\n####### no", "<p>#no heading<br>####### no</p>" },
        .{ "a|b\n:-|-:\n`x\\|y`|\nend", "<table><thead><tr><th align=\"left\">a</th><th align=\"right\">b</th></tr></thead><tbody><tr><td align=\"left\"><code>x|y</code></td><td align=\"right\"></td></tr></tbody></table><p>end</p>" },
        .{ "a | b\nc", "<p>a | b<br>c</p>" },
        .{ "a\n---\n* * *\n- a\n   _ _ _\n--\n    ---", "<h2>a</h2><hr><ul><li>a</li></ul><hr><p>--<br>---</p>" },
        .{ "a|b\n---|---\n---", "<table><thead><tr><th>a</th><th>b</th></tr></thead><tbody></tbody></table><hr>" },
        .{ "", "" },
    };
    for (cases) |case| try expectHtml(case[1], case[0], .{});
}

test "headings" {
    const cases = [_][2][]const u8{
        .{ "## a ##\n## b#\n# \\#\n### c ###  \n## ##", "<h2>a</h2><h2>b#</h2><h1>#</h1><h3>c</h3><h2></h2>" },
        .{ "A\n===\nB\n---\nC\nD\n---\nE\n===", "<h1>A</h1><h2>B</h2><p>C<br>D</p><hr><h1>E</h1>" },
        .{ "a\n    ===\n\n\\# b", "<p>a<br>===</p><p># b</p>" },
    };
    for (cases) |case| try expectHtml(case[1], case[0], .{});
}

test "lists" {
    const cases = [_][2][]const u8{
        .{ "+ a\n+ b", "<ul><li>a</li><li>b</li></ul>" },
        .{ "3. a\n4) b\n\n1. c", "<ol start=\"3\"><li>a</li><li>b</li><li>c</li></ol>" },
        .{ "1) a\n- b", "<ol><li>a</li></ol><ul><li>b</li></ul>" },
        .{ "- a\n  - b\n    - c\n  - d\n- e", "<ul><li>a<ul><li>b<ul><li>c</li></ul></li><li>d</li></ul></li><li>e</li></ul>" },
        .{ "1. a\n   - b\n2. c", "<ol><li>a<ul><li>b</li></ul></li><li>c</li></ol>" },
        .{ "- a\nb\n  c\n- d\ne", "<ul><li>a<br>b<br>c</li><li>d<br>e</li></ul>" },
        .{ "1. a\n\n   b\n\n   ```\n   x\n   ```\n2. c", "<ol><li><p>a</p><p>b</p><pre><code>x\n</code></pre></li><li>c</li></ol>" },
        .{ "- a\n\n- b\n\nc", "<ul><li>a</li><li>b</li></ul><p>c</p>" },
        .{ "- a\n# b", "<ul><li>a</li></ul><h1>b</h1>" },
        .{ "- a\n\t- b", "<ul><li>a<ul><li>b</li></ul></li></ul>" },
        .{ "- [ ] a\n- [x] b\n- [X] c\n- d\n- [y] e\n-  [ ]", "<ul class=\"contains-task-list\"><li class=\"task\"><input type=\"checkbox\" disabled> a</li><li class=\"task\"><input type=\"checkbox\" disabled checked> b</li><li class=\"task\"><input type=\"checkbox\" disabled checked> c</li><li>d</li><li>[y] e</li><li>[ ]</li></ul>" },
        .{ "2. [ ] a\n   - [x] b", "<ol start=\"2\" class=\"contains-task-list\"><li class=\"task\"><input type=\"checkbox\" disabled> a<ul class=\"contains-task-list\"><li class=\"task\"><input type=\"checkbox\" disabled checked> b</li></ul></li></ol>" },
        .{ "-a\n+1\n1.5\n1234567890. a", "<p>-a<br>+1<br>1.5<br>1234567890. a</p>" },
    };
    for (cases) |case| try expectHtml(case[1], case[0], .{});
}

test "fences" {
    const cases = [_][2][]const u8{
        .{ "~~~\n```\n~~~", "<pre><code>```\n</code></pre>" },
        .{ "````\n```\nx\n```\n````", "<pre><code>```\nx\n```\n</code></pre>" },
        .{ "~~~\na\n```\n~~~~\nb", "<pre><code>a\n```\n</code></pre><p>b</p>" },
        .{ "```\na\n~~~\n``\n```", "<pre><code>a\n~~~\n``\n</code></pre>" },
        .{ "~~~mermaid\ngraph LR\n~~~", "<pre class=\"mermaid\"><code>graph LR\n</code></pre>" },
        .{ "``` a`b\nc", "<p>``` a`b<br>c</p>" },
        .{ "a\n~~~\nb\n~~~", "<p>a</p><pre><code>b\n</code></pre>" },
        .{ "<details>\n~~~\n</details>\n~~~\n</details>", "<details><pre><code>&lt;/details&gt;\n</code></pre></details>" },
        .{ "```svg\n<svg><script>x</script></svg>\n```", "<img class=\"svg\" src=\"data:image/svg+xml;base64,PHN2Zz48c2NyaXB0Png8L3NjcmlwdD48L3N2Zz4K\" alt=\"SVG image\">" },
        .{ "~~~svg\n<svg/>\n~~~\na", "<img class=\"svg\" src=\"data:image/svg+xml;base64,PHN2Zy8+Cg==\" alt=\"SVG image\"><p>a</p>" },
        .{ "```svg\n<svg viewBox=\"0 0 300.4 80\"/>\n```", "<img class=\"svg\" src=\"data:image/svg+xml;base64,PHN2ZyB2aWV3Qm94PSIwIDAgMzAwLjQgODAiLz4K\" alt=\"SVG image\" width=\"300\">" },
        .{ "```svg\n<svg width=\"50\" viewBox=\"0 0 300 80\"/>\n```", "<img class=\"svg\" src=\"data:image/svg+xml;base64,PHN2ZyB3aWR0aD0iNTAiIHZpZXdCb3g9IjAgMCAzMDAgODAiLz4K\" alt=\"SVG image\">" },
    };
    for (cases) |case| try expectHtml(case[1], case[0], .{});
}

test "alerts" {
    const cases = [_][2][]const u8{
        .{ "> [!NOTE]\n> a\n> b", "<div class=\"alert alert-note\"><p class=\"alert-title\">Note</p><p>a<br>b</p></div>" },
        .{ "> [!warning]\n> - a", "<div class=\"alert alert-warning\"><p class=\"alert-title\">Warning</p><ul><li>a</li></ul></div>" },
        .{ "> [!Tip]\n> a\n\n> [!IMPORTANT]\n> b\n\n> [!CAUTION]\n> c", "<div class=\"alert alert-tip\"><p class=\"alert-title\">Tip</p><p>a</p></div><div class=\"alert alert-important\"><p class=\"alert-title\">Important</p><p>b</p></div><div class=\"alert alert-caution\"><p class=\"alert-title\">Caution</p><p>c</p></div>" },
        // Lookalikes stay quotes or text.
        .{ "> [!NOTE] a\n> b", "<blockquote><p>[!NOTE] a<br>b</p></blockquote>" },
        .{ "> [!INFO]\n> a", "<blockquote><p>[!INFO]<br>a</p></blockquote>" },
        .{ "> a\n> [!NOTE]", "<blockquote><p>a<br>[!NOTE]</p></blockquote>" },
        .{ "[!NOTE]\na", "<p>[!NOTE]<br>a</p>" },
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
        // Emphasis.
        .{ "*a* _b_ **c** __d__ ~~e~~ ***f***", "<p><em>a</em> <em>b</em> <strong>c</strong> <strong>d</strong> <del>e</del> <em><strong>f</strong></em></p>" },
        .{ "**a *b* c** *a **b** c* *[a](/1)*", "<p><strong>a <em>b</em> c</strong> <em>a <strong>b</strong> c</em> <em><a href=\"/1\">a</a></em></p>" },
        .{ "snake_case_name 2*3*4 a * b ** _a_b ~a~ ~~~c~~~ ~~ a~~", "<p>snake_case_name 2*3*4 a * b ** _a_b ~a~ ~~~c~~~ ~~ a~~</p>" },
        .{ "*a `*` b* \\*c\\* \\_d_", "<p><em>a <code>*</code> b</em> *c* _d_</p>" },
        // Code spans.
        .{ "`` a ` b `` ``x`y`` ` a ` `  ` ``a`", "<p><code>a ` b</code> <code>x`y</code> <code>a</code> <code>  </code> ``a`</p>" },
        // Backslash escapes.
        .{ "\\#3 \\*a\\* \\[b](/1) \\a \\\\ \\`c`", "<p>#3 *a* [b](/1) \\a \\ `c`</p>" },
        // Autolinks.
        .{ "see https://example.com/a_b?x=1&y=2.", "<p>see <a href=\"https://example.com/a_b?x=1&amp;y=2\">https://example.com/a_b?x=1&amp;y=2</a>.</p>" },
        .{ "(https://example.com/a_(b)) <https://example.com/c> https://example.com/<b>", "<p>(<a href=\"https://example.com/a_(b)\">https://example.com/a_(b)</a>) <a href=\"https://example.com/c\">https://example.com/c</a> <a href=\"https://example.com/\">https://example.com/</a>&lt;b&gt;</p>" },
        .{ "javascript:alert(1) <javascript:x> xhttps://a.example `https://b.example` https:// \\https://c.example <https://d.example x>", "<p>javascript:alert(1) &lt;javascript:x&gt; xhttps://a.example <code>https://b.example</code> https:// \\https://c.example &lt;https://d.example x&gt;</p>" },
        // Link text.
        .{ "[`a` *b* #3 https://a.example](/1) ![*c*](/files/1/c.webp)", "<p><a href=\"/1\"><code>a</code> <em>b</em> #3 https://a.example</a> <img src=\"/files/1/c.webp\" alt=\"*c*\"></p>" },
        .{ "[![x](/files/1/a.webp)](https://example.com/) [a [b](/2)](/1)", "<p><a href=\"https://example.com/\"><img src=\"/files/1/a.webp\" alt=\"x\"></a> <a href=\"/1\">a [b](/2)</a></p>" },
    };
    for (cases) |case| try expectHtml(case[1], case[0], .{ .at = "feature/x" });
    try expectHtml(
        "<p><a href=\"/projects/x/3\">#3</a> <a href=\"/projects/x/4\">b</a> <img src=\"/projects/x/files/5/a.webp\" alt=\"c\"> <a href=\"https://example.com/\">d</a></p>",
        "#3 [b](/4) ![c](/files/5/a.webp) [d](https://example.com/)",
        .{ .base = "/projects/x" },
    );
}

test "a reference goes to the page of the item's kind" {
    var db: db_mod.Db = try .open(testing.allocator, ":memory:");
    defer db.close();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const by: db_mod.By = .{ .author = .{ .kind = .human, .name = "user" }, .at = "2026-01-31T09:15:00Z" };
    const issue = try db_mod.issues.create(&db, arena.allocator(), .{ .title = "Bug", .slug = "bug" }, by);
    _ = try db_mod.proposals.create(&db, arena.allocator(), .{ .title = "Fix", .branch = null, .base_branch = "main", .is_draft = true, .issues = &.{issue} }, by);
    try expectHtml(
        "<p><a href=\"/projects/x/issues/1#2\">#1.2</a> <a href=\"/projects/x/proposals/2\">proposal#2</a> <a href=\"/projects/x/3\">#3</a></p>",
        "#1.2 proposal#2 #3",
        .{ .db = &db, .base = "/projects/x" },
    );
    try expectHtml(
        "<p><a href=\"/projects/x/issues/1#2\">a</a> <a href=\"/projects/x/proposals/2/files\">b</a> <a href=\"/projects/x/3\">c</a> <a href=\"/projects/x/issues/2\">d</a></p>",
        "[a](/1#2) [b](/2/files) [c](/3) [d](/issues/2)",
        .{ .db = &db, .base = "/projects/x" },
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
