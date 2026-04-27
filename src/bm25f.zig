/// BM25F (field-aware BM25) scoring implementation.
const std = @import("std");
const index = @import("index.zig");
const Allocator = std.mem.Allocator;

/// A scored search result.
pub const ScoredResult = struct {
    doc_id: usize,
    path: []const u8,
    score: f64,
};

/// Score a single document for the given query terms.
pub fn scoreDocument(
    idx: *const index.Index,
    doc_id: usize,
    query_terms: *const std.StringHashMapUnmanaged(void),
    allocator: Allocator,
) f64 {
    _ = allocator;
    const doc = idx.docs.items[doc_id];
    const N = @as(f64, @floatFromInt(idx.num_docs));

    var total_score: f64 = 0.0;

    var iter = query_terms.iterator();
    while (iter.next()) |entry| {
        const term = entry.key_ptr.*;

        // IDF component
        const idf = computeIDF(idx, term);
        if (idf <= 0.0) continue;

        // Get posting for this term in this document
        const posting = getPostingForDoc(idx, term, doc_id);
        if (posting == null) continue;

        const p = posting.?;

        // Per-field BM25, weighted by field importance
        total_score += idx.config.title_weight *
            fieldBM25(p.field_counts.title, doc.field_lengths.title, idx.total_field_lengths.title, N, idx.config) *
            idf +
            idx.config.headings_weight *
            fieldBM25(p.field_counts.headings, doc.field_lengths.headings, idx.total_field_lengths.headings, N, idx.config) *
            idf +
            idx.config.body_weight *
            fieldBM25(p.field_counts.body, doc.field_lengths.body, idx.total_field_lengths.body, N, idx.config) *
            idf;
    }

    return total_score;
}

fn computeIDF(idx: *const index.Index, term: []const u8) f64 {
    const postings = idx.inverted.get(term);
    if (postings == null) return 0.0;

    const df = @as(f64, @floatFromInt(postings.?.items.len));
    const N = @as(f64, @floatFromInt(idx.num_docs));
    return std.math.log(f64, std.math.e, (N - df + 0.5) / (df + 0.5) + 1.0);
}

fn getPostingForDoc(
    idx: *const index.Index,
    term: []const u8,
    doc_id: usize,
) ?index.Posting {
    const postings = idx.inverted.get(term);
    if (postings == null) return null;

    for (postings.?.items) |p| {
        if (p.doc_id == doc_id) return p;
    }
    return null;
}

/// Compute BM25 score for a single field.
fn fieldBM25(
    tf: usize,
    field_len: usize,
    total_field_len: usize,
    N: f64,
    config: index.Config,
) f64 {
    if (tf == 0 or N == 0.0) return 0.0;

    const tf_f = @as(f64, @floatFromInt(tf));
    const field_len_f = @as(f64, @floatFromInt(field_len));
    const avg_len_f = @as(f64, @floatFromInt(total_field_len)) / N;

    const num = tf_f * (config.k1 + 1.0);
    const denom = tf_f + config.k1 * (1.0 - config.b + config.b * field_len_f / (avg_len_f + 1e-10));
    return num / (denom + 1e-10);
}

test "search ranks title matches strongly" {
    var idx = index.Index.init(std.testing.allocator);
    defer idx.deinit();

    try idx.addDocument("zig.md", "# Zig\n\nA systems programming language.");
    try idx.addDocument("rust.md", "# Rust\n\nZig appears only in this body.");

    var terms = std.StringHashMapUnmanaged(void){};
    defer terms.deinit(std.testing.allocator);
    try terms.put(std.testing.allocator, "zig", {});

    const title_score = scoreDocument(&idx, 0, &terms, std.testing.allocator);
    const body_score = scoreDocument(&idx, 1, &terms, std.testing.allocator);
    try std.testing.expect(title_score > body_score);
}
