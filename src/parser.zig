/// Markdown parser: extracts title, headings, and body text from markdown files.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Document = struct {
    path: []u8,
    title: []u8,
    headings: []u8,
    body: []u8,

    pub fn deinit(self: *Document, allocator: Allocator) void {
        allocator.free(self.path);
        allocator.free(self.title);
        allocator.free(self.headings);
        allocator.free(self.body);
    }
};

fn isH1(line: []const u8) bool {
    const trimmed = std.mem.trimStart(u8, line, " \t");
    if (trimmed.len == 0) return false;
    if (trimmed[0] != '#') return false;
    if (trimmed.len == 1) return true;
    if (trimmed[1] == ' ') return true;
    return false;
}

fn isHeading(line: []const u8) bool {
    const trimmed = std.mem.trimStart(u8, line, " \t");
    if (trimmed.len == 0) return false;
    if (trimmed[0] != '#') return false;

    var count: usize = 0;
    while (count < trimmed.len and count < 6 and trimmed[count] == '#') : (count += 1) {}

    if (count >= 1 and count < 7) {
        if (count == trimmed.len) return true;
        if (trimmed[count] == ' ') return true;
    }
    return false;
}

fn extractHeadingText(line: []const u8) []const u8 {
    const trimmed = std.mem.trimStart(u8, line, " \t");
    var i: usize = 0;
    while (i < trimmed.len and i < 6 and trimmed[i] == '#') : (i += 1) {}
    if (i < trimmed.len and trimmed[i] == ' ') i += 1;
    return std.mem.trim(u8, trimmed[i..], " \t\n\r");
}

pub fn parseMarkdown(allocator: Allocator, path: []const u8, content: []const u8) !Document {
    var title_buf: std.ArrayList(u8) = .empty;
    var headings_buf: std.ArrayList(u8) = .empty;
    var body_buf: std.ArrayList(u8) = .empty;

    errdefer {
        title_buf.deinit(allocator);
        headings_buf.deinit(allocator);
        body_buf.deinit(allocator);
    }

    var found_h1 = false;

    var lines = std.mem.tokenizeAny(u8, content, "\r\n");
    while (lines.next()) |line| {
        if (isHeading(line)) {
            const text = extractHeadingText(line);

            if (!found_h1 and isH1(line)) {
                try title_buf.appendSlice(allocator, text);
                found_h1 = true;
            } else {
                try headings_buf.appendSlice(allocator, text);
                try headings_buf.append(allocator, '\n');
            }
        } else {
            try body_buf.appendSlice(allocator, line);
            try body_buf.append(allocator, '\n');
        }
    }

    var title: []u8 = undefined;
    if (!found_h1) {
        const filename = std.fs.path.basename(path);
        if (std.mem.endsWith(u8, filename, ".md")) {
            title = try allocator.dupe(u8, filename[0 .. filename.len - 3]);
        } else {
            title = try allocator.dupe(u8, filename);
        }
    } else {
        title = try title_buf.toOwnedSlice(allocator);
    }

    return Document{
        .path = try allocator.dupe(u8, path),
        .title = title,
        .headings = try headings_buf.toOwnedSlice(allocator),
        .body = try body_buf.toOwnedSlice(allocator),
    };
}

test "parse markdown separates title headings and body" {
    var doc = try parseMarkdown(std.testing.allocator, "notes/example.md",
        \\# Main Title
        \\
        \\Intro paragraph.
        \\## Details
        \\More text.
    );
    defer doc.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("Main Title", doc.title);
    try std.testing.expect(std.mem.indexOf(u8, doc.headings, "Details") != null);
    try std.testing.expect(std.mem.indexOf(u8, doc.body, "Intro paragraph") != null);
}

test "parse markdown uses filename when h1 is missing" {
    var doc = try parseMarkdown(std.testing.allocator, "nested/machine-learning.md", "Body only.");
    defer doc.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("machine-learning", doc.title);
}
