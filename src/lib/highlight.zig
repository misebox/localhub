//! Colors one line of code at a time, as `<span class="hl-keyword">`. The kinds
//! are keyword, string, number and comment.

const std = @import("std");

const Writer = std.Io.Writer;
const Words = std.StaticStringMap(void);

pub const Language = struct {
    /// What starts a comment that goes to the end of the line.
    comments: []const []const u8,
    quotes: []const u8,
    keywords: Words,
};

const c_like: Language = .{
    .comments = &.{"//"},
    .quotes = "\"'`",
    .keywords = words(
        \\abstract as async await bool boolean break case catch char class comptime const continue crate def default
        \\defer delete do dyn else enum errdefer error export extends extern false final fn for from func function go if
        \\impl implements import in inline instanceof int interface let long loop map match mod module move mut namespace
        \\new nil null of or orelse override package private protected pub public range readonly ref return satisfies
        \\select self static struct super switch test this throw trait true try type typeof undefined union unreachable
        \\unsafe use using val var void where while yield and
    ),
};

const script: Language = .{
    .comments = &.{"#"},
    .quotes = "\"'`",
    .keywords = words(
        \\and as assert async await begin break case class continue def del do done elif else end ensure esac except
        \\exit export false False fi finally for from function global if import in is lambda local match module nil None
        \\nonlocal not null or pass raise require rescue return self set shift source then true True try unless until
        \\when while with yield
    ),
};

const sql: Language = .{
    .comments = &.{"--"},
    .quotes = "'\"",
    .keywords = words(
        \\add all alter and as asc begin between by case check commit constraint create cross default delete desc
        \\distinct drop else end exists foreign from full group having if in index inner insert into is join key left
        \\like limit not null offset on or order outer primary references returning right rollback select set table then
        \\transaction union unique update values view when where with
    ),
};

const data: Language = .{ .comments = &.{}, .quotes = "\"", .keywords = words("true false null") };

const by_name: std.StaticStringMapWithEql(*const Language, std.ascii.eqlIgnoreCase) = .initComptime(.{
    .{ "c", &c_like },          .{ "cc", &c_like },    .{ "cpp", &c_like },      .{ "cs", &c_like },
    .{ "cts", &c_like },        .{ "dart", &c_like },  .{ "go", &c_like },       .{ "h", &c_like },
    .{ "hpp", &c_like },        .{ "java", &c_like },  .{ "js", &c_like },       .{ "javascript", &c_like },
    .{ "jsx", &c_like },        .{ "kt", &c_like },    .{ "mjs", &c_like },      .{ "moph", &c_like },
    .{ "mts", &c_like },        .{ "php", &c_like },   .{ "rs", &c_like },       .{ "rust", &c_like },
    .{ "scala", &c_like },      .{ "swift", &c_like }, .{ "ts", &c_like },       .{ "tsx", &c_like },
    .{ "typescript", &c_like }, .{ "zig", &c_like },   .{ "zon", &c_like },      .{ "bash", &script },
    .{ "dockerfile", &script }, .{ "ini", &script },   .{ "makefile", &script }, .{ "py", &script },
    .{ "python", &script },     .{ "rb", &script },    .{ "ruby", &script },     .{ "sh", &script },
    .{ "shell", &script },      .{ "tf", &script },    .{ "toml", &script },     .{ "yaml", &script },
    .{ "yml", &script },        .{ "zsh", &script },   .{ "sql", &sql },         .{ "json", &data },
    .{ "jsonc", &c_like },
});

fn words(comptime list: []const u8) Words {
    @setEvalBranchQuota(40_000);
    var entries: []const struct { []const u8 } = &.{};
    var parts = std.mem.tokenizeAny(u8, list, " \n");
    while (parts.next()) |word| entries = entries ++ .{.{word}};
    return .initComptime(entries);
}

/// The language of a fenced code block, such as "zig". Null if it is not known.
pub fn languageOf(name: []const u8) ?*const Language {
    return by_name.get(name);
}

pub fn languageOfPath(path: []const u8) ?*const Language {
    const extension = std.fs.path.extension(path);
    return by_name.get(if (extension.len > 1) extension[1..] else std.fs.path.basename(path));
}

pub fn writeLine(w: *Writer, line: []const u8, language: ?*const Language) Writer.Error!void {
    const known = language orelse return escape(w, line);
    var plain_start: usize = 0;
    var i: usize = 0;
    while (i < line.len) {
        const token = nextToken(line, i, known);
        if (token.kind) |kind| {
            try escape(w, line[plain_start..i]);
            try w.print("<span class=\"hl-{t}\">", .{kind});
            try escape(w, line[i..token.end]);
            try w.writeAll("</span>");
            plain_start = token.end;
        }
        i = token.end;
    }
    try escape(w, line[plain_start..]);
}

const Kind = enum { keyword, string, number, comment };
const Token = struct { kind: ?Kind, end: usize };

fn nextToken(line: []const u8, start: usize, language: *const Language) Token {
    for (language.comments) |mark| {
        if (std.mem.startsWith(u8, line[start..], mark)) return .{ .kind = .comment, .end = line.len };
    }
    const c = line[start];
    if (std.mem.findScalar(u8, language.quotes, c) != null) {
        return if (endOfString(line, start)) |end| .{ .kind = .string, .end = end } else .{ .kind = null, .end = start + 1 };
    }
    if (!isWord(c)) return .{ .kind = null, .end = start + 1 };
    var end = start + 1;
    while (end < line.len and (isWord(line[end]) or (line[end] == '.' and std.ascii.isDigit(c)))) end += 1;
    if (std.ascii.isDigit(c)) return .{ .kind = .number, .end = end };
    var buffer: [16]u8 = undefined;
    const word = line[start..end];
    if (word.len > buffer.len) return .{ .kind = null, .end = end };
    const is_keyword = language.keywords.has(word) or
        (language == &sql and language.keywords.has(std.ascii.lowerString(&buffer, word)));
    return .{ .kind = if (is_keyword) .keyword else null, .end = end };
}

fn isWord(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80;
}

/// Null if the string does not end on this line: the quote may be an apostrophe.
fn endOfString(line: []const u8, start: usize) ?usize {
    var i = start + 1;
    while (i < line.len) : (i += 1) {
        if (line[i] == '\\') {
            i += 1;
        } else if (line[i] == line[start]) return i + 1;
    }
    return null;
}

/// Text in HTML, also in a quoted attribute.
pub fn escape(w: *Writer, text: []const u8) Writer.Error!void {
    var start: usize = 0;
    for (text, 0..) |c, i| {
        const entity = switch (c) {
            '&' => "&amp;",
            '<' => "&lt;",
            '>' => "&gt;",
            '"' => "&quot;",
            '\'' => "&#39;",
            else => continue,
        };
        try w.writeAll(text[start..i]);
        try w.writeAll(entity);
        start = i + 1;
    }
    try w.writeAll(text[start..]);
}

test writeLine {
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "a.ts", "const a = \"<b>\"; // it's", "<span class=\"hl-keyword\">const</span> a = <span class=\"hl-string\">&quot;&lt;b&gt;&quot;</span>; <span class=\"hl-comment\">// it&#39;s</span>" },
        .{ "a.rs", "x: &'a str = 1.5", "x: &amp;&#39;a str = <span class=\"hl-number\">1.5</span>" },
        .{ "a.sh", "echo a1 # no", "echo a1 <span class=\"hl-comment\"># no</span>" },
        .{ "a.sql", "SELECT x", "<span class=\"hl-keyword\">SELECT</span> x" },
        .{ "notes.txt", "const <a>", "const &lt;a&gt;" },
    };
    for (cases) |case| {
        var buffer: [512]u8 = undefined;
        var w: Writer = .fixed(&buffer);
        try writeLine(&w, case[1], languageOfPath(case[0]));
        try std.testing.expectEqualStrings(case[2], w.buffered());
    }
}
