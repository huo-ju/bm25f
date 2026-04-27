/// Search engine: query parsing, scoring, and ranking.
const std = @import("std");
const tokenizer = @import("tokenizer.zig");
const index = @import("index.zig");
const bm25f = @import("bm25f.zig");
const Allocator = std.mem.Allocator;

/// Search for query terms and return scored results sorted by relevance.
pub fn search(
    idx: *const index.Index,
    allocator: Allocator,
    query: []const u8,
) !std.ArrayList(bm25f.ScoredResult) {
    var query_tokens = try tokenizer.tokenize(allocator, query);
    defer {
        for (query_tokens.items) |t| allocator.free(t);
        query_tokens.deinit(allocator);
    }

    if (query_tokens.items.len == 0) {
        return std.ArrayList(bm25f.ScoredResult).empty;
    }

    // Collect unique query terms
    var unique_terms = std.StringHashMapUnmanaged(void){};
    defer unique_terms.deinit(allocator);

    for (query_tokens.items) |token| {
        try unique_terms.put(allocator, token, {});
    }

    // Gather candidate document IDs (union of postings for all query terms)
    var doc_set = std.AutoHashMapUnmanaged(usize, void){};
    defer doc_set.deinit(allocator);

    var iter = unique_terms.iterator();
    while (iter.next()) |entry| {
        const term = entry.key_ptr.*;
        if (idx.inverted.get(term)) |postings| {
            for (postings.items) |p| {
                try doc_set.put(allocator, p.doc_id, {});
            }
        }
    }

    // Score each candidate document
    var results = std.ArrayList(bm25f.ScoredResult).empty;
    errdefer results.deinit(allocator);

    var doc_iter = doc_set.iterator();
    while (doc_iter.next()) |entry| {
        const doc_id = entry.key_ptr.*;
        const score = bm25f.scoreDocument(idx, doc_id, &unique_terms, allocator);

        if (score > 0.0) {
            try results.append(allocator, bm25f.ScoredResult{
                .doc_id = doc_id,
                .path = idx.docs.items[doc_id].path,
                .score = score,
            });
        }
    }

    // Sort by score descending
    std.mem.sort(bm25f.ScoredResult, results.items, {}, struct {
        pub fn lessThan(_: void, a: bm25f.ScoredResult, b: bm25f.ScoredResult) bool {
            return a.score > b.score;
        }
    }.lessThan);

    return results;
}

test "search returns matching documents sorted by score" {
    var idx = index.Index.init(std.testing.allocator);
    defer idx.deinit();

    try idx.addDocument("react.md", "# React Hooks\n\nComponents use hooks for state.");
    try idx.addDocument("rust.md", "# Rust\n\nOwnership and borrowing.");

    var results = try search(&idx, std.testing.allocator, "react hooks");
    defer results.deinit(std.testing.allocator);

    try std.testing.expect(results.items.len >= 1);
    try std.testing.expectEqualStrings("react.md", results.items[0].path);
}
