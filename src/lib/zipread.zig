// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");

pub const Member = struct {
    name: []const u8,
    size: u64,
    is_dir: bool,
};

pub const OwnedMember = struct {
    name: []const u8,
    data: []const u8,
};

/// List every member of a zip file without extracting its data.
fn extractRelaxed(entry: anytype, stream: *std.Io.File.Reader, w: *std.Io.Writer) !void {
    switch (entry.compression_method) {
        .store, .deflate => {},
        else => return error.UnsupportedCompressionMethod,
    }
    try stream.seekTo(entry.file_offset);
    var local_header: [30]u8 = undefined;
    try stream.interface.readSliceAll(&local_header);
    const fnlen = std.mem.readInt(u16, local_header[26..28], .little);
    const extralen = std.mem.readInt(u16, local_header[28..30], .little);
    const data_offset: u64 = entry.file_offset + 30 + @as(u64, fnlen) + @as(u64, extralen);
    try stream.seekTo(data_offset);
    switch (entry.compression_method) {
        .store => stream.interface.streamExact64(w, entry.uncompressed_size) catch return error.ZipReadFailed,
        .deflate => {
            var flate_buffer: [std.compress.flate.max_window_len]u8 = undefined;
            var decompress = std.compress.flate.Decompress.init(&stream.interface, .raw, &flate_buffer);
            decompress.reader.streamExact64(w, entry.uncompressed_size) catch return error.ZipReadFailed;
        },
        else => return error.UnsupportedCompressionMethod,
    }
}

pub fn list(a: std.mem.Allocator, io: std.Io, zip_path: []const u8, max_entries: usize) ![]Member {
    var file = try std.Io.Dir.cwd().openFile(io, zip_path, .{});
    defer file.close(io);
    var read_buf: [64 * 1024]u8 = undefined;
    var reader = file.reader(io, &read_buf);
    var iterator = try std.zip.Iterator.init(&reader);
    var out: std.ArrayList(Member) = .empty;
    var filename_buf: [std.fs.max_path_bytes]u8 = undefined;
    while (out.items.len < max_entries) {
        const entry = (iterator.next() catch break) orelse break;
        const name = entry.getFilename(&reader, &filename_buf, .{ .allow_backslashes = true }) catch continue;
        try out.append(a, .{
            .name = try a.dupe(u8, name),
            .size = entry.uncompressed_size,
            .is_dir = std.mem.endsWith(u8, name, "/"),
        });
    }
    return out.toOwnedSlice(a);
}

pub fn hasMember(members: []const Member, suffix: []const u8) bool {
    for (members) |m| {
        if (std.mem.endsWith(u8, m.name, suffix)) return true;
    }
    return false;
}

/// Extract matching members up to `max_member_size` bytes each. The predicate receives the member name and size.
pub fn readMatching(
    a: std.mem.Allocator,
    io: std.Io,
    zip_path: []const u8,
    comptime T: type,
    ctx: T,
    comptime pred: fn (T, []const u8, u64) bool,
    max_member_size: u64,
    out: *std.ArrayList(OwnedMember),
) !void {
    var file = try std.Io.Dir.cwd().openFile(io, zip_path, .{});
    defer file.close(io);
    var read_buf: [64 * 1024]u8 = undefined;
    var reader = file.reader(io, &read_buf);
    var iterator = try std.zip.Iterator.init(&reader);
    var filename_buf: [std.fs.max_path_bytes]u8 = undefined;
    while (iterator.next() catch null) |entry| {
        const name = entry.getFilename(&reader, &filename_buf, .{ .allow_backslashes = true }) catch continue;
        if (std.mem.endsWith(u8, name, "/")) continue;
        if (!pred(ctx, name, entry.uncompressed_size)) continue;
        if (entry.uncompressed_size > max_member_size) continue;
        var allocating = std.Io.Writer.Allocating.init(a);
        defer allocating.deinit();
        extractRelaxed(entry, &reader, &allocating.writer) catch continue;
        const bytes = allocating.toOwnedSlice() catch continue;
        try out.append(a, .{ .name = try a.dupe(u8, name), .data = bytes });
    }
}

pub fn readAllMember(a: std.mem.Allocator, io: std.Io, zip_path: []const u8, max_size: u64) ![]OwnedMember {
    const Ctx = struct { unused: bool = true };
    const pred = struct {
        fn f(_: Ctx, _: []const u8, _: u64) bool {
            return true;
        }
    }.f;
    var out: std.ArrayList(OwnedMember) = .empty;
    try readMatching(a, io, zip_path, Ctx, .{}, pred, max_size, &out);
    return out.toOwnedSlice(a);
}
