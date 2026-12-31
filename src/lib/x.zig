// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const fsops = @import("fsops.zig");
const import_mod = @import("import.zig");

pub const max_snapshot_bytes: usize = 64 * 1024 * 1024;

fn writeOut(io: std.Io, text: []const u8) void {
    std.Io.File.stdout().writeStreamingAll(io, text) catch {};
}

fn writeFmt(io: std.Io, comptime fmt: []const u8, args: anytype) void {
    const a = std.heap.page_allocator;
    const text = std.fmt.allocPrint(a, fmt, args) catch return;
    defer a.free(text);
    writeOut(io, text);
}

fn jsonStr(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .string => |s| s,
        else => null,
    };
}

fn slug(a: std.mem.Allocator, value: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var pending_dash = false;
    for (value) |c| {
        if (std.ascii.isAlphanumeric(c)) {
            if (pending_dash and out.items.len > 0) try out.append(a, '-');
            pending_dash = false;
            try out.append(a, std.ascii.toLower(c));
        } else {
            pending_dash = true;
        }
    }
    if (out.items.len == 0) try out.appendSlice(a, "x");
    return out.toOwnedSlice(a);
}

fn snapshotItems(value: std.json.Value) ?[]const std.json.Value {
    if (value != .object) return null;
    const items = value.object.get("items") orelse return null;
    if (items != .array) return null;
    return items.array.items;
}

fn unitNameFor(a: std.mem.Allocator, obj: std.json.ObjectMap) !?[]const u8 {
    const kind = jsonStr(obj, "kind") orelse return null;
    if (std.mem.eql(u8, kind, "list")) {
        const name = jsonStr(obj, "name") orelse jsonStr(obj, "list") orelse return null;
        return try std.fmt.allocPrint(a, "list-{s}", .{try slug(a, name)});
    }
    if (std.mem.eql(u8, kind, "bookmarks")) {
        if (jsonStr(obj, "account")) |account| {
            if (account.len > 0) return try std.fmt.allocPrint(a, "bookmarks-{s}", .{try slug(a, account)});
        }
        if (jsonStr(obj, "name")) |name| {
            if (name.len > 0) return try std.fmt.allocPrint(a, "bookmarks-{s}", .{try slug(a, name)});
        }
        return "bookmarks";
    }
    return null;
}

/// Import X list and bookmark snapshot JSON files into <output>/archives/x/<unit>/snapshot.json.
/// The snapshot format is {"schema":"social-export/x/1","kind":"list|bookmarks","name":"...","account":"...","fetched_at":"...","items":[{"id":"...","handle":"...","href":"...","text":"..."}]}.
pub fn archiveFiles(a: std.mem.Allocator, io: std.Io, output_raw: []const u8, paths: []const []const u8, dry_run: bool, verbose: bool) !u8 {
    const output = try fsops.resolveReal(a, io, output_raw);
    var failures: u8 = 0;
    var units: std.ArrayList(import_mod.ManifestUnit) = .empty;
    const existing = try import_mod.loadManifest(a, io, output);
    for (existing) |u| try units.append(a, u);
    for (paths) |path| {
        const bytes = fsops.readFile(a, io, path, max_snapshot_bytes) catch |err| {
            if (verbose) writeFmt(io, "  FAILED x snapshot [{s}]: {s}\n", .{ path, @errorName(err) });
            failures += 1;
            continue;
        };
        const parsed = std.json.parseFromSlice(std.json.Value, a, bytes, .{}) catch {
            if (verbose) writeFmt(io, "  FAILED x snapshot [{s}]: invalid JSON\n", .{path});
            failures += 1;
            continue;
        };
        if (parsed.value != .object) {
            if (verbose) writeFmt(io, "  FAILED x snapshot [{s}]: expected a JSON object\n", .{path});
            failures += 1;
            continue;
        }
        const items = snapshotItems(parsed.value) orelse {
            if (verbose) writeFmt(io, "  FAILED x snapshot [{s}]: missing items array\n", .{path});
            failures += 1;
            continue;
        };
        const unit_name = (try unitNameFor(a, parsed.value.object)) orelse {
            if (verbose) writeFmt(io, "  FAILED x snapshot [{s}]: kind must be list or bookmarks, with a list name or bookmarks account\n", .{path});
            failures += 1;
            continue;
        };
        var valid_items: usize = 0;
        for (items) |item| {
            if (item != .object) continue;
            const id = jsonStr(item.object, "id") orelse continue;
            if (id.len == 0) continue;
            valid_items += 1;
        }
        if (valid_items == 0) {
            if (verbose) writeFmt(io, "  FAILED x snapshot [{s}]: no items with an id\n", .{path});
            failures += 1;
            continue;
        }
        const rel_dir = try std.fmt.allocPrint(a, "archives/x/{s}", .{unit_name});
        const abs_dir = try std.fs.path.join(a, &.{ output, rel_dir });
        if (dry_run) {
            if (verbose) writeFmt(io, "would archive x [{s}]: {d} items from {s}\n", .{ unit_name, valid_items, path });
            continue;
        }
        try fsops.deletePath(a, io, abs_dir);
        try fsops.ensureDir(io, abs_dir);
        try fsops.writeFile(io, try std.fs.path.join(a, &.{ abs_dir, "snapshot.json" }), bytes);
        const hash = try fsops.unitHash(a, io, abs_dir, true);
        const unit = import_mod.ManifestUnit{
            .platform = "x",
            .kind = "dir",
            .name = unit_name,
            .path = rel_dir,
            .sha256 = hash.hex,
            .content_fingerprint = null,
            .bytes = hash.bytes,
            .file_count = hash.file_count,
            .source_path = path,
        };
        var replaced = false;
        for (units.items) |*u| {
            if (std.mem.eql(u8, u.platform, "x") and std.mem.eql(u8, u.name, unit_name)) {
                u.* = unit;
                replaced = true;
                break;
            }
        }
        if (!replaced) try units.append(a, unit);
        if (verbose) writeFmt(io, "archived x [{s}]: {d} items, {d} bytes from {s}\n", .{ unit_name, valid_items, hash.bytes, path });
    }
    if (!dry_run) try import_mod.writeManifest(a, io, output, units.items);
    return if (failures == 0) 0 else 1;
}

test "slug normalizes list names" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("democratic-ai", try slug(a, "Democratic AI"));
    try std.testing.expectEqualStrings("x", try slug(a, "!!"));
}

test "archiveFiles stores list and bookmark snapshots" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    const tmp = "/tmp/social-export-x-test";
    std.Io.Dir.cwd().deleteTree(io, tmp) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp) catch {};
    try fsops.ensureDir(io, tmp);
    const list_path = try std.fs.path.join(a, &.{ tmp, "list.json" });
    const bookmarks_path = try std.fs.path.join(a, &.{ tmp, "bookmarks.json" });
    try fsops.writeFile(io, list_path,
        \\{"schema":"social-export/x/1","kind":"list","name":"democratic-ai","list_id":"2084302656580034676","fetched_at":"2026-12-31T00:00:00Z","items":[{"id":"1","handle":"lab","href":"/lab/status/1","text":"hello"}]}
    );
    try fsops.writeFile(io, bookmarks_path,
        \\{"schema":"social-export/x/1","kind":"bookmarks","account":"balupton","fetched_at":"2026-12-31T00:00:00Z","items":[{"id":"2","handle":"user","href":"/user/status/2","text":"saved"}]}
    );
    const out = try std.fs.path.join(a, &.{ tmp, "out" });
    try fsops.ensureDir(io, out);
    try std.testing.expectEqual(@as(u8, 0), try archiveFiles(a, io, out, &.{ list_path, bookmarks_path }, false, false));
    const units = try import_mod.loadManifest(a, io, out);
    try std.testing.expectEqual(@as(usize, 2), units.len);
    try std.testing.expect(std.mem.eql(u8, units[0].platform, "x"));
    try std.testing.expectEqualStrings("list-democratic-ai", units[0].name);
    try std.testing.expectEqualStrings("bookmarks-balupton", units[1].name);
}
