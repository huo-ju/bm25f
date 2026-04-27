/// Tokenizer: converts text into lowercase tokens, stripping punctuation
/// and filtering common English stop words.
const std = @import("std");
const Allocator = std.mem.Allocator;

const stop_words = &[_][]const u8{
    "a", "an", "the", "and", "or", "but", "not", "nor", "so", "yet",
    "is", "are", "was", "were", "be", "been", "being", "am",
    "have", "has", "had", "do", "does", "did", "will", "would",
    "could", "should", "may", "might", "shall", "can", "need",
    "dare", "ought", "used",
    "to", "of", "in", "for", "on", "with", "at", "by", "from",
    "as", "into", "through", "during", "before", "after", "above",
    "below", "between", "out", "off", "over", "under",
    "again", "further", "then", "once", "here", "there", "when",
    "where", "why", "how", "all", "each", "every", "both", "few",
    "more", "most", "other", "some", "such", "no", "only", "own",
    "same", "than", "too", "very", "just",
    "about", "up", "that", "this", "these", "those", "it", "its",
    "i", "me", "my", "we", "our", "you", "your", "he", "him",
    "his", "she", "her", "hers", "they", "them", "their", "what",
    "which", "who", "whom",
};

fn isStopWord(word: []const u8) bool {
    for (stop_words) |sw| {
        if (std.ascii.eqlIgnoreCase(sw, word)) return true;
    }
    return false;
}

/// Extract tokens from text. Caller owns all allocated memory.
pub fn tokenize(allocator: Allocator, text: []const u8) !std.ArrayList([]u8) {
    var tokens: std.ArrayList([]u8) = .empty;
    errdefer {
        for (tokens.items) |t| allocator.free(t);
        tokens.deinit(allocator);
    }

    var iter = std.mem.splitAny(u8, text, " \t\n\r,.!?;:()[]{}\"'-");
    while (iter.next()) |raw| {
        if (raw.len == 0) continue;

        var has_alpha = false;
        for (raw) |c| {
            if (std.ascii.isAlphabetic(c)) {
                has_alpha = true;
                break;
            }
        }
        if (!has_alpha) continue;

        const lower = try allocator.alloc(u8, raw.len);
        for (raw, 0..) |c, i| {
            lower[i] = std.ascii.toLower(c);
        }

        if (lower.len < 2) {
            allocator.free(lower);
            continue;
        }
        if (isStopWord(lower)) {
            allocator.free(lower);
            continue;
        }

        try tokens.append(allocator, lower);
    }
    return tokens;
}

test "tokenize lowercases punctuation and stop words" {
    var tokens = try tokenize(std.testing.allocator, "The Quick, brown foxes!");
    defer {
        for (tokens.items) |t| std.testing.allocator.free(t);
        tokens.deinit(std.testing.allocator);
    }

    try std.testing.expectEqual(@as(usize, 3), tokens.items.len);
    try std.testing.expectEqualStrings("quick", tokens.items[0]);
    try std.testing.expectEqualStrings("brown", tokens.items[1]);
    try std.testing.expectEqualStrings("foxes", tokens.items[2]);
}
