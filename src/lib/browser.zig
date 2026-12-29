// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const builtin = @import("builtin");
const fsops = @import("fsops.zig");
const import_mod = @import("import.zig");

pub const default_prune_days: i64 = 30;

pub const Family = enum { chromium, firefox, safari };

pub const Profile = struct {
    browser: []const u8,
    profile: []const u8,
    family: Family,
    live_dir: []const u8,
    history_path: []const u8,
    bookmarks_path: []const u8,
};

const Vendor = struct {
    name: []const u8,
    rel: []const u8,
    family: Family,
};

const vendors = [_]Vendor{
    .{ .name = "chrome", .rel = "Library/Application Support/Google/Chrome", .family = .chromium },
    .{ .name = "brave", .rel = "Library/Application Support/BraveSoftware/Brave-Browser", .family = .chromium },
    .{ .name = "vivaldi", .rel = "Library/Application Support/Vivaldi", .family = .chromium },
    .{ .name = "edge", .rel = "Library/Application Support/Microsoft Edge", .family = .chromium },
    .{ .name = "firefox", .rel = "Library/Application Support/Firefox/Profiles", .family = .firefox },
    .{ .name = "waterfox", .rel = "Library/Application Support/Waterfox/Profiles", .family = .firefox },
    .{ .name = "tor", .rel = "Library/Application Support/TorBrowser-Data/Browser", .family = .firefox },
};

pub const Cmd = struct {
    ok: bool,
    stdout: []const u8,
    stderr: []const u8,
};

fn writeOut(io: std.Io, text: []const u8) void {
    std.Io.File.stdout().writeStreamingAll(io, text) catch {};
}

fn writeFmt(io: std.Io, comptime fmt: []const u8, args: anytype) void {
    const a = std.heap.page_allocator;
    const text = std.fmt.allocPrint(a, fmt, args) catch return;
    defer a.free(text);
    writeOut(io, text);
}

pub fn runCmd(a: std.mem.Allocator, io: std.Io, argv: []const []const u8) !Cmd {
    const res = std.process.run(a, io, .{
        .argv = argv,
        .stdout_limit = .limited(256 * 1024 * 1024),
        .stderr_limit = .limited(8 * 1024 * 1024),
    }) catch |err| {
        return .{ .ok = false, .stdout = "", .stderr = @errorName(err) };
    };
    return .{ .ok = res.term.success(), .stdout = res.stdout, .stderr = res.stderr };
}

fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}

/// Discover local browser profiles that carry a history database or a bookmarks file (macOS only).
pub fn discover(a: std.mem.Allocator, io: std.Io, home: []const u8) ![]Profile {
    if (builtin.os.tag != .macos) return &.{};
    var out: std.ArrayList(Profile) = .empty;
    {
        const dir = try std.fs.path.join(a, &.{ home, "Library", "Safari" });
        const hist = try std.fs.path.join(a, &.{ dir, "History.db" });
        const marks = try std.fs.path.join(a, &.{ dir, "Bookmarks.plist" });
        const has_h = fsops.exists(io, hist);
        const has_b = fsops.exists(io, marks);
        if (has_h or has_b) {
            try out.append(a, .{
                .browser = "safari",
                .profile = "default",
                .family = .safari,
                .live_dir = dir,
                .history_path = if (has_h) hist else "",
                .bookmarks_path = if (has_b) marks else "",
            });
        }
    }
    for (vendors) |v| {
        const base = try std.fs.path.join(a, &.{ home, v.rel });
        var dir = std.Io.Dir.cwd().openDir(io, base, .{ .iterate = true }) catch continue;
        defer dir.close(io);
        var it = dir.iterate();
        while (it.next(io) catch null) |entry| {
            if (entry.kind != .directory) continue;
            const pdir = try std.fs.path.join(a, &.{ base, entry.name });
            if (v.family == .chromium) {
                if (std.mem.eql(u8, entry.name, "Guest Profile") or std.mem.eql(u8, entry.name, "System Profile")) continue;
                const hist = try std.fs.path.join(a, &.{ pdir, "History" });
                const marks = try std.fs.path.join(a, &.{ pdir, "Bookmarks" });
                const has_h = fsops.exists(io, hist);
                const has_b = fsops.exists(io, marks);
                if (!has_h and !has_b) continue;
                try out.append(a, .{
                    .browser = v.name,
                    .profile = try a.dupe(u8, entry.name),
                    .family = .chromium,
                    .live_dir = pdir,
                    .history_path = if (has_h) hist else "",
                    .bookmarks_path = if (has_b) marks else "",
                });
            } else {
                const places = try std.fs.path.join(a, &.{ pdir, "places.sqlite" });
                if (!fsops.exists(io, places)) continue;
                try out.append(a, .{
                    .browser = v.name,
                    .profile = try a.dupe(u8, entry.name),
                    .family = .firefox,
                    .live_dir = pdir,
                    .history_path = places,
                    .bookmarks_path = "",
                });
            }
        }
    }
    std.mem.sort(Profile, out.items, {}, struct {
        fn lt(_: void, x: Profile, y: Profile) bool {
            const bx = std.mem.order(u8, x.browser, y.browser);
            if (bx != .eq) return bx == .lt;
            return std.mem.lessThan(u8, x.profile, y.profile);
        }
    }.lt);
    return out.toOwnedSlice(a);
}

fn sqlQuote(a: std.mem.Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s) |c| {
        if (c == '\'') try out.append(a, '\'');
        try out.append(a, c);
    }
    return out.toOwnedSlice(a);
}

/// Snapshot a live SQLite database into an archive copy using VACUUM INTO, falling back to cp.
pub fn snapshotDb(a: std.mem.Allocator, io: std.Io, live: []const u8, dest: []const u8) !bool {
    if (fsops.exists(io, dest)) std.Io.Dir.cwd().deleteFile(io, dest) catch {};
    const quoted = try sqlQuote(a, dest);
    const sql = try std.fmt.allocPrint(a, "VACUUM INTO '{s}'", .{quoted});
    const c = try runCmd(a, io, &.{ "/usr/bin/sqlite3", live, sql });
    if (c.ok and fsops.exists(io, dest)) {
        _ = try runCmd(a, io, &.{ "/usr/bin/sqlite3", dest, "PRAGMA journal_mode=DELETE;" });
        std.Io.Dir.cwd().deleteFile(io, try std.fmt.allocPrint(a, "{s}-wal", .{dest})) catch {};
        std.Io.Dir.cwd().deleteFile(io, try std.fmt.allocPrint(a, "{s}-shm", .{dest})) catch {};
        return true;
    }
    // Live database is locked by a running browser: copy it with its write-ahead log, then checkpoint.
    if (fsops.exists(io, dest)) std.Io.Dir.cwd().deleteFile(io, dest) catch {};
    const cp = try runCmd(a, io, &.{ "/bin/cp", live, dest });
    if (!cp.ok or !fsops.exists(io, dest)) return false;
    const wal_live = try std.fmt.allocPrint(a, "{s}-wal", .{live});
    const wal_dest = try std.fmt.allocPrint(a, "{s}-wal", .{dest});
    if (fsops.exists(io, wal_live)) _ = try runCmd(a, io, &.{ "/bin/cp", wal_live, wal_dest });
    _ = try runCmd(a, io, &.{ "/usr/bin/sqlite3", dest, "PRAGMA journal_mode=DELETE;" });
    std.Io.Dir.cwd().deleteFile(io, wal_dest) catch {};
    std.Io.Dir.cwd().deleteFile(io, try std.fmt.allocPrint(a, "{s}-shm", .{dest})) catch {};
    return true;
}

/// Snapshot browser history and bookmarks into <output>/archives/browser/<browser>/<profile>/ and register manifest units.
pub fn archiveProfiles(a: std.mem.Allocator, io: std.Io, output: []const u8, profiles: []const Profile, dry_run: bool) !u8 {
    var failures: u8 = 0;
    var units: std.ArrayList(import_mod.ManifestUnit) = .empty;
    const existing = try import_mod.loadManifest(a, io, output);
    for (existing) |u| try units.append(a, u);
    for (profiles) |p| {
        const unit_name = try std.fmt.allocPrint(a, "{s}/{s}", .{ p.browser, p.profile });
        const rel_dir = try std.fmt.allocPrint(a, "archives/browser/{s}", .{unit_name});
        const abs_dir = try std.fs.path.join(a, &.{ output, rel_dir });
        if (dry_run) {
            writeFmt(io, "would archive browser [{s}] from {s}\n", .{ unit_name, p.live_dir });
            continue;
        }
        try fsops.ensureDir(io, abs_dir);
        if (std.Io.Dir.cwd().openDir(io, abs_dir, .{ .iterate = true })) |od| {
            var od_mut = od;
            defer od_mut.close(io);
            var oit = od_mut.iterate();
            while (oit.next(io) catch null) |oe| {
                if (oe.kind == .file) std.Io.Dir.cwd().deleteFile(io, try std.fs.path.join(a, &.{ abs_dir, oe.name })) catch {};
            }
        } else |_| {}
        var ok = true;
        if (p.history_path.len > 0) {
            const dest_name: []const u8 = switch (p.family) {
                .firefox => "places.sqlite",
                .safari => "History.db",
                .chromium => "History",
            };
            const dest = try std.fs.path.join(a, &.{ abs_dir, dest_name });
            if (!try snapshotDb(a, io, p.history_path, dest)) {
                ok = false;
                writeFmt(io, "  FAILED history snapshot [{s}]: {s}\n", .{ unit_name, p.history_path });
            }
        }
        if (p.bookmarks_path.len > 0) {
            if (p.family == .safari) {
                const dest = try std.fs.path.join(a, &.{ abs_dir, "Bookmarks.xml" });
                if (fsops.exists(io, dest)) std.Io.Dir.cwd().deleteFile(io, dest) catch {};
                const c = try runCmd(a, io, &.{ "/usr/bin/plutil", "-convert", "xml1", "-o", dest, p.bookmarks_path });
                if (!c.ok or !fsops.exists(io, dest)) {
                    ok = false;
                    writeFmt(io, "  FAILED bookmarks conversion [{s}]: {s}\n", .{ unit_name, trim(c.stderr) });
                }
            } else {
                const dest = try std.fs.path.join(a, &.{ abs_dir, "Bookmarks" });
                const c = try runCmd(a, io, &.{ "/bin/cp", p.bookmarks_path, dest });
                if (!c.ok) {
                    ok = false;
                    writeFmt(io, "  FAILED bookmarks copy [{s}]\n", .{unit_name});
                }
            }
        }
        if (!ok) {
            failures += 1;
            continue;
        }
        const hash = try fsops.unitHash(a, io, abs_dir, true);
        const unit = import_mod.ManifestUnit{
            .platform = "browser",
            .kind = "dir",
            .name = unit_name,
            .path = rel_dir,
            .sha256 = hash.hex,
            .content_fingerprint = null,
            .bytes = hash.bytes,
            .file_count = hash.file_count,
            .source_path = p.live_dir,
        };
        var replaced = false;
        for (units.items) |*u| {
            if (std.mem.eql(u8, u.platform, "browser") and std.mem.eql(u8, u.name, unit_name)) {
                u.* = unit;
                replaced = true;
                break;
            }
        }
        if (!replaced) try units.append(a, unit);
        writeFmt(io, "archived browser [{s}]: {d} files, {d} bytes\n", .{ unit_name, hash.file_count, hash.bytes });
    }
    if (!dry_run) try import_mod.writeManifest(a, io, output, units.items);
    return if (failures == 0) 0 else 1;
}

const unix_to_webkit_seconds: i64 = 11644473600;
const unix_to_mac_seconds: i64 = 978307200;

/// Format unix seconds as an ISO-8601 UTC timestamp.
pub fn isoFromUnixSeconds(a: std.mem.Allocator, secs_in: i64) ![]const u8 {
    const secs = if (secs_in < 0) 0 else secs_in;
    const days = @divFloor(secs, 86400);
    const rem = secs - days * 86400;
    const hh = @divFloor(rem, 3600);
    const mm = @divFloor(rem - hh * 3600, 60);
    const ss = rem - hh * 3600 - mm * 60;
    const z = days + 719468;
    const era = @divFloor(z, 146097);
    const doe = z - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const y = yoe + era * 400;
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const d = doy - @divFloor(153 * mp + 2, 5) + 1;
    const m = if (mp < 10) mp + 3 else mp - 9;
    const yy = if (m <= 2) y + 1 else y;
    return std.fmt.allocPrint(a, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{
        @as(u64, @intCast(yy)), @as(u64, @intCast(m)),  @as(u64, @intCast(d)),
        @as(u64, @intCast(hh)), @as(u64, @intCast(mm)), @as(u64, @intCast(ss)),
    });
}

/// Chromium stores time as microseconds since 1601-01-01 UTC.
pub fn webkitMicrosToIso(a: std.mem.Allocator, raw: i64) ![]const u8 {
    if (raw <= 0) return "";
    return isoFromUnixSeconds(a, @divFloor(raw, 1_000_000) - unix_to_webkit_seconds);
}

/// Firefox stores time as microseconds since 1970-01-01 UTC.
pub fn unixMicrosToIso(a: std.mem.Allocator, raw: i64) ![]const u8 {
    if (raw <= 0) return "";
    return isoFromUnixSeconds(a, @divFloor(raw, 1_000_000));
}

/// Safari and other Apple stores use seconds since 2001-01-01 UTC.
pub fn macSecondsToIso(a: std.mem.Allocator, raw: f64) ![]const u8 {
    if (raw <= 0) return "";
    return isoFromUnixSeconds(a, @as(i64, @intFromFloat(@floor(raw))) + unix_to_mac_seconds);
}

pub fn rawToI64(v: std.json.Value) ?i64 {
    return switch (v) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        .number_string => |s| std.fmt.parseInt(i64, s, 10) catch null,
        .string => |s| std.fmt.parseInt(i64, s, 10) catch null,
        else => null,
    };
}

pub fn rawToF64(v: std.json.Value) ?f64 {
    return switch (v) {
        .float => |f| f,
        .integer => |i| @floatFromInt(i),
        .number_string => |s| std.fmt.parseFloat(f64, s) catch null,
        .string => |s| std.fmt.parseFloat(f64, s) catch null,
        else => null,
    };
}

pub fn sqliteJson(a: std.mem.Allocator, io: std.Io, db_path: []const u8, sql: []const u8) !?std.json.Value {
    const c = try runCmd(a, io, &.{ "/usr/bin/sqlite3", "-readonly", "-json", db_path, sql });
    if (!c.ok) return null;
    if (trim(c.stdout).len == 0) return std.json.Value{ .array = std.json.Array.init(a) };
    const parsed = std.json.parseFromSlice(std.json.Value, a, c.stdout, .{}) catch return null;
    return parsed.value;
}

fn pruneQueries(a: std.mem.Allocator, p: Profile, cutoff: i64, dry: bool) !?[]const u8 {
    switch (p.family) {
        .chromium => {
            if (p.history_path.len == 0) return null;
            const cut: i64 = (cutoff + unix_to_webkit_seconds) * 1_000_000;
            if (dry) return try std.fmt.allocPrint(a, "PRAGMA busy_timeout=3000; SELECT 'visits', COUNT(*) FROM visits WHERE visit_time < {d}; SELECT 'urls', COUNT(*) FROM urls WHERE last_visit_time < {d};", .{ cut, cut });
            return try std.fmt.allocPrint(a, "PRAGMA busy_timeout=3000; DELETE FROM visits WHERE visit_time < {d}; SELECT 'visits', changes(); DELETE FROM urls WHERE last_visit_time < {d} AND id NOT IN (SELECT DISTINCT url FROM visits); SELECT 'urls', changes();", .{ cut, cut });
        },
        .firefox => {
            if (p.history_path.len == 0) return null;
            const cut: i64 = cutoff * 1_000_000;
            if (dry) return try std.fmt.allocPrint(a, "PRAGMA busy_timeout=3000; SELECT 'visits', COUNT(*) FROM moz_historyvisits WHERE visit_date < {d}; SELECT 'places', COUNT(*) FROM moz_places WHERE last_visit_date IS NOT NULL AND last_visit_date < {d} AND id NOT IN (SELECT fk FROM moz_bookmarks WHERE fk IS NOT NULL); SELECT 'reading_list', COUNT(*) FROM moz_bookmarks WHERE type = 1 AND dateAdded < {d} AND parent IN (SELECT id FROM moz_bookmarks WHERE guid = 'readinglist');", .{ cut, cut, cut });
            return try std.fmt.allocPrint(a, "PRAGMA busy_timeout=3000; DELETE FROM moz_historyvisits WHERE visit_date < {d}; SELECT 'visits', changes(); DELETE FROM moz_places WHERE last_visit_date IS NOT NULL AND last_visit_date < {d} AND id NOT IN (SELECT fk FROM moz_bookmarks WHERE fk IS NOT NULL); SELECT 'places', changes(); DELETE FROM moz_bookmarks WHERE type = 1 AND dateAdded < {d} AND parent IN (SELECT id FROM moz_bookmarks WHERE guid = 'readinglist'); SELECT 'reading_list', changes();", .{ cut, cut, cut });
        },
        .safari => {
            if (p.history_path.len == 0) return null;
            const cut: i64 = cutoff - unix_to_mac_seconds;
            if (dry) return try std.fmt.allocPrint(a, "PRAGMA busy_timeout=3000; SELECT 'visits', COUNT(*) FROM history_visits WHERE visit_time < {d}; SELECT 'items', COUNT(*) FROM history_items WHERE id NOT IN (SELECT DISTINCT history_item FROM history_visits WHERE visit_time >= {d});", .{ cut, cut });
            return try std.fmt.allocPrint(a, "PRAGMA busy_timeout=3000; DELETE FROM history_visits WHERE visit_time < {d}; SELECT 'visits', changes(); DELETE FROM history_items WHERE id NOT IN (SELECT DISTINCT history_item FROM history_visits); SELECT 'items', changes();", .{cut});
        },
    }
}

fn printCounts(io: std.Io, stdout: []const u8) void {
    var lines = std.mem.tokenizeAny(u8, stdout, "\r\n");
    while (lines.next()) |line| {
        writeFmt(io, "    {s}\n", .{line});
    }
}

/// Prune live browser history and reading-list items older than 'days'. Bookmarks are never pruned.
/// Safari's reading list lives inside Bookmarks.plist next to the bookmarks and is left untouched.
pub fn pruneProfiles(a: std.mem.Allocator, io: std.Io, profiles: []const Profile, days: i64, dry_run: bool) !u8 {
    const now = std.Io.Timestamp.now(io, .real).toSeconds();
    const cutoff = now - days * 86400;
    writeFmt(io, "{s} live browser history and reading-list items older than {d} days (before {s}); bookmarks are never pruned\n", .{
        if (dry_run) "would prune" else "pruning",
        days,
        try isoFromUnixSeconds(a, cutoff),
    });
    var failures: u8 = 0;
    for (profiles) |p| {
        const sql = (try pruneQueries(a, p, cutoff, dry_run)) orelse continue;
        const label = try std.fmt.allocPrint(a, "{s}/{s}", .{ p.browser, p.profile });
        if (dry_run) {
            const c = try runCmd(a, io, &.{ "/usr/bin/sqlite3", "-readonly", p.history_path, sql });
            if (!c.ok) {
                failures += 1;
                writeFmt(io, "  FAILED count [{s}]: {s}\n", .{ label, trim(c.stderr) });
                continue;
            }
            writeFmt(io, "  would prune [{s}]:\n", .{label});
            printCounts(io, c.stdout);
        } else {
            const c = try runCmd(a, io, &.{ "/usr/bin/sqlite3", p.history_path, sql });
            if (!c.ok) {
                failures += 1;
                writeFmt(io, "  FAILED prune [{s}]: {s}\n", .{ label, trim(c.stderr) });
                continue;
            }
            writeFmt(io, "  pruned [{s}]:\n", .{label});
            printCounts(io, c.stdout);
        }
    }
    if (dry_run) writeFmt(io, "note: Safari reading list lives inside Bookmarks.plist next to the bookmarks and is archived but not pruned\n", .{});
    return if (failures == 0) 0 else 1;
}

const PlistParser = struct {
    a: std.mem.Allocator,
    s: []const u8,
    i: usize = 0,

    fn skipSpace(self: *PlistParser) void {
        while (self.i < self.s.len) {
            const c = self.s[self.i];
            if (c == ' ' or c == '\t' or c == '\r' or c == '\n') {
                self.i += 1;
            } else if (std.mem.startsWith(u8, self.s[self.i..], "<!--")) {
                const end = std.mem.indexOf(u8, self.s[self.i..], "-->") orelse break;
                self.i += end + 3;
            } else break;
        }
    }

    fn skipProlog(self: *PlistParser) void {
        while (true) {
            self.skipSpace();
            if (std.mem.startsWith(u8, self.s[self.i..], "<?")) {
                const end = std.mem.indexOf(u8, self.s[self.i..], "?>") orelse break;
                self.i += end + 2;
            } else if (std.mem.startsWith(u8, self.s[self.i..], "<!DOCTYPE")) {
                const end = std.mem.indexOfScalar(u8, self.s[self.i..], '>') orelse break;
                self.i += end + 1;
            } else break;
        }
    }

    fn readText(self: *PlistParser, close: []const u8) []const u8 {
        const start = self.i;
        const end = std.mem.indexOf(u8, self.s[self.i..], close) orelse self.s.len - self.i;
        self.i += end + close.len;
        return self.s[start .. start + end];
    }

    fn unescape(self: *PlistParser, raw: []const u8) ![]const u8 {
        if (std.mem.indexOfScalar(u8, raw, '&') == null) return raw;
        var out: std.ArrayList(u8) = .empty;
        var k: usize = 0;
        while (k < raw.len) {
            if (raw[k] == '&') {
                const semi = std.mem.indexOfScalarPos(u8, raw, k, ';') orelse return out.toOwnedSlice(self.a);
                const ent = raw[k + 1 .. semi];
                if (std.mem.eql(u8, ent, "amp")) try out.append(self.a, '&') else if (std.mem.eql(u8, ent, "lt")) try out.append(self.a, '<') else if (std.mem.eql(u8, ent, "gt")) try out.append(self.a, '>') else if (std.mem.eql(u8, ent, "quot")) try out.append(self.a, '"') else if (std.mem.eql(u8, ent, "apos")) try out.append(self.a, '\'') else if (ent.len > 1 and ent[0] == '#') {
                    const code: u32 = if (ent.len > 2 and (ent[1] == 'x' or ent[1] == 'X'))
                        std.fmt.parseInt(u32, ent[2..], 16) catch '?'
                    else
                        std.fmt.parseInt(u32, ent[1..], 10) catch '?';
                    var buf: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(@intCast(code), &buf) catch 0;
                    try out.appendSlice(self.a, buf[0..n]);
                } else try out.appendSlice(self.a, raw[k .. semi + 1]);
                k = semi + 1;
            } else {
                try out.append(self.a, raw[k]);
                k += 1;
            }
        }
        return out.toOwnedSlice(self.a);
    }

    fn value(self: *PlistParser) anyerror!std.json.Value {
        self.skipProlog();
        if (self.i >= self.s.len or self.s[self.i] != '<') return error.InvalidPlist;
        const tag_start = self.i + 1;
        const tag_end = std.mem.indexOfScalarPos(u8, self.s, self.i, '>') orelse return error.InvalidPlist;
        const raw_tag = self.s[tag_start..tag_end];
        const self_close = raw_tag.len > 0 and raw_tag[raw_tag.len - 1] == '/';
        const raw_trim = std.mem.trim(u8, if (self_close) raw_tag[0 .. raw_tag.len - 1] else raw_tag, " \t\r\n");
        var tag: []const u8 = raw_trim;
        if (std.mem.indexOfAny(u8, raw_trim, " \t\r\n")) |sp| tag = raw_trim[0..sp];
        self.i = tag_end + 1;
        if (std.mem.eql(u8, tag, "plist")) {
            const inner = try self.value();
            self.skipSpace();
            if (std.mem.startsWith(u8, self.s[self.i..], "</plist>")) self.i += 8;
            return inner;
        }
        if (std.mem.eql(u8, tag, "dict")) {
            var obj = try std.json.ObjectMap.init(self.a, &.{}, &.{});
            if (self_close) return std.json.Value{ .object = obj };
            while (true) {
                self.skipSpace();
                if (std.mem.startsWith(u8, self.s[self.i..], "</dict>")) {
                    self.i += 7;
                    break;
                }
                if (std.mem.startsWith(u8, self.s[self.i..], "<key>")) {
                    self.i += 5;
                    const key_raw = self.readText("</key>");
                    const key = try self.unescape(key_raw);
                    const val = try self.value();
                    try obj.put(self.a, key, val);
                } else return error.InvalidPlist;
            }
            return std.json.Value{ .object = obj };
        }
        if (std.mem.eql(u8, tag, "array")) {
            var arr = std.json.Array.init(self.a);
            if (self_close) return std.json.Value{ .array = arr };
            while (true) {
                self.skipSpace();
                if (std.mem.startsWith(u8, self.s[self.i..], "</array>")) {
                    self.i += 8;
                    break;
                }
                const val = try self.value();
                try arr.append(val);
            }
            return std.json.Value{ .array = arr };
        }
        if (std.mem.eql(u8, tag, "true")) return std.json.Value{ .bool = true };
        if (std.mem.eql(u8, tag, "false")) return std.json.Value{ .bool = false };
        if (std.mem.eql(u8, tag, "string") or std.mem.eql(u8, tag, "date") or std.mem.eql(u8, tag, "data")) {
            if (self_close) return std.json.Value{ .string = "" };
            const raw = self.readText(try std.fmt.allocPrint(self.a, "</{s}>", .{tag}));
            return std.json.Value{ .string = try self.unescape(raw) };
        }
        if (std.mem.eql(u8, tag, "integer") or std.mem.eql(u8, tag, "real")) {
            const raw = std.mem.trim(u8, self.readText(try std.fmt.allocPrint(self.a, "</{s}>", .{tag})), " \t\r\n");
            if (std.mem.eql(u8, tag, "integer")) {
                if (std.fmt.parseInt(i64, raw, 10) catch null) |n| return std.json.Value{ .integer = n };
            }
            if (std.fmt.parseFloat(f64, raw) catch null) |f| return std.json.Value{ .float = f };
            return std.json.Value{ .string = raw };
        }
        return error.InvalidPlist;
    }
};

/// Parse an Apple XML property list into a JSON value tree (only strings, numbers, booleans, arrays, objects).
pub fn parsePlistXml(a: std.mem.Allocator, bytes: []const u8) !?std.json.Value {
    var p = PlistParser{ .a = a, .s = bytes };
    const root = p.value() catch return null;
    return root;
}

test "isoFromUnixSeconds formats UTC timestamps" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("1970-01-01T00:00:00Z", try isoFromUnixSeconds(a, 0));
    try std.testing.expectEqualStrings("2023-11-14T22:13:20Z", try isoFromUnixSeconds(a, 1700000000));
}

test "browser epoch conversions agree with unix seconds" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const want = "2023-11-14T22:13:20Z";
    try std.testing.expectEqualStrings(want, try webkitMicrosToIso(a, (1700000000 + 11644473600) * 1_000_000));
    try std.testing.expectEqualStrings(want, try unixMicrosToIso(a, 1700000000 * 1_000_000));
    try std.testing.expectEqualStrings(want, try macSecondsToIso(a, @floatFromInt(1700000000 - 978307200)));
}

test "rawToI64 and rawToF64 accept JSON number shapes" {
    try std.testing.expectEqual(@as(?i64, 133), rawToI64(.{ .integer = 133 }));
    try std.testing.expectEqual(@as(?i64, 42), rawToI64(.{ .string = "42" }));
    try std.testing.expectEqual(@as(?f64, 1.5), rawToF64(.{ .float = 1.5 }));
    try std.testing.expectEqual(@as(?i64, null), rawToI64(.{ .null = {} }));
}

test "parsePlistXml reads dict, array, key, string and real values" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const xml =
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<plist version="1.0"><dict><key>Title</key><string>A &amp; B</string><key>Children</key><array><dict><key>ReadingList</key><dict><key>DateAdded</key><real>700000000.5</real></dict></dict></array></dict></plist>
    ;
    const root = (try parsePlistXml(a, xml)).?;
    try std.testing.expect(root == .object);
    try std.testing.expectEqualStrings("A & B", root.object.get("Title").?.string);
    const arr = root.object.get("Children").?.array;
    try std.testing.expectEqual(@as(usize, 1), arr.items.len);
    const added = arr.items[0].object.get("ReadingList").?.object.get("DateAdded").?.float;
    try std.testing.expectApproxEqAbs(@as(f64, 700000000.5), added, 0.001);
}
