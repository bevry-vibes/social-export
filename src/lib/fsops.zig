// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const zipread = @import("zipread.zig");

pub const Kind = enum { missing, file, dir, other };

pub const FileEntry = struct {
    rel: []const u8,
    abs: []const u8,
    size: u64,
};

pub const HashInfo = struct {
    hex: []const u8,
    bytes: u64,
    file_count: u64,
};

pub fn kindOf(io: std.Io, path: []const u8) Kind {
    const st = std.Io.Dir.cwd().statFile(io, path, .{}) catch return .missing;
    return switch (st.kind) {
        .file => .file,
        .directory => .dir,
        else => .other,
    };
}

pub fn exists(io: std.Io, path: []const u8) bool {
    return kindOf(io, path) != .missing;
}

pub fn ensureDir(io: std.Io, path: []const u8) !void {
    if (path.len == 0) return;
    if (kindOf(io, path) == .dir) return;
    try std.Io.Dir.cwd().createDirPath(io, path);
}

pub fn ensureParent(io: std.Io, path: []const u8) !void {
    if (std.fs.path.dirname(path)) |dir| try ensureDir(io, dir);
}

pub fn readFile(a: std.mem.Allocator, io: std.Io, path: []const u8, max_bytes: usize) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, a, @fromBackingInt(@intCast(@as(u64, max_bytes))));
}

pub fn writeFile(io: std.Io, path: []const u8, data: []const u8) !void {
    try ensureParent(io, path);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = data });
}

pub fn resolveReal(a: std.mem.Allocator, io: std.Io, path: []const u8) ![]const u8 {
    const abs = try absPath(a, path);
    if (std.Io.Dir.cwd().realPathFileAlloc(io, abs, a)) |real| {
        return real;
    } else |_| {
        return abs;
    }
}

pub fn absPath(a: std.mem.Allocator, path: []const u8) ![]const u8 {
    return std.fs.path.resolve(a, &.{path});
}

/// Recursively collect files below `root`. Junk macOS metadata is skipped when `skip_junk` is set.
pub fn listFiles(a: std.mem.Allocator, io: std.Io, root: []const u8, skip_junk: bool) ![]FileEntry {
    var out: std.ArrayList(FileEntry) = .empty;
    var pending: std.ArrayList(struct { abs: []const u8, rel: []const u8 }) = .empty;
    try pending.append(a, .{ .abs = try a.dupe(u8, root), .rel = "" });
    while (pending.items.len > 0) {
        const item = pending.pop().?;
        var dir = std.Io.Dir.cwd().openDir(io, item.abs, .{ .iterate = true }) catch continue;
        defer dir.close(io);
        var it = dir.iterate();
        while (it.next(io) catch null) |entry| {
            if (skip_junk and (std.mem.eql(u8, entry.name, ".DS_Store") or std.mem.eql(u8, entry.name, ".localized") or std.mem.eql(u8, entry.name, "__MACOSX"))) continue;
            const child_abs = try std.fs.path.join(a, &.{ item.abs, entry.name });
            const child_rel = if (item.rel.len == 0)
                try a.dupe(u8, entry.name)
            else
                try std.fs.path.join(a, &.{ item.rel, entry.name });
            switch (entry.kind) {
                .directory => try pending.append(a, .{ .abs = child_abs, .rel = child_rel }),
                .file => {
                    const st = std.Io.Dir.cwd().statFile(io, child_abs, .{}) catch continue;
                    try out.append(a, .{ .rel = child_rel, .abs = child_abs, .size = st.size });
                },
                else => {},
            }
        }
    }
    return out.toOwnedSlice(a);
}

pub fn sha256BytesHex(bytes: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

pub fn sha256File(a: std.mem.Allocator, io: std.Io, path: []const u8) !HashInfo {
    var file = try std.Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    const st = try file.stat(io);
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    var buf: [1024 * 1024]u8 = undefined;
    var offset: u64 = 0;
    while (true) {
        const n = try file.readPositionalAll(io, &buf, offset);
        if (n == 0) break;
        hasher.update(buf[0..n]);
        offset += n;
        if (n < buf.len) break;
    }
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    return .{ .hex = try a.dupe(u8, &std.fmt.bytesToHex(digest, .lower)), .bytes = st.size, .file_count = 1 };
}

fn sortEntries(entries: []FileEntry) void {
    std.mem.sort(FileEntry, entries, {}, struct {
        fn lessThan(_: void, x: FileEntry, y: FileEntry) bool {
            return std.mem.lessThan(u8, x.rel, y.rel);
        }
    }.lessThan);
}

/// SHA-256 over sorted relative path, size, and per-file SHA-256 for a directory tree.
pub fn treeHash(a: std.mem.Allocator, io: std.Io, root: []const u8) !HashInfo {
    const entries = try listFiles(a, io, root, true);
    sortEntries(entries);
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    var total: u64 = 0;
    for (entries) |e| {
        const h = try sha256File(a, io, e.abs);
        hasher.update(e.rel);
        hasher.update(&.{0});
        var numbuf: [32]u8 = undefined;
        const num = try std.fmt.bufPrint(&numbuf, "{d}", .{e.size});
        hasher.update(num);
        hasher.update(&.{0});
        hasher.update(h.hex);
        hasher.update("\n");
        total += e.size;
    }
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    return .{ .hex = try a.dupe(u8, &std.fmt.bytesToHex(digest, .lower)), .bytes = total, .file_count = entries.len };
}

pub fn unitHash(a: std.mem.Allocator, io: std.Io, path: []const u8, is_dir: bool) !HashInfo {
    if (is_dir) return treeHash(a, io, path);
    return sha256File(a, io, path);
}

fn sortOwnedMembers(items: []zipread.OwnedMember) void {
    std.mem.sort(zipread.OwnedMember, items, {}, struct {
        fn lessThan(_: void, x: zipread.OwnedMember, y: zipread.OwnedMember) bool {
            return std.mem.lessThan(u8, x.name, y.name);
        }
    }.lessThan);
}

/// Content fingerprint for small units: identical extracted content in a zip and a directory produces the same value.
pub fn contentFingerprint(a: std.mem.Allocator, io: std.Io, path: []const u8, is_dir: bool, info: HashInfo) !?[]const u8 {
    if (is_dir) {
        if (info.bytes > 64 * 1024 * 1024) return null;
        const entries = try listFiles(a, io, path, true);
        sortEntries(entries);
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        for (entries) |e| {
            const h = try sha256File(a, io, e.abs);
            hasher.update(e.rel);
            hasher.update(&.{0});
            hasher.update(h.hex);
            hasher.update("\n");
        }
        var digest: [32]u8 = undefined;
        hasher.final(&digest);
        return try a.dupe(u8, &std.fmt.bytesToHex(digest, .lower));
    }
    if (!std.mem.endsWith(u8, path, ".zip") or info.bytes > 16 * 1024 * 1024) return null;
    const Ctx = struct { unused: bool = true };
    const pred = struct {
        fn f(_: Ctx, name: []const u8, _: u64) bool {
            if (std.mem.startsWith(u8, name, "__MACOSX/")) return false;
            const base = std.fs.path.basename(name);
            return !std.mem.eql(u8, base, ".DS_Store");
        }
    }.f;
    var members: std.ArrayList(zipread.OwnedMember) = .empty;
    zipread.readMatching(a, io, path, Ctx, .{}, pred, 64 * 1024 * 1024, &members) catch return null;
    sortOwnedMembers(members.items);
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    for (members.items) |m| {
        const hex = sha256BytesHex(m.data);
        hasher.update(m.name);
        hasher.update(&.{0});
        hasher.update(&hex);
        hasher.update("\n");
    }
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    return try a.dupe(u8, &std.fmt.bytesToHex(digest, .lower));
}

fn copyFileFast(a: std.mem.Allocator, io: std.Io, src: []const u8, dst: []const u8) !void {
    try ensureParent(io, dst);
    var s = try std.Io.Dir.cwd().openFile(io, src, .{});
    defer s.close(io);
    var d = std.Io.Dir.cwd().createFile(io, dst, .{ .truncate = true, .exclusive = true }) catch |err| return err;
    defer d.close(io);
    const buf = try a.alloc(u8, 4 * 1024 * 1024);
    defer a.free(buf);
    var off: u64 = 0;
    while (true) {
        const n = try s.readPositionalAll(io, buf, off);
        if (n == 0) break;
        try d.writeStreamingAll(io, buf[0..n]);
        off += n;
        if (n < buf.len) break;
    }
}

fn copyTree(a: std.mem.Allocator, io: std.Io, src: []const u8, dst: []const u8) !void {
    try ensureDir(io, dst);
    const entries = try listFiles(a, io, src, false);
    for (entries) |e| {
        const target = try std.fs.path.join(a, &.{ dst, e.rel });
        try ensureParent(io, target);
        try copyFileFast(a, io, e.abs, target);
    }
}

pub fn deletePath(a: std.mem.Allocator, io: std.Io, path: []const u8) !void {
    _ = a;
    switch (kindOf(io, path)) {
        .missing => return,
        .dir => try std.Io.Dir.cwd().deleteTree(io, path),
        else => try std.Io.Dir.cwd().deleteFile(io, path),
    }
}

/// Move a file or directory. Same-volume moves use an atomic rename and return true. Cross-volume moves copy to the destination and return false; the caller verifies the copy before removing the source.
pub fn relocate(a: std.mem.Allocator, io: std.Io, src_raw: []const u8, dst_raw: []const u8) !bool {
    const src = try absPath(a, src_raw);
    const dst = try absPath(a, dst_raw);
    if (kindOf(io, src) == .missing) return error.FileNotFound;
    if (kindOf(io, dst) != .missing) return error.PathAlreadyExists;
    try ensureParent(io, dst);
    std.Io.Dir.renameAbsolute(src, dst, io) catch |err| switch (err) {
        error.FileNotFound => return err,
        else => {
            const kind = kindOf(io, src);
            if (kind == .dir) {
                try copyTree(a, io, src, dst);
            } else if (kind == .file) {
                copyFileFast(a, io, src, dst) catch |cerr| {
                    deletePath(a, io, dst) catch {};
                    return cerr;
                };
            } else return error.UnsupportedFileKind;
            return false;
        },
    };
    return true;
}

/// Move a small path in tests and simple callers by relocating then removing the source only after a byte-size check.
pub fn movePath(a: std.mem.Allocator, io: std.Io, src_raw: []const u8, dst_raw: []const u8) !void {
    const renamed = try relocate(a, io, src_raw, dst_raw);
    if (!renamed) {
        const src_kind = kindOf(io, src_raw);
        if (src_kind == .dir) {
            const h1 = try treeHash(a, io, src_raw);
            const h2 = try treeHash(a, io, dst_raw);
            if (!std.mem.eql(u8, h1.hex, h2.hex)) return error.VerificationFailed;
        } else {
            const h1 = try sha256File(a, io, src_raw);
            const h2 = try sha256File(a, io, dst_raw);
            if (!std.mem.eql(u8, h1.hex, h2.hex)) return error.VerificationFailed;
        }
        try deletePath(a, io, src_raw);
    }
}

test "sha256 and move round trip" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    const tmp = "/tmp/social-export-fsops-test";
    std.Io.Dir.cwd().deleteTree(io, tmp) catch {};
    try ensureDir(io, tmp);
    const src = try a.dupe(u8, tmp ++ "/a.txt");
    try writeFile(io, src, "hello");
    const h = try sha256File(a, io, src);
    try std.testing.expectEqual(@as(u64, 5), h.bytes);
    try std.testing.expectEqualStrings("2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824", h.hex);
    const dst = try a.dupe(u8, tmp ++ "/sub/b.txt");
    try movePath(a, io, src, dst);
    try std.testing.expect(!exists(io, src));
    try std.testing.expect(exists(io, dst));
    const h2 = try sha256File(a, io, dst);
    try std.testing.expectEqualStrings(h.hex, h2.hex);
    try deletePath(a, io, tmp);
}
