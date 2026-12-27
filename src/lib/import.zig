// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const detect = @import("detect.zig");
const fsops = @import("fsops.zig");
const zipread = @import("zipread.zig");

pub const Platform = detect.Platform;

pub const ManifestUnit = struct {
    platform: []const u8,
    kind: []const u8,
    name: []const u8,
    path: []const u8,
    sha256: []const u8,
    content_fingerprint: ?[]const u8 = null,
    bytes: u64,
    file_count: u64,
    source_path: []const u8,
};

pub const Manifest = struct {
    schema: []const u8 = "social-export/1",
    units: []const ManifestUnit = &.{},
};

pub const DuplicateEntry = struct {
    platform: []const u8,
    kind: []const u8,
    name: []const u8,
    path: []const u8,
    sha256: []const u8,
    content_fingerprint: ?[]const u8 = null,
    bytes: u64,
    file_count: u64,
    match: []const u8,
    duplicate_of: []const u8,
    canonical_path: []const u8,
    source_path: []const u8,
};

pub const Duplicates = struct {
    schema: []const u8 = "social-export/1",
    duplicates: []const DuplicateEntry = &.{},
};

pub const Context = struct {
    a: std.mem.Allocator,
    io: std.Io,
    output: []const u8,
    dry_run: bool,
    platform_filter: ?Platform,
};

fn jstr(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .string => |s| s,
        else => null,
    };
}

fn ju64(obj: std.json.ObjectMap, key: []const u8) u64 {
    const v = obj.get(key) orelse return 0;
    return switch (v) {
        .integer => |n| if (n < 0) 0 else @intCast(n),
        .float => |f| if (f < 0) 0 else @intFromFloat(f),
        else => 0,
    };
}

fn parseJsonFile(a: std.mem.Allocator, io: std.Io, path: []const u8) ?std.json.Value {
    const bytes = fsops.readFile(a, io, path, 64 * 1024 * 1024) catch return null;
    const parsed = std.json.parseFromSlice(std.json.Value, a, bytes, .{}) catch return null;
    return parsed.value;
}

pub fn loadManifest(a: std.mem.Allocator, io: std.Io, output: []const u8) ![]ManifestUnit {
    const path = try std.fs.path.join(a, &.{ output, "manifest.json" });
    const value = parseJsonFile(a, io, path) orelse return &.{};
    if (value != .object) return &.{};
    const units_value = value.object.get("units") orelse return &.{};
    if (units_value != .array) return &.{};
    var out: std.ArrayList(ManifestUnit) = .empty;
    for (units_value.array.items) |item| {
        if (item != .object) continue;
        const obj = item.object;
        try out.append(a, .{
            .platform = try a.dupe(u8, jstr(obj, "platform") orelse continue),
            .kind = try a.dupe(u8, jstr(obj, "kind") orelse "file"),
            .name = try a.dupe(u8, jstr(obj, "name") orelse ""),
            .path = try a.dupe(u8, jstr(obj, "path") orelse continue),
            .sha256 = try a.dupe(u8, jstr(obj, "sha256") orelse ""),
            .content_fingerprint = if (jstr(obj, "content_fingerprint")) |fp| try a.dupe(u8, fp) else null,
            .bytes = ju64(obj, "bytes"),
            .file_count = ju64(obj, "file_count"),
            .source_path = try a.dupe(u8, jstr(obj, "source_path") orelse ""),
        });
    }
    return out.toOwnedSlice(a);
}

pub fn loadDuplicates(a: std.mem.Allocator, io: std.Io, output: []const u8) ![]DuplicateEntry {
    const path = try std.fs.path.join(a, &.{ output, "duplicates.json" });
    const value = parseJsonFile(a, io, path) orelse return &.{};
    if (value != .object) return &.{};
    const list_value = value.object.get("duplicates") orelse return &.{};
    if (list_value != .array) return &.{};
    var out: std.ArrayList(DuplicateEntry) = .empty;
    for (list_value.array.items) |item| {
        if (item != .object) continue;
        const obj = item.object;
        try out.append(a, .{
            .platform = try a.dupe(u8, jstr(obj, "platform") orelse continue),
            .kind = try a.dupe(u8, jstr(obj, "kind") orelse "file"),
            .name = try a.dupe(u8, jstr(obj, "name") orelse ""),
            .path = try a.dupe(u8, jstr(obj, "path") orelse continue),
            .sha256 = try a.dupe(u8, jstr(obj, "sha256") orelse ""),
            .content_fingerprint = if (jstr(obj, "content_fingerprint")) |fp| try a.dupe(u8, fp) else null,
            .bytes = ju64(obj, "bytes"),
            .file_count = ju64(obj, "file_count"),
            .match = try a.dupe(u8, jstr(obj, "match") orelse "exact"),
            .duplicate_of = try a.dupe(u8, jstr(obj, "duplicate_of") orelse ""),
            .canonical_path = try a.dupe(u8, jstr(obj, "canonical_path") orelse ""),
            .source_path = try a.dupe(u8, jstr(obj, "source_path") orelse ""),
        });
    }
    return out.toOwnedSlice(a);
}

pub fn writeManifest(a: std.mem.Allocator, io: std.Io, output: []const u8, units: []const ManifestUnit) !void {
    const manifest = Manifest{ .units = units };
    const bytes = try std.json.Stringify.valueAlloc(a, manifest, .{ .whitespace = .indent_2 });
    const path = try std.fs.path.join(a, &.{ output, "manifest.json" });
    try fsops.writeFile(io, path, bytes);
}

pub fn writeDuplicates(a: std.mem.Allocator, io: std.Io, output: []const u8, duplicates: []const DuplicateEntry) !void {
    const doc = Duplicates{ .duplicates = duplicates };
    const bytes = try std.json.Stringify.valueAlloc(a, doc, .{ .whitespace = .indent_2 });
    const path = try std.fs.path.join(a, &.{ output, "duplicates.json" });
    try fsops.writeFile(io, path, bytes);
}

fn writeLine(io: std.Io, text: []const u8) void {
    std.Io.File.stdout().writeStreamingAll(io, text) catch {};
}

fn writeFmt(io: std.Io, comptime fmt: []const u8, args: anytype) void {
    const a = std.heap.page_allocator;
    const text = std.fmt.allocPrint(a, fmt, args) catch return;
    writeLine(io, text);
    a.free(text);
}

const Candidate = struct {
    path: []const u8,
    platform: Platform,
    is_dir: bool,
    name: []const u8,
    score: u32,
};

fn preferenceScore(path: []const u8) u32 {
    if (std.mem.indexOf(u8, path, "/Documents2/") != null) return 0;
    if (std.mem.indexOf(u8, path, "/Downloads/") != null) return 1;
    if (std.mem.indexOf(u8, path, "/Documents/Archive/") != null) return 2;
    if (std.mem.indexOf(u8, path, "/Documents/") != null) return 3;
    return 4;
}

fn isUnder(path: []const u8, root: []const u8) bool {
    if (!std.mem.startsWith(u8, path, root)) return false;
    if (path.len == root.len) return true;
    return path[root.len] == '/';
}

fn addCandidate(a: std.mem.Allocator, out: *std.ArrayList(Candidate), seen: *std.StringHashMap(void), cand: Candidate, output_abs: []const u8) !void {
    if (isUnder(cand.path, output_abs)) return;
    if (seen.contains(cand.path)) return;
    try seen.put(cand.path, {});
    try out.append(a, cand);
}

fn classifyTakeoutFile(a: std.mem.Allocator, io: std.Io, path: []const u8) ?Platform {
    const base = std.fs.path.basename(path);
    if (!std.mem.startsWith(u8, base, "takeout-") or !detect.isZipName(base)) return null;
    const members = zipread.list(a, io, path, 200000) catch return null;
    if (detect.classifyTakeout(members)) |p| return p;
    var has_mail_only = false;
    var has_archive_browser = false;
    var has_youtube = false;
    for (members) |m| {
        if (!std.mem.startsWith(u8, m.name, "Takeout/")) continue;
        const rest = m.name["Takeout/".len..];
        if (std.mem.startsWith(u8, rest, "Mail/")) has_mail_only = true;
        if (std.mem.startsWith(u8, rest, "archive_browser.html") or std.mem.eql(u8, rest, "index.html")) has_archive_browser = true;
        if (std.mem.startsWith(u8, rest, "YouTube")) has_youtube = true;
    }
    if (has_mail_only and !has_archive_browser) return null;
    if (has_archive_browser and !has_mail_only) {
        if (std.mem.indexOf(u8, path, "YouTube") != null or has_youtube) return .youtube;
        return .google;
    }
    return null;
}

fn collect(a: std.mem.Allocator, io: std.Io, roots: []const []const u8, output_abs: []const u8, filter: ?Platform, out: *std.ArrayList(Candidate)) !void {
    var seen = std.StringHashMap(void).init(a);
    for (roots) |root_raw| {
        const root = fsops.absPath(a, root_raw) catch root_raw;
        switch (fsops.kindOf(io, root)) {
            .missing => {
                writeFmt(io, "skip missing root: {s}\n", .{root});
                continue;
            },
            .file => {
                const p = detect.classifyFile(a, root) orelse classifyTakeoutFile(a, io, root) orelse continue;
                if (filter) |f| if (p != f) continue;
                try addCandidate(a, out, &seen, .{ .path = root, .platform = p, .is_dir = false, .name = std.fs.path.basename(root), .score = preferenceScore(root) }, output_abs);
                continue;
            },
            .dir => {},
            else => continue,
        }
        if (detect.classifyDir(a, root)) |unit| {
            if (filter) |f| if (unit.platform != f) continue;
            try addCandidate(a, out, &seen, .{ .path = root, .platform = unit.platform, .is_dir = true, .name = unit.name, .score = preferenceScore(root) }, output_abs);
            continue;
        }
        const PendingDir = struct { path: []const u8, depth: u32 };
        var pending: std.ArrayList(PendingDir) = .empty;
        try pending.append(a, .{ .path = root, .depth = 0 });
        while (pending.items.len > 0) {
            const current = pending.pop().?;
            if (current.depth > 12) continue;
            var dir = std.Io.Dir.cwd().openDir(io, current.path, .{ .iterate = true }) catch continue;
            defer dir.close(io);
            var it = dir.iterate();
            while (it.next(io) catch null) |entry| {
                if (entry.name.len == 0 or entry.name[0] == '.') continue;
                const child = try std.fs.path.join(a, &.{ current.path, entry.name });
                if (isUnder(child, output_abs)) continue;
                switch (entry.kind) {
                    .directory => {
                        if (std.mem.eql(u8, entry.name, "node_modules") or std.mem.eql(u8, entry.name, ".git")) continue;
                        if (detect.classifyDir(a, child)) |unit| {
                            if (filter) |f| if (unit.platform != f) continue;
                            try addCandidate(a, out, &seen, .{ .path = child, .platform = unit.platform, .is_dir = true, .name = unit.name, .score = preferenceScore(child) }, output_abs);
                        } else {
                            try pending.append(a, .{ .path = child, .depth = current.depth + 1 });
                        }
                    },
                    .file => {
                        const platform = detect.classifyFile(a, child) orelse classifyTakeoutFile(a, io, child) orelse continue;
                        if (filter) |f| if (platform != f) continue;
                        try addCandidate(a, out, &seen, .{ .path = child, .platform = platform, .is_dir = false, .name = try a.dupe(u8, entry.name), .score = preferenceScore(child) }, output_abs);
                    },
                    else => {},
                }
            }
        }
    }
}

fn candidateLessThan(_: void, x: Candidate, y: Candidate) bool {
    if (x.score != y.score) return x.score < y.score;
    if (x.is_dir != y.is_dir) return !x.is_dir;
    return std.mem.lessThan(u8, x.path, y.path);
}

fn stripOutputPrefix(a: std.mem.Allocator, output: []const u8, path: []const u8) ![]const u8 {
    if (std.mem.startsWith(u8, path, output)) {
        var rest = path[output.len..];
        while (rest.len > 0 and rest[0] == '/') rest = rest[1..];
        return rest;
    }
    return a.dupe(u8, path);
}

fn sanitizeName(a: std.mem.Allocator, raw: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (raw) |c| {
        if (c == '/' or c == '\x00') {
            try out.append(a, '_');
        } else {
            try out.append(a, c);
        }
    }
    const trimmed = std.mem.trim(u8, out.items, " \t");
    if (trimmed.len == 0) return "archive";
    return a.dupe(u8, trimmed);
}

fn uniqueDestination(a: std.mem.Allocator, io: std.Io, used: *std.StringHashMap(void), dir_abs: []const u8, desired_raw: []const u8, is_dir: bool, sha: []const u8) ![]const u8 {
    const desired = try sanitizeName(a, desired_raw);
    var attempt: u32 = 0;
    while (true) : (attempt += 1) {
        var name: []const u8 = undefined;
        if (attempt == 0) {
            name = desired;
        } else {
            const suffix = if (attempt == 1) sha[0..8] else try std.fmt.allocPrint(a, "{s}-{d}", .{ sha[0..8], attempt });
            if (is_dir) {
                name = try std.fmt.allocPrint(a, "{s}-{s}", .{ desired, suffix });
            } else if (std.mem.lastIndexOfScalar(u8, desired, '.')) |dot| {
                name = try std.fmt.allocPrint(a, "{s}-{s}{s}", .{ desired[0..dot], suffix, desired[dot..] });
            } else {
                name = try std.fmt.allocPrint(a, "{s}-{s}", .{ desired, suffix });
            }
        }
        const rel = try std.fs.path.join(a, &.{ dir_abs, name });
        if (!used.contains(rel) and !fsops.exists(io, rel)) {
            try used.put(rel, {});
            return name;
        }
    }
}

const Scanned = struct {
    cand: Candidate,
    sha: []const u8,
    content_fp: ?[]const u8,
    bytes: u64,
    file_count: u64,
};

fn hashCandidate(a: std.mem.Allocator, io: std.Io, cand: Candidate) !Scanned {
    const info = try fsops.unitHash(a, io, cand.path, cand.is_dir);
    const fp = try fsops.contentFingerprint(a, io, cand.path, cand.is_dir, info);
    return .{ .cand = cand, .sha = info.hex, .content_fp = fp, .bytes = info.bytes, .file_count = info.file_count };
}

fn fpKey(a: std.mem.Allocator, platform: []const u8, fp: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}\x00{s}", .{ platform, fp });
}

pub fn runImport(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, home: []const u8, output_raw: []const u8, args: []const []const u8, dry_run: bool, platform_filter: ?Platform) !u8 {
    _ = env;
    var roots: std.ArrayList([]const u8) = .empty;
    if (args.len == 0) {
        try roots.append(a, try std.fs.path.join(a, &.{ home, "Downloads" }));
        try roots.append(a, try std.fs.path.join(a, &.{ home, "Documents" }));
        try roots.append(a, try std.fs.path.join(a, &.{ home, "Desktop" }));
    } else {
        for (args) |arg| try roots.append(a, arg);
    }
    const output_abs = try fsops.resolveReal(a, io, output_raw);
    var candidates: std.ArrayList(Candidate) = .empty;
    try collect(a, io, roots.items, output_abs, platform_filter, &candidates);
    std.mem.sort(Candidate, candidates.items, {}, candidateLessThan);

    var units_list: std.ArrayList(ManifestUnit) = .empty;
    const existing = try loadManifest(a, io, output_abs);
    try units_list.appendSlice(a, existing);
    var dups_list: std.ArrayList(DuplicateEntry) = .empty;
    const existing_dups = try loadDuplicates(a, io, output_abs);
    try dups_list.appendSlice(a, existing_dups);

    var hash_to_unit = std.StringHashMap(usize).init(a);
    var fp_to_unit = std.StringHashMap(usize).init(a);
    var path_to_sha = std.StringHashMap([]const u8).init(a);
    for (units_list.items, 0..) |u, idx| {
        try hash_to_unit.put(u.sha256, idx);
        try path_to_sha.put(u.path, u.sha256);
        if (u.content_fingerprint) |fp| {
            const key = try fpKey(a, u.platform, fp);
            try fp_to_unit.put(key, idx);
        }
    }
    // Existing duplicate hashes also mean the content is already known.
    for (dups_list.items) |d| {
        if (path_to_sha.get(d.canonical_path)) |canon_sha| {
            if (!hash_to_unit.contains(d.sha256)) {
                // Keep duplicate copies out of the canonical map; only exact canonical hashes map here.
                _ = canon_sha;
            }
        }
    }

    var used = std.StringHashMap(void).init(a);
    for (units_list.items) |u| try used.put(try std.fs.path.join(a, &.{ output_abs, u.path }), {});
    for (dups_list.items) |d| try used.put(try std.fs.path.join(a, &.{ output_abs, d.path }), {});

    var planned: usize = 0;
    var planned_dups: usize = 0;
    var planned_bytes: u64 = 0;
    var errors: usize = 0;

    for (candidates.items) |cand| {
        writeFmt(io, "hashing [{s}]{s} {s}\n", .{ cand.platform.name(), if (cand.is_dir) " dir" else "", cand.path });
        const scanned = hashCandidate(a, io, cand) catch |err| {
            writeFmt(io, "error: hashing failed for {s}: {s}\n", .{ cand.path, @errorName(err) });
            errors += 1;
            continue;
        };
        const kind: []const u8 = if (cand.is_dir) "dir" else "file";

        var dup_unit_idx: ?usize = null;
        var dup_match: []const u8 = "";
        if (hash_to_unit.get(scanned.sha)) |idx| {
            dup_unit_idx = idx;
            dup_match = "exact";
        } else if (scanned.content_fp) |fp| {
            const key = try fpKey(a, cand.platform.name(), fp);
            if (fp_to_unit.get(key)) |idx| {
                dup_unit_idx = idx;
                dup_match = "content";
            }
        }

        if (dup_unit_idx) |idx| {
            const canonical = units_list.items[idx];
            planned_dups += 1;
            if (dry_run) {
                writeFmt(io, "would dedupe [{s}] {s} -> duplicate of {s} ({s})\n", .{ cand.platform.name(), cand.path, canonical.path, dup_match });
                continue;
            }
            const dir_rel = try std.fs.path.join(a, &.{ "duplicates", cand.platform.name() });
            const dir_abs = try std.fs.path.join(a, &.{ output_abs, dir_rel });
            try fsops.ensureDir(io, dir_abs);
            const dest_name = try uniqueDestination(a, io, &used, dir_abs, cand.name, cand.is_dir, scanned.sha);
            const dest_abs = try std.fs.path.join(a, &.{ dir_abs, dest_name });
            const dest_rel = try std.fs.path.join(a, &.{ dir_rel, dest_name });
            const renamed = fsops.relocate(a, io, cand.path, dest_abs) catch |err| {
                writeFmt(io, "error: moving duplicate failed for {s}: {s}\n", .{ cand.path, @errorName(err) });
                errors += 1;
                continue;
            };
            if (!renamed) {
                const verify: ?fsops.HashInfo = fsops.unitHash(a, io, dest_abs, cand.is_dir) catch |err| blk: {
                    writeFmt(io, "error: verifying duplicate failed for {s}: {s}\n", .{ dest_abs, @errorName(err) });
                    errors += 1;
                    fsops.deletePath(a, io, dest_abs) catch {};
                    break :blk null;
                };
                if (verify) |v| {
                    if (!std.mem.eql(u8, v.hex, scanned.sha) or v.bytes != scanned.bytes) {
                        writeFmt(io, "error: hash mismatch after copying duplicate {s}\n", .{cand.path});
                        errors += 1;
                        fsops.deletePath(a, io, dest_abs) catch {};
                        continue;
                    }
                    fsops.deletePath(a, io, cand.path) catch {};
                } else {
                    continue;
                }
            }
            try dups_list.append(a, .{
                .platform = cand.platform.name(),
                .kind = kind,
                .name = dest_name,
                .path = dest_rel,
                .sha256 = scanned.sha,
                .content_fingerprint = scanned.content_fp,
                .bytes = scanned.bytes,
                .file_count = scanned.file_count,
                .match = dup_match,
                .duplicate_of = canonical.sha256,
                .canonical_path = canonical.path,
                .source_path = cand.path,
            });
            try writeDuplicates(a, io, output_abs, dups_list.items);
            writeFmt(io, "deduped [{s}] {s} -> {s} ({s})\n", .{ cand.platform.name(), cand.path, dest_rel, dup_match });
            continue;
        }

        planned += 1;
        planned_bytes += scanned.bytes;
        if (dry_run) {
            const dir_rel = try std.fs.path.join(a, &.{ "archives", cand.platform.name() });
            const dir_abs = try std.fs.path.join(a, &.{ output_abs, dir_rel });
            const dest_name = try uniqueDestination(a, io, &used, dir_abs, cand.name, cand.is_dir, scanned.sha);
            const dest_rel = try std.fs.path.join(a, &.{ dir_rel, dest_name });
            const unit_index = units_list.items.len;
            try units_list.append(a, .{
                .platform = cand.platform.name(),
                .kind = kind,
                .name = dest_name,
                .path = dest_rel,
                .sha256 = scanned.sha,
                .content_fingerprint = scanned.content_fp,
                .bytes = scanned.bytes,
                .file_count = scanned.file_count,
                .source_path = cand.path,
            });
            try hash_to_unit.put(scanned.sha, unit_index);
            if (scanned.content_fp) |fp| {
                try fp_to_unit.put(try fpKey(a, cand.platform.name(), fp), unit_index);
            }
            try path_to_sha.put(dest_rel, scanned.sha);
            writeFmt(io, "would import [{s}] {s} ({d} bytes, {d} files, sha {s})\n", .{ cand.platform.name(), cand.path, scanned.bytes, scanned.file_count, scanned.sha[0..12] });
            continue;
        }
        const dir_rel = try std.fs.path.join(a, &.{ "archives", cand.platform.name() });
        const dir_abs = try std.fs.path.join(a, &.{ output_abs, dir_rel });
        try fsops.ensureDir(io, dir_abs);
        const dest_name = try uniqueDestination(a, io, &used, dir_abs, cand.name, cand.is_dir, scanned.sha);
        const dest_abs = try std.fs.path.join(a, &.{ dir_abs, dest_name });
        const dest_rel = try std.fs.path.join(a, &.{ dir_rel, dest_name });
        const renamed = fsops.relocate(a, io, cand.path, dest_abs) catch |err| {
            writeFmt(io, "error: moving archive failed for {s}: {s}\n", .{ cand.path, @errorName(err) });
            errors += 1;
            continue;
        };
        if (!renamed) {
            const verify: ?fsops.HashInfo = fsops.unitHash(a, io, dest_abs, cand.is_dir) catch |err| blk: {
                writeFmt(io, "error: verifying archive failed for {s}: {s}\n", .{ dest_abs, @errorName(err) });
                errors += 1;
                fsops.deletePath(a, io, dest_abs) catch {};
                break :blk null;
            };
            if (verify) |v| {
                if (!std.mem.eql(u8, v.hex, scanned.sha) or v.bytes != scanned.bytes) {
                    writeFmt(io, "error: hash mismatch after copying {s}\n", .{cand.path});
                    errors += 1;
                    fsops.deletePath(a, io, dest_abs) catch {};
                    continue;
                }
                fsops.deletePath(a, io, cand.path) catch {};
            } else {
                continue;
            }
        }
        const unit_index = units_list.items.len;
        try units_list.append(a, .{
            .platform = cand.platform.name(),
            .kind = kind,
            .name = dest_name,
            .path = dest_rel,
            .sha256 = scanned.sha,
            .content_fingerprint = scanned.content_fp,
            .bytes = scanned.bytes,
            .file_count = scanned.file_count,
            .source_path = cand.path,
        });
        try hash_to_unit.put(scanned.sha, unit_index);
        if (scanned.content_fp) |fp| {
            try fp_to_unit.put(try fpKey(a, cand.platform.name(), fp), unit_index);
        }
        try path_to_sha.put(dest_rel, scanned.sha);
        try writeManifest(a, io, output_abs, units_list.items);
        writeFmt(io, "imported [{s}] {s} -> {s}\n", .{ cand.platform.name(), cand.path, dest_rel });
    }

    if (dry_run) {
        writeFmt(io, "dry run: {d} archives would import ({d} bytes), {d} duplicates would dedupe\n", .{ planned, planned_bytes, planned_dups });
    } else {
        writeFmt(io, "imported: {d} units ({d} bytes), duplicates: {d}, total units: {d}, total duplicates: {d}, errors: {d}\n", .{ planned, planned_bytes, planned_dups, units_list.items.len, dups_list.items.len, errors });
    }
    return if (errors == 0) 0 else 1;
}

pub fn runVerify(a: std.mem.Allocator, io: std.Io, output_raw: []const u8) !u8 {
    const output = try fsops.resolveReal(a, io, output_raw);
    const units = try loadManifest(a, io, output);
    const dups = try loadDuplicates(a, io, output);
    var failures: usize = 0;
    for (units) |u| {
        const path = try std.fs.path.join(a, &.{ output, u.path });
        const is_dir = std.mem.eql(u8, u.kind, "dir");
        if (fsops.kindOf(io, path) == .missing) {
            writeFmt(io, "missing: {s} ({s})\n", .{ u.path, u.sha256 });
            failures += 1;
            continue;
        }
        const info = fsops.unitHash(a, io, path, is_dir) catch |err| {
            writeFmt(io, "error: {s}: {s}\n", .{ u.path, @errorName(err) });
            failures += 1;
            continue;
        };
        if (!std.mem.eql(u8, info.hex, u.sha256) or info.bytes != u.bytes or info.file_count != u.file_count) {
            writeFmt(io, "mismatch: {s} expected {s} ({d} bytes, {d} files) got {s} ({d} bytes, {d} files)\n", .{ u.path, u.sha256, u.bytes, u.file_count, info.hex, info.bytes, info.file_count });
            failures += 1;
        }
    }
    for (dups) |d| {
        const path = try std.fs.path.join(a, &.{ output, d.path });
        const is_dir = std.mem.eql(u8, d.kind, "dir");
        if (fsops.kindOf(io, path) == .missing) {
            writeFmt(io, "missing duplicate: {s}\n", .{d.path});
            failures += 1;
            continue;
        }
        const info = fsops.unitHash(a, io, path, is_dir) catch |err| {
            writeFmt(io, "error: {s}: {s}\n", .{ d.path, @errorName(err) });
            failures += 1;
            continue;
        };
        if (!std.mem.eql(u8, info.hex, d.sha256) or info.bytes != d.bytes or info.file_count != d.file_count) {
            writeFmt(io, "duplicate mismatch: {s}\n", .{d.path});
            failures += 1;
        }
        var canonical_found = false;
        for (units) |u| {
            if (std.mem.eql(u8, u.sha256, d.duplicate_of) or std.mem.eql(u8, u.path, d.canonical_path)) {
                canonical_found = true;
                if (std.mem.eql(u8, d.match, "content")) {
                    const cfp = u.content_fingerprint orelse "";
                    const dfp = d.content_fingerprint orelse "";
                    if (!std.mem.eql(u8, cfp, dfp)) {
                        writeFmt(io, "content fingerprint mismatch: {s} vs {s}\n", .{ d.path, u.path });
                        failures += 1;
                    }
                }
                break;
            }
        }
        if (!canonical_found) {
            writeFmt(io, "missing canonical for duplicate: {s}\n", .{d.path});
            failures += 1;
        }
    }
    writeFmt(io, "verify: {d} units, {d} duplicates, {d} failures\n", .{ units.len, dups.len, failures });
    return if (failures == 0) 0 else 1;
}

pub fn runList(a: std.mem.Allocator, io: std.Io, output_raw: []const u8) !u8 {
    const output = try fsops.resolveReal(a, io, output_raw);
    const units = try loadManifest(a, io, output);
    const dups = try loadDuplicates(a, io, output);
    for (units) |u| {
        const line = try std.json.Stringify.valueAlloc(a, u, .{});
        writeLine(io, line);
        writeLine(io, "\n");
    }
    for (dups) |d| {
        const line = try std.json.Stringify.valueAlloc(a, d, .{});
        writeLine(io, line);
        writeLine(io, "\n");
    }
    return 0;
}
