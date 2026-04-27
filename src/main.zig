/// BM25F Search - a field-aware BM25 search tool for markdown files.
const std = @import("std");
const index = @import("index.zig");
const search = @import("search.zig");
const Allocator = std.mem.Allocator;
const Io = std.Io;

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;

    // Collect command line args (skip argv[0] which is the program path)
    var args_list: std.ArrayList([]const u8) = .empty;
    defer args_list.deinit(allocator);
    var arg_iter = std.process.Args.Iterator.initAllocator(init.minimal.args, allocator) catch unreachable;
    defer arg_iter.deinit();
    _ = arg_iter.next(); // skip argv[0] (program path)
    while (arg_iter.next()) |arg| {
        try args_list.append(allocator, arg);
    }
    const args = args_list.items;

    if (args.len < 1) {
        try printUsage(io);
        return;
    }

    const command = args[0];
    if (std.mem.eql(u8, command, "index")) {
        return runIndex(allocator, io, args[1..]);
    } else if (std.mem.eql(u8, command, "search")) {
        return runSearch(allocator, io, args[1..]);
    } else {
        try writeStr(io, Io.File.stderr(), "Unknown command: ");
        try writeStr(io, Io.File.stderr(), command);
        try writeStr(io, Io.File.stderr(), "\n");
        try printUsage(io);
        return;
    }
}

fn printUsage(io: Io) !void {
    const out = Io.File.stderr();
    try writeStr(io, out,
        \\Usage:
        \\  bm25f index <directory> [--output <index_file>]
        \\  bm25f search <query> --index <index_file>
        \\
        \\Commands:
        \\  index    Build an inverted index from markdown files
        \\  search   Search the index for a query
        \\
        \\Options:
        \\  --output, -o   Path for the index file (default: ./bm25f.index)
        \\  --index,  -i   Path to the index file (default: ./bm25f.index)
        \\
    );
}

fn runIndex(allocator: Allocator, io: Io, args: []const []const u8) !void {
    var dir_path: ?[]const u8 = null;
    var output_path: []const u8 = "bm25f.index";

    var i: usize = 0;
    while (i < args.len) {
        if (std.mem.eql(u8, args[i], "--output") or std.mem.eql(u8, args[i], "-o")) {
            if (i + 1 >= args.len) {
                try writeStr(io, Io.File.stderr(), "Error: --output requires a path\n");
                return;
            }
            output_path = args[i + 1];
            i += 2;
        } else if (dir_path == null) {
            dir_path = args[i];
            i += 1;
        } else {
            try writeStr(io, Io.File.stderr(), "Error: unexpected argument: ");
            try writeStr(io, Io.File.stderr(), args[i]);
            try writeStr(io, Io.File.stderr(), "\n");
            return;
        }
    }

    if (dir_path == null) {
        try writeStr(io, Io.File.stderr(), "Error: directory path required\n");
        return;
    }

    const cwd = Io.Dir.cwd();
    var root_dir = try cwd.openDir(io, dir_path.?, .{ .iterate = true });
    defer root_dir.close(io);

    var idx = index.Index.init(allocator);
    defer idx.deinit();

    var walker = try root_dir.walk(allocator);
    defer walker.deinit();

    var count: usize = 0;
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.basename, ".md")) continue;

        var path_buf: std.ArrayList(u8) = .empty;
        defer path_buf.deinit(allocator);
        try path_buf.appendSlice(allocator, dir_path.?);
        if (!std.mem.endsWith(u8, dir_path.?, "/")) {
            try path_buf.append(allocator, std.fs.path.sep);
        }
        try path_buf.appendSlice(allocator, entry.path);
        const full_path = path_buf.items;

        var f = try entry.dir.openFile(io, entry.basename, .{});
        defer f.close(io);

        var content = try readAllFile(allocator, io, f);
        defer content.deinit(allocator);

        try idx.addDocument(full_path, content.items);
        count += 1;

        if (count % 100 == 0) {
            try writeFmt(allocator, io, Io.File.stdout(), "Indexed {} files...\r", .{count});
        }
    }

    try saveIndex(io, &idx, output_path);

    try writeFmt(allocator, io, Io.File.stdout(), "\nIndexed {} files, saved to {s}\n", .{ count, output_path });
}

fn runSearch(allocator: Allocator, io: Io, args: []const []const u8) !void {
    var query_buf: std.ArrayList(u8) = .empty;
    defer query_buf.deinit(allocator);
    var index_path: []const u8 = "bm25f.index";

    var i: usize = 0;
    while (i < args.len) {
        if (std.mem.eql(u8, args[i], "--index") or std.mem.eql(u8, args[i], "-i")) {
            if (i + 1 >= args.len) {
                try writeStr(io, Io.File.stderr(), "Error: --index requires a path\n");
                return;
            }
            index_path = args[i + 1];
            i += 2;
        } else if (std.mem.startsWith(u8, args[i], "-")) {
            try writeStr(io, Io.File.stderr(), "Error: unknown option: ");
            try writeStr(io, Io.File.stderr(), args[i]);
            try writeStr(io, Io.File.stderr(), "\n");
            return;
        } else {
            if (query_buf.items.len != 0) {
                try query_buf.append(allocator, ' ');
            }
            try query_buf.appendSlice(allocator, args[i]);
            i += 1;
        }
    }

    if (query_buf.items.len == 0) {
        try writeStr(io, Io.File.stderr(), "Error: query required\n");
        return;
    }

    var loaded_idx = try loadIndex(allocator, io, index_path);
    defer loaded_idx.deinit();

    var results = try search.search(&loaded_idx, allocator, query_buf.items);
    defer results.deinit(allocator);

    if (results.items.len == 0) {
        try writeStr(io, Io.File.stdout(), "No results found.\n");
        return;
    }

    try writeFmt(allocator, io, Io.File.stdout(), "Found {} results:\n\n", .{results.items.len});

    for (results.items, 0..) |result, idx_num| {
        try writeFmt(allocator, io, Io.File.stdout(), "  {}. [{s}] score={:.4}\n", .{ idx_num + 1, result.path, result.score });
    }
}

/// Helper: write a string to a file using the Io streaming API.
fn writeStr(io: Io, f: Io.File, s: []const u8) !void {
    try Io.File.writeStreamingAll(f, io, s);
}

fn writeFmt(allocator: Allocator, io: Io, f: Io.File, comptime fmt: []const u8, args: anytype) !void {
    const s = try std.fmt.allocPrint(allocator, fmt, args);
    defer allocator.free(s);
    try writeStr(io, f, s);
}

/// Helper: read entire file into an ArrayList.
fn readAllFile(
    allocator: Allocator,
    io: Io,
    f: Io.File,
) !std.ArrayList(u8) {
    var content: std.ArrayList(u8) = .empty;
    errdefer content.deinit(allocator);
    var chunk = try allocator.alloc(u8, 65536);
    defer allocator.free(chunk);

    while (true) {
        var buf_list: [1][]u8 = .{chunk};
        const n = Io.File.readStreaming(f, io, &buf_list) catch |err| switch (err) {
            error.EndOfStream => break,
            else => |e| return e,
        };
        if (n == 0) break;
        try content.appendSlice(allocator, chunk[0..n]);
    }
    return content;
}

/// Save index to disk as binary.
fn saveIndex(io: Io, idx: *const index.Index, output_path: []const u8) !void {
    const cwd = Io.Dir.cwd();
    var f = try cwd.createFile(io, output_path, .{});
    defer f.close(io);

    try writeVarInt(f, io, idx.num_docs);
    try writeVarInt(f, io, idx.total_field_lengths.title);
    try writeVarInt(f, io, idx.total_field_lengths.headings);
    try writeVarInt(f, io, idx.total_field_lengths.body);

    for (idx.docs.items) |doc| {
        try writeVarInt(f, io, doc.path.len);
        try writeString(f, io, doc.path);
        try writeVarInt(f, io, doc.field_lengths.title);
        try writeVarInt(f, io, doc.field_lengths.headings);
        try writeVarInt(f, io, doc.field_lengths.body);
    }

    var iter = idx.inverted.iterator();
    var term_count: usize = 0;
    while (iter.next()) |_| term_count += 1;

    try writeVarInt(f, io, term_count);

    var iter2 = idx.inverted.iterator();
    while (iter2.next()) |entry| {
        const term = entry.key_ptr.*;
        const postings = entry.value_ptr.*;

        try writeVarInt(f, io, term.len);
        try writeString(f, io, term);
        try writeVarInt(f, io, postings.items.len);

        for (postings.items) |p| {
            try writeVarInt(f, io, p.doc_id);
            try writeVarInt(f, io, p.field_counts.title);
            try writeVarInt(f, io, p.field_counts.headings);
            try writeVarInt(f, io, p.field_counts.body);
        }
    }
}

/// Load index from disk.
fn loadIndex(allocator: Allocator, io: Io, index_file_path: []const u8) !index.Index {
    const cwd = Io.Dir.cwd();
    var f = try cwd.openFile(io, index_file_path, .{});
    defer f.close(io);

    var content = try readAllFile(allocator, io, f);
    defer content.deinit(allocator);

    var pos: usize = 0;
    var loaded_idx = index.Index.init(allocator);

    const num_docs = try readVarInt(content.items, &pos);
    const total_title = try readVarInt(content.items, &pos);
    const total_headings = try readVarInt(content.items, &pos);
    const total_body = try readVarInt(content.items, &pos);

    loaded_idx.num_docs = num_docs;
    loaded_idx.total_field_lengths = index.FieldCounts{
        .title = total_title,
        .headings = total_headings,
        .body = total_body,
    };

    for (0..num_docs) |_| {
        const doc_path_len = try readVarInt(content.items, &pos);
        const doc_path = content.items[pos .. pos + doc_path_len];
        pos += doc_path_len;

        const fl_title = try readVarInt(content.items, &pos);
        const fl_headings = try readVarInt(content.items, &pos);
        const fl_body = try readVarInt(content.items, &pos);

        try loaded_idx.docs.append(allocator, index.IndexedDoc{
            .path = try allocator.dupe(u8, doc_path),
            .field_lengths = index.FieldCounts{
                .title = fl_title,
                .headings = fl_headings,
                .body = fl_body,
            },
        });
    }

    const term_count = try readVarInt(content.items, &pos);
    for (0..term_count) |_| {
        const term_len = try readVarInt(content.items, &pos);
        const term = content.items[pos .. pos + term_len];
        pos += term_len;

        const posting_count = try readVarInt(content.items, &pos);

        var postings: std.ArrayList(index.Posting) = .empty;
        errdefer postings.deinit(allocator);

        for (0..posting_count) |_| {
            const doc_id = try readVarInt(content.items, &pos);
            const fc_title = try readVarInt(content.items, &pos);
            const fc_headings = try readVarInt(content.items, &pos);
            const fc_body = try readVarInt(content.items, &pos);

            try postings.append(allocator, index.Posting{
                .doc_id = doc_id,
                .field_counts = index.FieldCounts{
                    .title = fc_title,
                    .headings = fc_headings,
                    .body = fc_body,
                },
            });
        }

        const term_copy = try allocator.dupe(u8, term);
        try loaded_idx.inverted.put(term_copy, postings);
    }

    return loaded_idx;
}

fn writeVarInt(f: Io.File, io: Io, value: usize) !void {
    var v = value;
    while (v >= 0x80) {
        const byte: u8 = @intCast(v & 0x7F | 0x80);
        var buf: [1]u8 = .{byte};
        try Io.File.writeStreamingAll(f, io, &buf);
        v >>= 7;
    }
    const byte: u8 = @intCast(v);
    var buf: [1]u8 = .{byte};
    try Io.File.writeStreamingAll(f, io, &buf);
}

fn writeString(f: Io.File, io: Io, s: []const u8) !void {
    try Io.File.writeStreamingAll(f, io, s);
}

fn readVarInt(data: []const u8, pos: *usize) !usize {
    var result: usize = 0;
    var shift: u6 = 0;
    while (true) {
        if (pos.* >= data.len) return error.UnexpectedEOF;
        const byte = data[pos.*];
        pos.* += 1;
        result |= @as(usize, byte & 0x7F) << shift;
        if (byte < 0x80) break;
        shift += 7;
        if (shift >= 64) return error.VarIntOverflow;
    }
    return result;
}
