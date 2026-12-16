const std = @import("std");

const by_extension: std.StaticStringMapWithEql([]const u8, std.ascii.eqlIgnoreCase) = .initComptime(.{
    .{ ".png", "image/png" },
    .{ ".jpg", "image/jpeg" },
    .{ ".jpeg", "image/jpeg" },
    .{ ".gif", "image/gif" },
    .{ ".webp", "image/webp" },
    .{ ".avif", "image/avif" },
    .{ ".svg", "image/svg+xml" },
    .{ ".mp4", "video/mp4" },
    .{ ".webm", "video/webm" },
    .{ ".mov", "video/quicktime" },
    .{ ".mp3", "audio/mpeg" },
    .{ ".m4a", "audio/mp4" },
    .{ ".wav", "audio/wav" },
    .{ ".ogg", "audio/ogg" },
    .{ ".pdf", "application/pdf" },
    .{ ".zip", "application/zip" },
    .{ ".md", "text/markdown" },
    .{ ".html", "text/html" },
    .{ ".css", "text/css" },
    .{ ".csv", "text/csv" },
    .{ ".json", "application/json" },
    .{ ".js", "application/javascript" },
    .{ ".xml", "application/xml" },
    .{ ".toml", "application/toml" },
    .{ ".yaml", "application/yaml" },
    .{ ".yml", "application/yaml" },
    .{ ".txt", "text/plain" },
    .{ ".log", "text/plain" },
    .{ ".patch", "text/plain" },
    .{ ".diff", "text/plain" },
    .{ ".ts", "text/plain" },
    .{ ".tsx", "text/plain" },
    .{ ".jsx", "text/plain" },
    .{ ".zig", "text/plain" },
    .{ ".rs", "text/plain" },
    .{ ".go", "text/plain" },
    .{ ".py", "text/plain" },
    .{ ".sh", "text/plain" },
    .{ ".sql", "text/plain" },
});

/// The media type of a file from its extension.
pub fn ofName(name: []const u8) []const u8 {
    return by_extension.get(std.fs.path.extension(name)) orelse "application/octet-stream";
}

test ofName {
    try std.testing.expectEqualStrings("image/png", ofName("Login.PNG"));
    try std.testing.expectEqualStrings("application/octet-stream", ofName("core"));
}
