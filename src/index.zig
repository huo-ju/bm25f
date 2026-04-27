/// Inverted index with field-aware term counts for BM25F.
const std = @import("std");
const tokenizer = @import("tokenizer.zig");
const parser = @import("parser.zig");
const Allocator = std.mem.Allocator;

pub const FieldName = enum {
    title,
    headings,
    body,
};

/// Per-field term counts.
pub const FieldCounts = struct {
    title: usize = 0,
    headings: usize = 0,
    body: usize = 0,

    pub fn total(self: FieldCounts) usize {
        return self.title + self.headings + self.body;
    }
};

/// A posting: doc id + per-field term counts.
pub const Posting = struct {
    doc_id: usize,
    field_counts: FieldCounts,
};

/// A document stored in the index.
pub const IndexedDoc = struct {
    path: []u8,
    field_lengths: FieldCounts,
};

/// BM25F scoring parameters.
pub const Config = struct {
    k1: f64 = 1.5,
    b: f64 = 0.75,
    title_weight: f64 = 2.0,
    headings_weight: f64 = 1.5,
    body_weight: f64 = 1.0,
};

/// The full inverted index.
pub const Index = struct {
    allocator: Allocator,
    docs: std.ArrayList(IndexedDoc),
    /// term -> list of postings
    inverted: std.StringHashMap(std.ArrayList(Posting)),
    num_docs: usize = 0,
    total_field_lengths: FieldCounts = .{},
    config: Config = .{},

    pub fn init(allocator: Allocator) Index {
        return Index{
            .allocator = allocator,
            .docs = .empty,
            .inverted = std.StringHashMap(std.ArrayList(Posting)).init(allocator),
            .config = .{},
        };
    }

    pub fn deinit(self: *Index) void {
        for (self.docs.items) |doc| {
            self.allocator.free(doc.path);
        }
        self.docs.deinit(self.allocator);

        var iter = self.inverted.iterator();
        while (iter.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            entry.value_ptr.deinit(self.allocator);
        }
        self.inverted.deinit();
    }

    /// Index a single markdown document.
    pub fn addDocument(self: *Index, path: []const u8, content: []const u8) !void {
        var doc = try parser.parseMarkdown(self.allocator, path, content);
        errdefer doc.deinit(self.allocator);

        const doc_id = self.docs.items.len;

        // Tokenize each field
        var title_tokens = try tokenizer.tokenize(self.allocator, doc.title);
        defer {
            for (title_tokens.items) |t| self.allocator.free(t);
            title_tokens.deinit(self.allocator);
        }

        var heading_tokens = try tokenizer.tokenize(self.allocator, doc.headings);
        defer {
            for (heading_tokens.items) |t| self.allocator.free(t);
            heading_tokens.deinit(self.allocator);
        }

        var body_tokens = try tokenizer.tokenize(self.allocator, doc.body);
        defer {
            for (body_tokens.items) |t| self.allocator.free(t);
            body_tokens.deinit(self.allocator);
        }

        // Build per-doc term -> posting map
        var term_postings = std.StringHashMapUnmanaged(Posting){};
        errdefer term_postings.deinit(self.allocator);

        try self.indexTokens(&term_postings, doc_id, title_tokens.items, .title);
        try self.indexTokens(&term_postings, doc_id, heading_tokens.items, .headings);
        try self.indexTokens(&term_postings, doc_id, body_tokens.items, .body);

        // Compute field lengths
        var field_lengths = FieldCounts{};
        var titer = term_postings.iterator();
        while (titer.next()) |entry| {
            field_lengths.title += entry.value_ptr.field_counts.title;
            field_lengths.headings += entry.value_ptr.field_counts.headings;
            field_lengths.body += entry.value_ptr.field_counts.body;
        }

        // Add doc to list
        try self.docs.append(self.allocator, IndexedDoc{
            .path = try self.allocator.dupe(u8, doc.path),
            .field_lengths = field_lengths,
        });

        // Merge into global inverted index
        var merge_iter = term_postings.iterator();
        while (merge_iter.next()) |entry| {
            const term = entry.key_ptr.*;
            const posting = entry.value_ptr.*;

            if (self.inverted.getPtr(term)) |existing| {
                try existing.append(self.allocator, posting);
            } else {
                const term_copy = try self.allocator.dupe(u8, term);
                errdefer self.allocator.free(term_copy);

                var new_list: std.ArrayList(Posting) = .empty;
                errdefer new_list.deinit(self.allocator);

                try new_list.append(self.allocator, posting);
                try self.inverted.put(term_copy, new_list);
            }
        }

        // Update global stats
        self.num_docs += 1;
        self.total_field_lengths.title += field_lengths.title;
        self.total_field_lengths.headings += field_lengths.headings;
        self.total_field_lengths.body += field_lengths.body;

        term_postings.deinit(self.allocator);
        doc.deinit(self.allocator);
    }

    fn indexTokens(
        self: *Index,
        map: *std.StringHashMapUnmanaged(Posting),
        doc_id: usize,
        tokens: []const []u8,
        field: FieldName,
    ) !void {
        for (tokens) |token| {
            if (map.get(token)) |existing| {
                var updated = existing;
                switch (field) {
                    .title => updated.field_counts.title += 1,
                    .headings => updated.field_counts.headings += 1,
                    .body => updated.field_counts.body += 1,
                }
                try map.put(self.allocator, token, updated);
            } else {
                var posting = Posting{
                    .doc_id = doc_id,
                    .field_counts = FieldCounts{},
                };
                switch (field) {
                    .title => posting.field_counts.title = 1,
                    .headings => posting.field_counts.headings = 1,
                    .body => posting.field_counts.body = 1,
                }
                try map.put(self.allocator, token, posting);
            }
        }
    }
};

test "index stores owned term keys after token buffers are freed" {
    var idx = Index.init(std.testing.allocator);
    defer idx.deinit();

    try idx.addDocument("doc.md", "# Zig Search\n\nZig builds fast search indexes.");

    try std.testing.expect(idx.inverted.contains("zig"));
    try std.testing.expect(idx.inverted.contains("search"));
    try std.testing.expectEqual(@as(usize, 1), idx.num_docs);
}
