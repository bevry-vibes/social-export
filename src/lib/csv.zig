// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");

pub const Row = []const []const u8;

fn appendCell(a: std.mem.Allocator, row: *std.ArrayList([]const u8), buf: *std.ArrayList(u8)) !void {
    try row.append(a, try buf.toOwnedSlice(a));
}

/// Parse RFC 4180-style CSV into rows of cells. Handles UTF-8 BOM, CRLF, quoted commas, doubled quotes, and quoted newlines.
pub fn parse(a: std.mem.Allocator, input: []const u8) ![]Row {
    var text = input;
    if (text.len >= 3 and text[0] == 0xef and text[1] == 0xbb and text[2] == 0xbf) text = text[3..];
    var rows: std.ArrayList(Row) = .empty;
    var row: std.ArrayList([]const u8) = .empty;
    var field_buf: std.ArrayList(u8) = .empty;
    var in_quotes = false;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if (in_quotes) {
            if (c == '"') {
                if (i + 1 < text.len and text[i + 1] == '"') {
                    try field_buf.append(a, '"');
                    i += 1;
                } else {
                    in_quotes = false;
                }
            } else {
                try field_buf.append(a, c);
            }
            continue;
        }
        switch (c) {
            '"' => in_quotes = true,
            ',' => try appendCell(a, &row, &field_buf),
            '\r' => {
                if (i + 1 < text.len and text[i + 1] == '\n') i += 1;
                try appendCell(a, &row, &field_buf);
                try rows.append(a, try row.toOwnedSlice(a));
            },
            '\n' => {
                try appendCell(a, &row, &field_buf);
                try rows.append(a, try row.toOwnedSlice(a));
            },
            else => try field_buf.append(a, c),
        }
    }
    if (field_buf.items.len > 0 or row.items.len > 0) {
        try appendCell(a, &row, &field_buf);
        try rows.append(a, try row.toOwnedSlice(a));
    }
    return rows.toOwnedSlice(a);
}

/// Find a column index by case-insensitive header name aliases. Returns null when no alias is present.
pub fn column(headers: Row, aliases: []const []const u8) ?usize {
    for (headers, 0..) |h, idx| {
        const trimmed = std.mem.trim(u8, h, " \t\r\n");
        for (aliases) |alias| {
            if (std.ascii.eqlIgnoreCase(trimmed, alias)) return idx;
        }
    }
    return null;
}

pub fn cell(row: Row, idx: ?usize) []const u8 {
    const i = idx orelse return "";
    if (i >= row.len) return "";
    return std.mem.trim(u8, row[i], " \t\r\n");
}

test "csv parses quotes and newlines" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = try parse(a, "\xef\xbb\xbfName,Note\r\nAlice,\"hello, \"\"world\"\"\"\r\nBob,\"line1\nline2\"\r\n");
    try std.testing.expectEqual(@as(usize, 3), rows.len);
    try std.testing.expectEqualStrings("Name", rows[0][0]);
    try std.testing.expectEqualStrings("hello, \"world\"", rows[1][1]);
    try std.testing.expectEqualStrings("line1\nline2", rows[2][1]);
}
