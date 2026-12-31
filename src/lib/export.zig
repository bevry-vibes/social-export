// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const browser_mod = @import("browser.zig");
const csv = @import("csv.zig");
const detect = @import("detect.zig");
const fsops = @import("fsops.zig");
const github_mod = @import("github.zig");
const import_mod = @import("import.zig");
const zipread = @import("zipread.zig");

const Platform = detect.Platform;
const ManifestUnit = import_mod.ManifestUnit;

pub const Record = struct {
    platform: []const u8,
    @"export": []const u8,
    kind: []const u8,
    id: []const u8 = "",
    time: []const u8 = "",
    title: []const u8 = "",
    text: []const u8 = "",
    url: []const u8 = "",
    sources: []const []const u8 = &.{},
};

pub const ExportInfo = struct {
    name: []const u8,
    kind: []const u8,
    records: u64,
    note: []const u8 = "",
};

pub const KindCount = struct {
    kind: []const u8,
    count: u64,
};

pub const PlatformIndex = struct {
    schema: []const u8 = "social-export/1",
    platform: []const u8,
    records: u64,
    bytes: u64,
    units: []const ManifestUnit,
    exports: []const ExportInfo,
    counts: []const KindCount,
};

pub const PlatformSummary = struct {
    platform: []const u8,
    units: u64,
    records: u64,
    bytes: u64,
    counts: []const KindCount,
};

pub const TopIndex = struct {
    schema: []const u8 = "social-export/1",
    platforms: []const PlatformSummary,
};

const Run = struct {
    a: std.mem.Allocator,
    io: std.Io,
    platform: Platform,
    records: std.ArrayList(Record) = .empty,
    exports: std.ArrayList(ExportInfo) = .empty,
    errors: std.ArrayList([]const u8) = .empty,

    fn add(self: *Run, r: Record) !void {
        var rec = r;
        rec.platform = self.platform.name();
        try self.records.append(self.a, rec);
    }

    fn noteExport(self: *Run, name: []const u8, kind: []const u8, records: u64, note: []const u8) !void {
        try self.exports.append(self.a, .{ .name = name, .kind = kind, .records = records, .note = note });
    }
};

fn writeLine(io: std.Io, text: []const u8) void {
    std.Io.File.stdout().writeStreamingAll(io, text) catch {};
}

fn writeFmt(io: std.Io, comptime fmt: []const u8, args: anytype) void {
    const a = std.heap.page_allocator;
    const text = std.fmt.allocPrint(a, fmt, args) catch return;
    writeLine(io, text);
    a.free(text);
}

fn jsonStr(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .string => |s| s,
        else => null,
    };
}

fn jsonScalar(a: std.mem.Allocator, obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .string => |s| s,
        .integer => |n| std.fmt.allocPrint(a, "{d}", .{n}) catch null,
        .float => |f| std.fmt.allocPrint(a, "{d}", .{f}) catch null,
        .bool => |b| if (b) "true" else "false",
        else => null,
    };
}

fn parseJson(a: std.mem.Allocator, bytes: []const u8) ?std.json.Value {
    const parsed = std.json.parseFromSlice(std.json.Value, a, bytes, .{}) catch return null;
    return parsed.value;
}

fn htmlTitle(a: std.mem.Allocator, html: []const u8) ![]const u8 {
    if (std.mem.indexOf(u8, html, "<title>")) |start_idx| {
        const rest = html[start_idx + 7 ..];
        if (std.mem.indexOf(u8, rest, "</title>")) |end_idx| {
            const t = std.mem.trim(u8, rest[0..end_idx], " \t\r\n");
            if (t.len > 0) return try a.dupe(u8, t);
        }
    }
    return "";
}

fn humanizeSlug(a: std.mem.Allocator, raw: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var prev_dash = false;
    for (raw) |c| {
        if (c == '-' or c == '_') {
            if (!prev_dash and out.items.len > 0) out.append(a, ' ') catch {};
            prev_dash = true;
        } else {
            out.append(a, c) catch {};
            prev_dash = false;
        }
    }
    const t = std.mem.trim(u8, out.items, " ");
    return try a.dupe(u8, t);
}

fn sourceListContains(list: []const []const u8, value: []const u8) bool {
    for (list) |s| if (std.mem.eql(u8, s, value)) return true;
    return false;
}

fn appendSource(a: std.mem.Allocator, list: []const []const u8, value: []const u8) ![]const []const u8 {
    if (sourceListContains(list, value)) return list;
    const out = try a.alloc([]const u8, list.len + 1);
    @memcpy(out[0..list.len], list);
    out[list.len] = value;
    return out;
}

const FileRef = struct {
    rel: []const u8,
    abs: []const u8,
};

fn unitFiles(a: std.mem.Allocator, io: std.Io, output: []const u8, unit: ManifestUnit) ![]FileRef {
    const base = try std.fs.path.join(a, &.{ output, unit.path });
    if (std.mem.eql(u8, unit.kind, "dir")) {
        const entries = try fsops.listFiles(a, io, base, false);
        var out: std.ArrayList(FileRef) = .empty;
        for (entries) |e| try out.append(a, .{ .rel = e.rel, .abs = e.abs });
        return out.toOwnedSlice(a);
    }
    const one = try a.alloc(FileRef, 1);
    one[0] = .{ .rel = unit.name, .abs = base };
    return one;
}

fn labelFor(unit: ManifestUnit, rel: []const u8) []const u8 {
    if (std.mem.eql(u8, unit.kind, "dir")) {
        return std.fmt.allocPrint(std.heap.page_allocator, "{s}/{s}", .{ unit.name, rel }) catch unit.name;
    }
    return unit.name;
}

fn labelForArena(a: std.mem.Allocator, unit: ManifestUnit, rel: []const u8) ![]const u8 {
    if (std.mem.eql(u8, unit.kind, "dir")) {
        if (std.mem.eql(u8, unit.name, rel)) return unit.name;
        return std.fmt.allocPrint(a, "{s}/{s}", .{ unit.name, rel });
    }
    return unit.name;
}

// =====================================
// TWITTER

fn archiveDate(a: std.mem.Allocator, path: []const u8) ![]const u8 {
    const base = std.fs.path.basename(path);
    if (std.mem.startsWith(u8, base, "twitter-") and base.len >= 18) {
        const cand = base[8..18];
        if (cand[4] == '-' and cand[7] == '-') return try a.dupe(u8, cand);
    }
    if (base.len >= 10 and base[4] == '-' and base[7] == '-') return try a.dupe(u8, base[0..10]);
    return "";
}

const TweetTask = struct {
    label: []const u8,
    path: []const u8,
    date: []const u8,
    grailbird: bool,
    jumbo: bool,
};

fn parseJsArray(a: std.mem.Allocator, bytes: []const u8) ?std.json.Value {
    const start_idx = std.mem.indexOfScalar(u8, bytes, '[') orelse return null;
    const end_idx = std.mem.lastIndexOfScalar(u8, bytes, ']') orelse return null;
    if (end_idx <= start_idx) return null;
    return parseJson(a, bytes[start_idx .. end_idx + 1]);
}

const TweetAgg = struct {
    id: []const u8,
    time: []const u8,
    text: []const u8,
    sources: []const []const u8,
    latest_date: []const u8,
    latest_label: []const u8,
};

fn addTweet(a: std.mem.Allocator, map: *std.StringHashMap(usize), list: *std.ArrayList(TweetAgg), obj: std.json.ObjectMap, label: []const u8, date: []const u8) !void {
    const id = jsonScalar(a, obj, "id_str") orelse jsonScalar(a, obj, "id") orelse return;
    const text = jsonStr(obj, "full_text") orelse jsonStr(obj, "text") orelse "";
    const time = jsonStr(obj, "created_at") orelse "";
    if (map.get(id)) |idx| {
        var agg = &list.items[idx];
        agg.sources = try appendSource(a, agg.sources, label);
        if (std.mem.order(u8, date, agg.latest_date) != .lt) {
            agg.latest_date = date;
            agg.latest_label = label;
            if (text.len > 0) agg.text = text;
            if (time.len > 0) agg.time = time;
        }
    } else {
        const idx = list.items.len;
        try list.append(a, .{
            .id = id,
            .time = time,
            .text = text,
            .sources = try appendSource(a, &.{}, label),
            .latest_date = date,
            .latest_label = label,
        });
        try map.put(id, idx);
    }
}

fn ingestTweetArray(a: std.mem.Allocator, map: *std.StringHashMap(usize), list: *std.ArrayList(TweetAgg), value: std.json.Value, label: []const u8, date: []const u8) !usize {
    if (value != .array) return 0;
    var count: usize = 0;
    for (value.array.items) |item| {
        if (item != .object) continue;
        var obj = item.object;
        if (obj.get("tweet")) |inner| {
            if (inner == .object) obj = inner.object;
        }
        addTweet(a, map, list, obj, label, date) catch continue;
        count += 1;
    }
    return count;
}

fn tweetPred(ctx: void, name: []const u8, size: u64) bool {
    _ = ctx;
    if (size > 128 * 1024 * 1024) return false;
    if (!std.mem.endsWith(u8, name, ".js")) return false;
    const base = std.fs.path.basename(name);
    if (std.mem.eql(u8, base, "tweet.js") or std.mem.eql(u8, base, "tweets.js")) return true;
    if (std.mem.startsWith(u8, base, "tweets-part") and std.mem.endsWith(u8, base, ".js")) return true;
    if (std.mem.indexOf(u8, name, "/data/js/tweets/") != null and !std.mem.eql(u8, base, "tweet_index.js")) return true;
    return false;
}

fn processTwitter(run: *Run, output: []const u8, units: []const ManifestUnit) !void {
    const a = run.a;
    const io = run.io;
    var tasks: std.ArrayList(TweetTask) = .empty;
    var jumbo_units: std.ArrayList([]const u8) = .empty;
    var extra_exports: std.ArrayList(ExportInfo) = .empty;
    var seen_labels = std.StringHashMap(void).init(a);
    for (units) |unit| {
        const files = try unitFiles(a, io, output, unit);
        for (files) |f| {
            const label = try labelForArena(a, unit, f.rel);
            if (std.mem.endsWith(u8, f.abs, ".zip")) {
                const members = zipread.list(a, io, f.abs, 200000) catch &.{};
                var is_tweet_zip = false;
                for (members) |m| {
                    if (tweetPred({}, m.name, m.size)) {
                        is_tweet_zip = true;
                        break;
                    }
                }
                if (is_tweet_zip) {
                    try tasks.append(a, .{ .label = label, .path = f.abs, .date = try archiveDate(a, f.abs), .grailbird = false, .jumbo = false });
                    try seen_labels.put(label, {});
                } else {
                    const note = try std.fmt.allocPrint(a, "zip entries: {d}", .{members.len});
                    try extra_exports.append(a, .{ .name = label, .kind = "archive", .records = 0, .note = note });
                }
                continue;
            }
            if (std.mem.endsWith(u8, f.abs, ".json") and std.mem.indexOf(u8, label, "jumbo") != null and std.mem.indexOf(u8, f.rel, "tweets/") != null) {
                if (!sourceListContains(jumbo_units.items, unit.name)) try jumbo_units.append(a, unit.name);
                continue;
            }
            if (std.mem.endsWith(u8, f.abs, ".zip") or std.mem.endsWith(u8, f.abs, ".json")) continue;
            if (std.mem.eql(u8, std.fs.path.basename(f.abs), ".DS_Store")) continue;
            const low_label = std.ascii.allocLowerString(a, label) catch label;
            if (std.mem.endsWith(u8, low_label, ".csv") or std.mem.endsWith(u8, low_label, ".pdf") or std.mem.endsWith(u8, low_label, ".html") or std.mem.endsWith(u8, low_label, ".webarchive") or std.mem.endsWith(u8, low_label, ".mov")) {
                try extra_exports.append(a, .{ .name = label, .kind = "supplementary", .records = 0, .note = "" });
            }
        }
    }
    std.mem.sort(TweetTask, tasks.items, {}, struct {
        fn lt(_: void, x: TweetTask, y: TweetTask) bool {
            const ord = std.mem.order(u8, x.date, y.date);
            if (ord != .eq) return ord == .lt;
            return std.mem.lessThan(u8, x.label, y.label);
        }
    }.lt);
    var map = std.StringHashMap(usize).init(a);
    var list: std.ArrayList(TweetAgg) = .empty;
    var newest_date: []const u8 = "";
    for (tasks.items) |task| {
        var members: std.ArrayList(zipread.OwnedMember) = .empty;
        zipread.readMatching(a, io, task.path, void, {}, tweetPred, 128 * 1024 * 1024, &members) catch |err| {
            try run.errors.append(a, try std.fmt.allocPrint(a, "twitter zip {s}: {s}", .{ task.label, @errorName(err) }));
            continue;
        };
        var parsed_here: usize = 0;
        for (members.items) |m| {
            const value = parseJsArray(a, m.data) orelse continue;
            parsed_here += try ingestTweetArray(a, &map, &list, value, task.label, task.date);
        }
        if (task.date.len > 0 and std.mem.order(u8, task.date, newest_date) == .gt) newest_date = task.date;
        try run.noteExport(task.label, "tweets", parsed_here, if (task.date.len > 0) task.date else "");
    }
    for (jumbo_units.items) |unit_name| {
        var parsed_here: usize = 0;
        // Find the unit matching this jumbo directory.
        for (units) |unit| {
            if (!std.mem.eql(u8, unit.name, unit_name)) continue;
            const files = try unitFiles(a, io, output, unit);
            for (files) |f| {
                if (!std.mem.endsWith(u8, f.rel, ".json")) continue;
                if (std.mem.indexOf(u8, f.rel, "tweets/") == null) continue;
                const bytes = fsops.readFile(a, io, f.abs, 8 * 1024 * 1024) catch continue;
                const value = parseJson(a, bytes) orelse continue;
                if (value != .object) continue;
                try addTweet(a, &map, &list, value.object, unit.name, "");
                parsed_here += 1;
            }
        }
        try run.noteExport(unit_name, "tweets", parsed_here, "jumbo privacy export");
    }
    for (extra_exports.items) |e| try run.exports.append(a, e);
    // One merged record per tweet.
    for (list.items) |agg| {
        const status: []const u8 = if (newest_date.len > 0 and agg.latest_date.len > 0 and std.mem.order(u8, agg.latest_date, newest_date) == .lt)
            "deleted"
        else if (agg.latest_date.len == 0)
            "archive"
        else
            "live";
        try run.add(.{
            .platform = "",
            .@"export" = agg.latest_label,
            .kind = "tweet",
            .id = agg.id,
            .time = agg.time,
            .title = status,
            .text = agg.text,
            .url = try std.fmt.allocPrint(a, "https://x.com/i/status/{s}", .{agg.id}),
            .sources = agg.sources,
        });
    }
}

// =====================================
// INSTAGRAM

fn instaMessagePred(_: void, name: []const u8, size: u64) bool {
    if (size > 128 * 1024 * 1024) return false;
    return std.mem.endsWith(u8, name, "message_1.json") or std.mem.endsWith(u8, name, "message_2.json") or std.mem.eql(u8, std.fs.path.basename(name), "media.json") or std.mem.eql(u8, std.fs.path.basename(name), "profile.json");
}

fn processInstagram(run: *Run, output: []const u8, units: []const ManifestUnit) !void {
    const a = run.a;
    const io = run.io;
    for (units) |unit| {
        const files = try unitFiles(a, io, output, unit);
        for (files) |f| {
            const label = try labelForArena(a, unit, f.rel);
            if (std.mem.endsWith(u8, f.abs, ".zip")) {
                var members: std.ArrayList(zipread.OwnedMember) = .empty;
                zipread.readMatching(a, io, f.abs, void, {}, instaMessagePred, 128 * 1024 * 1024, &members) catch |err| {
                    try run.errors.append(a, try std.fmt.allocPrint(a, "instagram zip {s}: {s}", .{ label, @errorName(err) }));
                    continue;
                };
                var count: usize = 0;
                var msg_count: usize = 0;
                for (members.items) |m| {
                    const base = std.fs.path.basename(m.name);
                    if (std.mem.eql(u8, base, "message_1.json") or std.mem.eql(u8, base, "message_2.json")) {
                        const value = parseJson(a, m.data) orelse continue;
                        if (value != .object) continue;
                        const obj = value.object;
                        const title = jsonStr(obj, "title") orelse "";
                        const msgs = obj.get("messages") orelse continue;
                        if (msgs != .array) continue;
                        for (msgs.array.items, 0..) |msg, idx| {
                            if (msg != .object) continue;
                            const mo = msg.object;
                            const sender = jsonStr(mo, "sender_name") orelse "";
                            const content = jsonStr(mo, "content") orelse "";
                            const mtype = jsonStr(mo, "type") orelse "";
                            const ts = jsonScalar(a, mo, "timestamp_ms") orelse "";
                            const text = if (content.len > 0) content else try std.fmt.allocPrint(a, "[{s}]", .{mtype});
                            try run.add(.{
                                .platform = "",
                                .@"export" = label,
                                .kind = "message",
                                .id = try std.fmt.allocPrint(a, "{s}:{d}", .{ title, idx }),
                                .time = ts,
                                .title = if (title.len > 0) title else sender,
                                .text = text,
                                .url = "",
                            });
                            msg_count += 1;
                        }
                        count += 1;
                    } else if (std.mem.eql(u8, base, "media.json")) {
                        const value = parseJson(a, m.data) orelse continue;
                        if (value != .object) continue;
                        var it = value.object.iterator();
                        while (it.next()) |entry| {
                            const key = entry.key_ptr.*;
                            const val = entry.value_ptr.*;
                            if (val != .array) continue;
                            for (val.array.items) |item| {
                                if (item != .object) continue;
                                const io_obj = item.object;
                                const path = jsonStr(io_obj, "path") orelse jsonStr(io_obj, "uri") orelse continue;
                                const kind = if (std.mem.eql(u8, key, "stories")) "story" else if (std.mem.eql(u8, key, "posts")) "post" else if (std.mem.endsWith(u8, key, "s")) key[0 .. key.len - 1] else key;
                                const time = jsonStr(io_obj, "taken_at") orelse jsonScalar(a, io_obj, "timestamp") orelse "";
                                try run.add(.{
                                    .platform = "",
                                    .@"export" = label,
                                    .kind = kind,
                                    .id = path,
                                    .time = time,
                                    .title = jsonStr(io_obj, "caption") orelse "",
                                    .text = "",
                                    .url = path,
                                });
                            }
                        }
                        count += 1;
                    } else if (std.mem.eql(u8, base, "profile.json")) {
                        const value = parseJson(a, m.data) orelse continue;
                        if (value != .object) continue;
                        const obj = value.object;
                        try run.add(.{
                            .platform = "",
                            .@"export" = label,
                            .kind = "profile",
                            .id = jsonStr(obj, "username") orelse "profile",
                            .title = jsonStr(obj, "full_name") orelse jsonStr(obj, "username") orelse "",
                            .text = jsonStr(obj, "biography") orelse jsonStr(obj, "bio") orelse "",
                            .url = "",
                        });
                        count += 1;
                    }
                }
                try run.noteExport(label, "instagram_export", msg_count, try std.fmt.allocPrint(a, "json files parsed: {d}", .{count}));
            } else if (std.mem.endsWith(u8, f.abs, ".html") or std.mem.endsWith(u8, f.abs, ".webarchive")) {
                try run.noteExport(label, "supplementary", 0, "");
            }
        }
    }
}

// =====================================
// FACEBOOK

fn readHtmlTitleFile(a: std.mem.Allocator, io: std.Io, path: []const u8) []const u8 {
    const bytes = fsops.readFile(a, io, path, 8 * 1024 * 1024) catch return "";
    return htmlTitle(a, bytes) catch "";
}

fn processFacebook(run: *Run, output: []const u8, units: []const ManifestUnit) !void {
    const a = run.a;
    const io = run.io;
    for (units) |unit| {
        const files = try unitFiles(a, io, output, unit);
        for (files) |f| {
            const label = try labelForArena(a, unit, f.rel);
            if (std.mem.endsWith(u8, f.abs, ".zip")) {
                const members = zipread.list(a, io, f.abs, 200000) catch &.{};
                var photos: usize = 0;
                var videos: usize = 0;
                var html_pages: usize = 0;
                for (members) |m| {
                    if (std.mem.startsWith(u8, m.name, "photos/") and !m.is_dir) photos += 1;
                    if (std.mem.startsWith(u8, m.name, "videos/") and !m.is_dir) videos += 1;
                    if (std.mem.startsWith(u8, m.name, "html/") and std.mem.endsWith(u8, m.name, ".htm")) {
                        html_pages += 1;
                        try run.add(.{
                            .platform = "",
                            .@"export" = label,
                            .kind = "page",
                            .id = m.name,
                            .title = try humanizeSlug(a, std.fs.path.stem(std.fs.path.basename(m.name))),
                            .text = "",
                            .url = "",
                        });
                    }
                }
                try run.noteExport(label, "facebook_export", html_pages, try std.fmt.allocPrint(a, "photos={d} videos={d} html={d}", .{ photos, videos, html_pages }));
            } else if (std.mem.indexOf(u8, f.rel, "posts/") != null and std.mem.endsWith(u8, f.abs, ".json") and std.mem.indexOf(u8, label, "jumbo") != null) {
                const bytes = fsops.readFile(a, io, f.abs, 16 * 1024 * 1024) catch continue;
                const value = parseJson(a, bytes) orelse continue;
                if (value != .object) continue;
                const obj = value.object;
                const id = jsonScalar(a, obj, "id") orelse f.rel;
                const text = jsonStr(obj, "message") orelse jsonStr(obj, "story") orelse "";
                const time = jsonScalar(a, obj, "created_time") orelse jsonStr(obj, "created_at") orelse "";
                try run.add(.{
                    .platform = "",
                    .@"export" = unit.name,
                    .kind = "post",
                    .id = id,
                    .time = time,
                    .title = jsonStr(obj, "name") orelse "",
                    .text = text,
                    .url = jsonStr(obj, "permalink_url") orelse "",
                });
            } else if (std.mem.endsWith(u8, f.abs, ".html")) {
                const base = std.fs.path.basename(f.abs);
                const stem = std.fs.path.stem(base);
                const title = readHtmlTitleFile(a, io, f.abs);
                var derived = try humanizeSlug(a, stem);
                if (std.mem.indexOfScalar(u8, derived, '-')) |dash| {
                    _ = dash;
                }
                // Cleaned note files are named <id>-<slug>.html; drop the leading numeric id for the title.
                if (std.mem.indexOfScalar(u8, stem, '-')) |dash| {
                    derived = try humanizeSlug(a, stem[dash + 1 ..]);
                }
                try run.add(.{
                    .platform = "",
                    .@"export" = label,
                    .kind = "note",
                    .id = base,
                    .title = if (title.len > 0) title else derived,
                    .text = "",
                    .url = "",
                });
            }
        }
    }
}

// =====================================
// LINKEDIN

fn csvKind(a: std.mem.Allocator, filename: []const u8) ![]const u8 {
    const base = std.fs.path.basename(filename);
    const stem = if (std.mem.endsWith(u8, base, ".csv")) base[0 .. base.len - 4] else base;
    var out: std.ArrayList(u8) = .empty;
    for (stem) |c| {
        if (c == ' ') try out.append(a, '_') else try out.append(a, std.ascii.toLower(c));
    }
    return out.toOwnedSlice(a);
}

fn rowText(a: std.mem.Allocator, headers: csv.Row, row: csv.Row) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (headers, 0..) |h, i| {
        if (i >= row.len) continue;
        if (std.mem.trim(u8, row[i], " \t\r\n").len == 0) continue;
        if (out.items.len > 0) try out.appendSlice(a, " | ");
        try out.appendSlice(a, std.mem.trim(u8, h, " \t\r\n"));
        try out.appendSlice(a, ": ");
        try out.appendSlice(a, std.mem.trim(u8, row[i], " \t\r\n"));
    }
    return out.toOwnedSlice(a);
}

fn csvHeaderIndex(rows: []const csv.Row) ?usize {
    var i: usize = 0;
    while (i < rows.len and i < 30) : (i += 1) {
        const row = rows[i];
        if (row.len < 2) continue;
        const first = std.mem.trim(u8, row[0], " \t\r\n");
        if (std.ascii.eqlIgnoreCase(first, "Notes:")) continue;
        return i;
    }
    return null;
}

fn pickRowTitle(a: std.mem.Allocator, headers: csv.Row, row: csv.Row, kind: []const u8) ![]const u8 {
    const first = csv.column(headers, &.{"First Name"});
    const last = csv.column(headers, &.{"Last Name"});
    if (first != null or last != null) {
        const f = csv.cell(row, first);
        const l = csv.cell(row, last);
        if (f.len > 0 or l.len > 0) return std.mem.trim(u8, try std.fmt.allocPrint(a, "{s} {s}", .{ f, l }), " ");
    }
    const aliases = [_][]const u8{ "CONVERSATION TITLE", "Title", "Name", "Company Name", "SUBJECT", "ShareCommentary", "Question", "Skill Name", "School Name", "Degree Name", "Project Name", "Position" };
    for (aliases) |alias| {
        if (csv.column(headers, &.{alias})) |idx| {
            const v = csv.cell(row, idx);
            if (v.len > 0) return if (v.len > 160) v[0..160] else v;
        }
    }
    if (row.len > 1) {
        const v = csv.cell(row, 1);
        if (v.len > 0) return if (v.len > 160) v[0..160] else v;
    }
    return kind;
}

const CsvTask = struct {
    label: []const u8,
    path: []const u8,
};

fn processCsvRows(run: *Run, task: CsvTask, kind: []const u8, aggregate: *std.StringHashMap(usize)) !usize {
    const a = run.a;
    const io = run.io;
    const bytes = fsops.readFile(a, io, task.path, 128 * 1024 * 1024) catch return 0;
    const rows = csv.parse(a, bytes) catch return 0;
    const header_idx = csvHeaderIndex(rows) orelse return 0;
    const headers = rows[header_idx];
    const time_col = csv.column(headers, &.{ "Date", "DATE", "Created At", "Time", "Date Rated", "Start Date", "End Date", "Date/Time" });
    const id_col = csv.column(headers, &.{ "id", "ID", "CONVERSATION ID", "Transaction ID", "Order ID", "ASIN", "Video ID", "Channel ID", "urn" });
    var count: usize = 0;
    var row_i: usize = header_idx + 1;
    while (row_i < rows.len) : (row_i += 1) {
        const row = rows[row_i];
        if (row.len == 0) continue;
        var all_empty = true;
        for (row) |cell| if (std.mem.trim(u8, cell, " \t\r\n").len > 0) {
            all_empty = false;
            break;
        };
        if (all_empty) continue;
        const text = try rowText(a, headers, row);
        const hash_hex = fsops.sha256BytesHex(text);
        const key = try std.fmt.allocPrint(a, "{s}\x00{s}", .{ kind, text });
        const id = try std.fmt.allocPrint(a, "{s}-{s}", .{ kind, hash_hex[0..12] });
        const time = csv.cell(row, time_col);
        const title = try pickRowTitle(a, headers, row, kind);
        const maybe_url = csv.cell(row, csv.column(headers, &.{ "ShareLink", "URL", "Profile URL", "Public Profile URL", "Member Profile URL" }));
        if (aggregate.get(key)) |idx| {
            const rec = &run.records.items[idx];
            rec.sources = try appendSource(a, rec.sources, task.label);
        } else {
            const idx = run.records.items.len;
            try run.add(.{
                .platform = "",
                .@"export" = task.label,
                .kind = try std.fmt.allocPrint(a, "linkedin_{s}", .{kind}),
                .id = if (csv.cell(row, id_col).len > 0) csv.cell(row, id_col) else id,
                .time = time,
                .title = title,
                .text = text,
                .url = maybe_url,
                .sources = try appendSource(a, &.{}, task.label),
            });
            try aggregate.put(key, idx);
        }
        count += 1;
    }
    return count;
}

fn processLinkedIn(run: *Run, output: []const u8, units: []const ManifestUnit) !void {
    const a = run.a;
    const io = run.io;
    const Ctx = struct { unused: bool = true };
    const pred = struct {
        fn f(_: Ctx, name: []const u8, size: u64) bool {
            return std.mem.endsWith(u8, name, ".csv") and size <= 96 * 1024 * 1024 and !std.mem.startsWith(u8, name, "__MACOSX/");
        }
    }.f;
    var aggregate = std.StringHashMap(usize).init(a);
    for (units) |unit| {
        const files = try unitFiles(a, io, output, unit);
        for (files) |f| {
            const label = try labelForArena(a, unit, f.rel);
            if (!std.mem.endsWith(u8, f.abs, ".zip")) {
                if (std.mem.endsWith(u8, f.abs, ".pdf") or std.mem.endsWith(u8, f.abs, ".webarchive") or std.mem.endsWith(u8, f.abs, ".mov")) {
                    try run.noteExport(label, "supplementary", 0, "");
                }
                continue;
            }
            var members: std.ArrayList(zipread.OwnedMember) = .empty;
            zipread.readMatching(a, io, f.abs, Ctx, .{}, pred, 96 * 1024 * 1024, &members) catch |err| {
                try run.errors.append(a, try std.fmt.allocPrint(a, "linkedin zip {s}: {s}", .{ label, @errorName(err) }));
                continue;
            };
            var total_rows: usize = 0;
            for (members.items) |m| {
                const kind = try csvKind(a, m.name);
                // Materialize one CSV member to a temporary arena reader by reusing the same parser directly.
                const rows = csv.parse(a, m.data) catch continue;
                const header_idx = csvHeaderIndex(rows) orelse continue;
                const headers = rows[header_idx];
                const time_col = csv.column(headers, &.{ "Date", "DATE", "Created At", "Time", "Date Rated", "Start Date", "End Date", "Date/Time" });
                const id_col = csv.column(headers, &.{ "id", "ID", "CONVERSATION ID", "Transaction ID", "Order ID", "ASIN", "Video ID", "Channel ID", "urn" });
                var row_i: usize = header_idx + 1;
                while (row_i < rows.len) : (row_i += 1) {
                    const row = rows[row_i];
                    if (row.len == 0) continue;
                    var all_empty = true;
                    for (row) |cell| if (std.mem.trim(u8, cell, " \t\r\n").len > 0) {
                        all_empty = false;
                        break;
                    };
                    if (all_empty) continue;
                    const text = try rowText(a, headers, row);
                    const hash_hex = fsops.sha256BytesHex(text);
                    const key = try std.fmt.allocPrint(a, "{s}\x00{s}", .{ kind, text });
                    const id = try std.fmt.allocPrint(a, "{s}-{s}", .{ kind, hash_hex[0..12] });
                    const time = csv.cell(row, time_col);
                    const title = try pickRowTitle(a, headers, row, kind);
                    const maybe_url = csv.cell(row, csv.column(headers, &.{ "ShareLink", "URL", "Profile URL", "Public Profile URL", "Member Profile URL" }));
                    if (aggregate.get(key)) |idx| {
                        const rec = &run.records.items[idx];
                        rec.sources = try appendSource(a, rec.sources, label);
                    } else {
                        const idx = run.records.items.len;
                        try run.add(.{
                            .platform = "",
                            .@"export" = label,
                            .kind = try std.fmt.allocPrint(a, "linkedin_{s}", .{kind}),
                            .id = if (csv.cell(row, id_col).len > 0) csv.cell(row, id_col) else id,
                            .time = time,
                            .title = title,
                            .text = text,
                            .url = maybe_url,
                            .sources = try appendSource(a, &.{}, label),
                        });
                        try aggregate.put(key, idx);
                    }
                    total_rows += 1;
                }
            }
            try run.noteExport(label, "linkedin_export", total_rows, "");
        }
    }
}

// =====================================
// MEDIUM

const MediumAgg = struct {
    key: []const u8,
    time: []const u8,
    title: []const u8,
    filename: []const u8,
    sources: []const []const u8,
    latest: []const u8,
    draft: bool,
};

fn slugKey(a: std.mem.Allocator, raw: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var prev_dash = false;
    for (raw) |c| {
        if (std.ascii.isAlphanumeric(c)) {
            try out.append(a, std.ascii.toLower(c));
            prev_dash = false;
        } else if (!prev_dash and out.items.len > 0) {
            try out.append(a, '-');
            prev_dash = true;
        }
    }
    while (out.items.len > 0 and out.items[out.items.len - 1] == '-') _ = out.pop();
    return out.toOwnedSlice(a);
}

fn mediumPostFromFile(a: std.mem.Allocator, io: std.Io, map: *std.StringHashMap(usize), list: *std.ArrayList(MediumAgg), label: []const u8, path: []const u8, rel: []const u8) !void {
    const base = std.fs.path.basename(rel);
    if (!std.mem.endsWith(u8, base, ".html")) return;
    const is_post = std.mem.indexOf(u8, rel, "posts/") != null or blk: {
        // Old medium exports are flat files named YYYY-MM-DD_<title>-<hash>.html or draft_<title>.html
        if (std.mem.startsWith(u8, base, "draft_")) break :blk true;
        if (base.len > 10 and base[4] == '-' and base[7] == '-') break :blk true;
        break :blk false;
    };
    if (!is_post) return;
    const stem = if (std.mem.endsWith(u8, base, ".html")) base[0 .. base.len - 5] else base;
    var s = stem;
    var draft = false;
    if (std.mem.startsWith(u8, s, "draft_")) {
        draft = true;
        s = s[6..];
    }
    var date: []const u8 = "";
    var title_slug = s;
    if (s.len > 10 and s[4] == '-' and s[7] == '-') {
        date = try a.dupe(u8, s[0..10]);
        title_slug = s[11..];
    }
    // Strip trailing Medium hash (11 hex chars after last dash)
    if (std.mem.lastIndexOfScalar(u8, title_slug, '-')) |dash| {
        const tail = title_slug[dash + 1 ..];
        if (tail.len >= 10) title_slug = title_slug[0..dash];
    }
    const html = fsops.readFile(a, io, path, 4 * 1024 * 1024) catch "";
    const parsed_title = try htmlTitle(a, html);
    const title = if (parsed_title.len > 0) parsed_title else try humanizeSlug(a, title_slug);
    const key = try std.fmt.allocPrint(a, "{s}\x00{s}", .{ date, try slugKey(a, title_slug) });
    if (map.get(key)) |idx| {
        var agg = &list.items[idx];
        agg.sources = try appendSource(a, agg.sources, label);
        if (std.mem.order(u8, label, agg.latest) != .lt) {
            agg.latest = label;
            agg.title = title;
            agg.filename = stem;
        }
    } else {
        const idx = list.items.len;
        try list.append(a, .{
            .key = key,
            .time = date,
            .title = title,
            .filename = stem,
            .sources = try appendSource(a, &.{}, label),
            .latest = label,
            .draft = draft,
        });
        try map.put(key, idx);
    }
}

fn processMedium(run: *Run, output: []const u8, units: []const ManifestUnit) !void {
    const a = run.a;
    const io = run.io;
    var map = std.StringHashMap(usize).init(a);
    var list: std.ArrayList(MediumAgg) = .empty;
    const Ctx = struct { unused: bool = true };
    const pred = struct {
        fn f(_: Ctx, name: []const u8, size: u64) bool {
            return std.mem.endsWith(u8, name, ".html") and size <= 8 * 1024 * 1024 and !std.mem.startsWith(u8, name, "__MACOSX/");
        }
    }.f;
    for (units) |unit| {
        const files = try unitFiles(a, io, output, unit);
        for (files) |f| {
            const label = try labelForArena(a, unit, f.rel);
            if (std.mem.endsWith(u8, f.abs, ".zip")) {
                var members: std.ArrayList(zipread.OwnedMember) = .empty;
                zipread.readMatching(a, io, f.abs, Ctx, .{}, pred, 8 * 1024 * 1024, &members) catch |err| {
                    try run.errors.append(a, try std.fmt.allocPrint(a, "medium zip {s}: {s}", .{ label, @errorName(err) }));
                    continue;
                };
                // Extract post HTML to a temporary staging path is avoidable: parse titles from member names plus content via helper that accepts bytes.
                var post_count: usize = 0;
                for (members.items) |m| {
                    const base = std.fs.path.basename(m.name);
                    if (std.mem.eql(u8, base, "emails_0000.txt")) continue;
                    const is_post = std.mem.indexOf(u8, m.name, "posts/") != null or std.mem.startsWith(u8, base, "draft_") or (base.len > 10 and base[4] == '-' and base[7] == '-');
                    if (!is_post) continue;
                    var stem = if (std.mem.endsWith(u8, base, ".html")) base[0 .. base.len - 5] else base;
                    if (std.mem.startsWith(u8, stem, "draft_")) stem = stem[6..];
                    var date: []const u8 = "";
                    var title_slug = stem;
                    if (stem.len > 10 and stem[4] == '-' and stem[7] == '-') {
                        date = try a.dupe(u8, stem[0..10]);
                        title_slug = stem[11..];
                    }
                    if (std.mem.lastIndexOfScalar(u8, title_slug, '-')) |dash| {
                        const tail = title_slug[dash + 1 ..];
                        if (tail.len >= 10) title_slug = title_slug[0..dash];
                    }
                    const parsed_title = try htmlTitle(a, m.data);
                    const title = if (parsed_title.len > 0) parsed_title else try humanizeSlug(a, title_slug);
                    const key = try std.fmt.allocPrint(a, "{s}\x00{s}", .{ date, try slugKey(a, title_slug) });
                    if (map.get(key)) |idx| {
                        var agg = &list.items[idx];
                        agg.sources = try appendSource(a, agg.sources, label);
                        if (std.mem.order(u8, label, agg.latest) != .lt) {
                            agg.latest = label;
                            agg.title = title;
                            agg.filename = stem;
                        }
                    } else {
                        const idx = list.items.len;
                        try list.append(a, .{
                            .key = key,
                            .time = date,
                            .title = title,
                            .filename = stem,
                            .sources = try appendSource(a, &.{}, label),
                            .latest = label,
                            .draft = std.mem.startsWith(u8, base, "draft_"),
                        });
                        try map.put(key, idx);
                    }
                    post_count += 1;
                }
                try run.noteExport(label, "medium_export", post_count, try std.fmt.allocPrint(a, "html files={d}", .{members.items.len}));
            } else if (std.mem.endsWith(u8, f.abs, ".html")) {
                try mediumPostFromFile(a, io, &map, &list, label, f.abs, f.rel);
            }
        }
    }
    for (list.items) |agg| {
        try run.add(.{
            .platform = "",
            .@"export" = agg.latest,
            .kind = if (agg.draft) "medium_draft" else "medium_post",
            .id = agg.filename,
            .time = agg.time,
            .title = agg.title,
            .text = "",
            .url = "",
            .sources = agg.sources,
        });
    }
}

// =====================================
// GOOGLE AND YOUTUBE

fn csvRecordsFromMember(run: *Run, label: []const u8, member_name: []const u8, bytes: []const u8, kind: []const u8) !usize {
    const a = run.a;
    const rows = csv.parse(a, bytes) catch return 0;
    if (rows.len < 2) return 0;
    const headers = rows[0];
    const title_col = csv.column(headers, &.{ "Title", "Video Title", "Channel Title", "Playlist Title", "Name", "Playlist Name" });
    const id_col = csv.column(headers, &.{ "Video ID", "Channel ID", "Playlist ID", "Channel Id", "Playlist Id", "ID" });
    const time_col = csv.column(headers, &.{ "Date", "Time", "Video Publish Time", "Subscription Date", "Creation Time", "Date Added" });
    var count: usize = 0;
    var i: usize = 1;
    while (i < rows.len) : (i += 1) {
        const row = rows[i];
        if (row.len == 0) continue;
        var all_empty = true;
        for (row) |cell| if (std.mem.trim(u8, cell, " \t\r\n").len > 0) {
            all_empty = false;
            break;
        };
        if (all_empty) continue;
        const text = try rowText(a, headers, row);
        const id = csv.cell(row, id_col);
        const title = csv.cell(row, title_col);
        const url = if (id.len > 0 and std.mem.eql(u8, kind, "youtube_video")) try std.fmt.allocPrint(a, "https://youtu.be/{s}", .{id}) else "";
        try run.add(.{
            .platform = "",
            .@"export" = label,
            .kind = kind,
            .id = if (id.len > 0) id else try std.fmt.allocPrint(a, "{s}-{d}", .{ kind, i }),
            .time = csv.cell(row, time_col),
            .title = if (title.len > 0) title else member_name,
            .text = text,
            .url = url,
        });
        count += 1;
    }
    return count;
}

fn takeoutCsvPred(_: void, name: []const u8, size: u64) bool {
    if (size > 96 * 1024 * 1024) return false;
    if (!std.mem.endsWith(u8, name, ".csv")) return false;
    return !std.mem.startsWith(u8, name, "__MACOSX/");
}

fn processGoogleLike(run: *Run, output: []const u8, units: []const ManifestUnit) !void {
    const a = run.a;
    const io = run.io;
    for (units) |unit| {
        const files = try unitFiles(a, io, output, unit);
        for (files) |f| {
            const label = try labelForArena(a, unit, f.rel);
            if (!std.mem.endsWith(u8, f.abs, ".zip")) continue;
            const members = zipread.list(a, io, f.abs, 300000) catch |err| {
                try run.errors.append(a, try std.fmt.allocPrint(a, "takeout {s}: {s}", .{ label, @errorName(err) }));
                continue;
            };
            // Collect service names and sizes.
            var services = std.StringHashMap(u64).init(a);
            var media_count: u64 = 0;
            var total_bytes: u64 = 0;
            for (members) |m| {
                total_bytes += m.size;
                const rest = if (std.mem.startsWith(u8, m.name, "Takeout/")) m.name["Takeout/".len..] else m.name;
                const end = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
                const service = rest[0..end];
                if (service.len == 0 or std.mem.eql(u8, service, "archive_browser.html")) continue;
                const gop = try services.getOrPut(service);
                if (!gop.found_existing) gop.value_ptr.* = 0;
                gop.value_ptr.* += m.size;
                if (std.mem.endsWith(u8, m.name, ".mp4") or std.mem.endsWith(u8, m.name, ".mov") or std.mem.endsWith(u8, m.name, ".jpg") or std.mem.endsWith(u8, m.name, ".png")) media_count += 1;
            }
            var names: std.ArrayList([]const u8) = .empty;
            var sit = services.iterator();
            while (sit.next()) |e| try names.append(a, e.key_ptr.*);
            std.mem.sort([]const u8, names.items, {}, struct {
                fn lt(_: void, x: []const u8, y: []const u8) bool {
                    return std.mem.lessThan(u8, x, y);
                }
            }.lt);
            var note_buf: std.ArrayList(u8) = .empty;
            for (names.items) |s| {
                if (note_buf.items.len > 0) try note_buf.appendSlice(a, ", ");
                try note_buf.appendSlice(a, s);
            }
            var csv_total: usize = 0;
            var members_csv: std.ArrayList(zipread.OwnedMember) = .empty;
            zipread.readMatching(a, io, f.abs, void, {}, takeoutCsvPred, 96 * 1024 * 1024, &members_csv) catch {};
            for (members_csv.items) |m| {
                const lower = std.ascii.allocLowerString(a, m.name) catch m.name;
                const base = std.fs.path.basename(lower);
                if (std.mem.indexOf(u8, lower, "/subscriptions/") != null) {
                    csv_total += try csvRecordsFromMember(run, label, m.name, m.data, "youtube_subscription");
                } else if (std.mem.indexOf(u8, lower, "/playlists/") != null) {
                    csv_total += try csvRecordsFromMember(run, label, m.name, m.data, "youtube_playlist_item");
                } else if (std.mem.indexOf(u8, lower, "/video metadata/") != null and (std.mem.eql(u8, base, "videos.csv") or std.mem.indexOf(u8, base, "video") != null)) {
                    csv_total += try csvRecordsFromMember(run, label, m.name, m.data, "youtube_video");
                } else if (std.mem.indexOf(u8, lower, "/channels/") != null and std.mem.eql(u8, base, "channel.csv")) {
                    csv_total += try csvRecordsFromMember(run, label, m.name, m.data, "youtube_channel");
                } else if (std.mem.indexOf(u8, lower, "comments") != null and std.mem.endsWith(u8, lower, ".csv")) {
                    csv_total += try csvRecordsFromMember(run, label, m.name, m.data, "youtube_comment");
                }
            }
            const kind_note = try std.fmt.allocPrint(a, "services: {s}; entries: {d}; bytes: {d}; media files: {d}", .{ note_buf.items, members.len, total_bytes, media_count });
            try run.noteExport(label, if (run.platform == .youtube) "youtube_takeout" else "google_takeout", csv_total, kind_note);
        }
    }
}

// =====================================
// WHATSAPP, SLACK, OTHER

fn waTextPred(_: void, name: []const u8, size: u64) bool {
    return std.mem.endsWith(u8, name, ".txt") and size <= 64 * 1024 * 1024 and std.mem.indexOf(u8, name, "__MACOSX") == null;
}

fn processWhatsApp(run: *Run, output: []const u8, units: []const ManifestUnit) !void {
    const a = run.a;
    const io = run.io;
    for (units) |unit| {
        const files = try unitFiles(a, io, output, unit);
        for (files) |f| {
            if (!std.mem.endsWith(u8, f.abs, ".zip")) continue;
            const label = try labelForArena(a, unit, f.rel);
            const members = zipread.list(a, io, f.abs, 50000) catch continue;
            var media: usize = 0;
            for (members) |m| if (!m.is_dir and !std.mem.endsWith(u8, m.name, ".txt")) {
                media += 1;
            };
            var texts: std.ArrayList(zipread.OwnedMember) = .empty;
            zipread.readMatching(a, io, f.abs, void, {}, waTextPred, 64 * 1024 * 1024, &texts) catch |err| {
                try run.errors.append(a, try std.fmt.allocPrint(a, "whatsapp zip {s}: {s}", .{ label, @errorName(err) }));
                continue;
            };
            var count: usize = 0;
            for (texts.items) |t| {
                const text_raw = if (t.name.len > 0) t.data else "";
                var pos: usize = 0;
                var line_idx: usize = 0;
                var last_record: ?usize = null;
                while (pos < text_raw.len) : (line_idx += 1) {
                    const nl = std.mem.indexOfScalarPos(u8, text_raw, pos, '\n') orelse text_raw.len;
                    var line = text_raw[pos..nl];
                    pos = if (nl < text_raw.len) nl + 1 else text_raw.len;
                    if (line.len > 0 and line[line.len - 1] == '\r') line = line[0 .. line.len - 1];
                    if (line.len == 0) continue;
                    const sep = std.mem.indexOf(u8, line, ": ");
                    if (sep != null and sep.? < 40 and sep.? + 2 <= line.len) {
                        const time_part = line[0..sep.?];
                        const rest = line[sep.? + 2 ..];
                        var sender: []const u8 = "";
                        var body: []const u8 = rest;
                        if (std.mem.indexOf(u8, rest, ": ")) |ssep| {
                            if (ssep < 60) {
                                sender = rest[0..ssep];
                                body = rest[ssep + 2 ..];
                            }
                        }
                        if (std.mem.eql(u8, body, "<Media omitted>") or std.mem.indexOf(u8, body, "image omitted") != null) {
                            // keep as is
                        }
                        try run.add(.{
                            .platform = "",
                            .@"export" = label,
                            .kind = "message",
                            .id = try std.fmt.allocPrint(a, "{s}:{d}", .{ label, line_idx }),
                            .time = time_part,
                            .title = sender,
                            .text = body,
                            .url = "",
                        });
                        last_record = run.records.items.len - 1;
                        count += 1;
                    } else if (last_record) |idx| {
                        const rec = &run.records.items[idx];
                        rec.text = try std.fmt.allocPrint(a, "{s}\n{s}", .{ rec.text, line });
                    }
                }
            }
            try run.noteExport(label, "whatsapp_chat", count, try std.fmt.allocPrint(a, "media files: {d}", .{media}));
        }
    }
}

fn processSlack(run: *Run, output: []const u8, units: []const ManifestUnit) !void {
    const a = run.a;
    const io = run.io;
    for (units) |unit| {
        const files = try unitFiles(a, io, output, unit);
        for (files) |f| {
            const label = try labelForArena(a, unit, f.rel);
            if (std.mem.endsWith(u8, f.abs, ".zip")) {
                const members = zipread.list(a, io, f.abs, 50000) catch continue;
                var html_count: usize = 0;
                var json_count: usize = 0;
                for (members) |m| {
                    if (m.is_dir) continue;
                    if (std.mem.endsWith(u8, m.name, ".htm") or std.mem.endsWith(u8, m.name, ".html")) {
                        html_count += 1;
                        try run.add(.{
                            .platform = "",
                            .@"export" = label,
                            .kind = "slack_channel_export",
                            .id = m.name,
                            .title = try humanizeSlug(a, std.fs.path.stem(std.fs.path.basename(m.name))),
                            .text = "",
                            .url = "",
                        });
                    } else if (std.mem.endsWith(u8, m.name, ".json")) json_count += 1;
                }
                try run.noteExport(label, "slack_export", html_count, try std.fmt.allocPrint(a, "html: {d}; json: {d}; entries: {d}", .{ html_count, json_count, members.len }));
            } else if (std.mem.endsWith(u8, f.abs, ".html")) {
                try run.add(.{
                    .platform = "",
                    .@"export" = label,
                    .kind = "slack_direct_message_export",
                    .id = label,
                    .title = try humanizeSlug(a, std.fs.path.stem(std.fs.path.basename(f.abs))),
                    .text = "",
                    .url = "",
                });
            }
        }
    }
}

fn processPeriscope(run: *Run, output: []const u8, units: []const ManifestUnit) !void {
    const a = run.a;
    const io = run.io;
    for (units) |unit| {
        const files = try unitFiles(a, io, output, unit);
        for (files) |f| {
            const label = try labelForArena(a, unit, f.rel);
            if (!std.mem.endsWith(u8, f.abs, ".json")) continue;
            const bytes = fsops.readFile(a, io, f.abs, 32 * 1024 * 1024) catch continue;
            const value = parseJson(a, bytes) orelse continue;
            if (value != .object) continue;
            var it = value.object.iterator();
            var fields: std.ArrayList(u8) = .empty;
            while (it.next()) |entry| {
                if (entry.value_ptr.* == .array) {
                    if (fields.items.len > 0) try fields.appendSlice(a, ", ");
                    try fields.appendSlice(a, entry.key_ptr.*);
                    try fields.appendSlice(a, "=");
                    try fields.appendSlice(a, try std.fmt.allocPrint(a, "{d}", .{entry.value_ptr.array.items.len}));
                }
            }
            try run.add(.{
                .platform = "",
                .@"export" = label,
                .kind = "periscope_export",
                .id = label,
                .title = std.fs.path.basename(f.abs),
                .text = fields.items,
                .url = "",
            });
            try run.noteExport(label, "periscope_export", 1, "");
        }
    }
}

fn processGeneric(run: *Run, output: []const u8, units: []const ManifestUnit, kind: []const u8) !void {
    const a = run.a;
    const io = run.io;
    for (units) |unit| {
        const files = try unitFiles(a, io, output, unit);
        for (files) |f| {
            const label = try labelForArena(a, unit, f.rel);
            if (std.mem.endsWith(u8, f.abs, ".zip")) {
                const members = zipread.list(a, io, f.abs, 100000) catch &.{};
                var media: usize = 0;
                for (members) |m| {
                    if (m.is_dir) continue;
                    if (std.mem.indexOf(u8, m.name, "files/media/") != null) {
                        media += 1;
                        try run.add(.{
                            .platform = "",
                            .@"export" = label,
                            .kind = try std.fmt.allocPrint(a, "{s}_media", .{kind}),
                            .id = m.name,
                            .time = if (m.name.len >= 13) m.name[11..18] else "",
                            .title = std.fs.path.basename(m.name),
                            .text = "",
                            .url = "",
                        });
                    }
                }
                try run.noteExport(label, kind, media, try std.fmt.allocPrint(a, "entries: {d}", .{members.len}));
            } else {
                try run.add(.{
                    .platform = "",
                    .@"export" = label,
                    .kind = kind,
                    .id = label,
                    .title = std.fs.path.basename(f.abs),
                    .text = "",
                    .url = "",
                });
                try run.noteExport(label, kind, 1, "");
            }
        }
    }
}

// =====================================
// BROWSER

const BrowserTimeKind = enum { webkit_micros, unix_micros, mac_seconds };

fn browserSources(a: std.mem.Allocator, label: []const u8) ![]const []const u8 {
    const out = try a.alloc([]const u8, 1);
    out[0] = label;
    return out;
}

fn browserAdd(run: *Run, unit_name: []const u8, kind: []const u8, url: []const u8, title: []const u8, time: []const u8) !void {
    try run.add(.{
        .platform = run.platform.name(),
        .@"export" = unit_name,
        .kind = kind,
        .id = url,
        .time = time,
        .title = title,
        .url = url,
        .sources = try browserSources(run.a, unit_name),
    });
}

fn browserRows(run: *Run, unit_name: []const u8, val: std.json.Value, kind: []const u8, time_field: []const u8, time_kind: BrowserTimeKind) !u64 {
    if (val != .array) return 0;
    var n: u64 = 0;
    for (val.array.items) |it| {
        if (it != .object) continue;
        const o = it.object;
        const url = jsonStr(o, "url") orelse continue;
        const title = jsonStr(o, "title") orelse "";
        var t: []const u8 = "";
        if (o.get(time_field)) |tv| {
            switch (time_kind) {
                .webkit_micros => {
                    if (browser_mod.rawToI64(tv)) |raw| t = try browser_mod.webkitMicrosToIso(run.a, raw);
                },
                .unix_micros => {
                    if (browser_mod.rawToI64(tv)) |raw| t = try browser_mod.unixMicrosToIso(run.a, raw);
                },
                .mac_seconds => {
                    if (browser_mod.rawToF64(tv)) |raw| t = try browser_mod.macSecondsToIso(run.a, raw);
                },
            }
        }
        try browserAdd(run, unit_name, kind, url, title, t);
        n += 1;
    }
    return n;
}

fn browserWalkChromiumBookmarks(run: *Run, unit_name: []const u8, node: std.json.Value, kind: []const u8) !u64 {
    if (node != .object) return 0;
    const o = node.object;
    var n: u64 = 0;
    if (o.get("type")) |tv| {
        if (tv == .string and std.mem.eql(u8, tv.string, "url")) {
            const url = jsonStr(o, "url") orelse "";
            if (url.len > 0) {
                const title = jsonStr(o, "name") orelse "";
                var t: []const u8 = "";
                if (o.get("date_added")) |dv| {
                    if (browser_mod.rawToI64(dv)) |raw| t = try browser_mod.webkitMicrosToIso(run.a, raw);
                }
                try browserAdd(run, unit_name, kind, url, title, t);
                n += 1;
            }
        }
    }
    if (o.get("children")) |ch| {
        if (ch == .array) {
            for (ch.array.items) |c| n += try browserWalkChromiumBookmarks(run, unit_name, c, kind);
        }
    }
    return n;
}

fn browserSafariLeaf(run: *Run, unit_name: []const u8, node: std.json.Value, kind: []const u8) !bool {
    if (node != .object) return false;
    const o = node.object;
    const url = jsonStr(o, "URLString") orelse return false;
    if (url.len == 0) return false;
    var title: []const u8 = "";
    if (o.get("URIDictionary")) |ud| {
        if (ud == .object) title = jsonStr(ud.object, "title") orelse "";
    }
    var t: []const u8 = "";
    if (o.get("ReadingList")) |rl| {
        if (rl == .object) {
            if (rl.object.get("DateAdded")) |dv| {
                if (browser_mod.rawToF64(dv)) |raw| t = try browser_mod.macSecondsToIso(run.a, raw);
            }
        }
    }
    try browserAdd(run, unit_name, kind, url, title, t);
    return true;
}

fn browserWalkSafari(run: *Run, unit_name: []const u8, node: std.json.Value, kind: []const u8) !u64 {
    if (node != .object) return 0;
    if (try browserSafariLeaf(run, unit_name, node, kind)) return 1;
    var n: u64 = 0;
    const o = node.object;
    if (o.get("Children")) |ch| {
        if (ch == .array) {
            for (ch.array.items) |c| n += try browserWalkSafari(run, unit_name, c, kind);
        }
    }
    return n;
}

fn processBrowser(run: *Run, output: []const u8, units: []const ManifestUnit) !void {
    for (units) |unit| {
        const base = try std.fs.path.join(run.a, &.{ output, unit.path });
        // Chromium-family: History database and Bookmarks JSON.
        const chist = try std.fs.path.join(run.a, &.{ base, "History" });
        if (fsops.exists(run.io, chist)) {
            const sql = "SELECT url, title, last_visit_time FROM urls ORDER BY last_visit_time";
            if (try browser_mod.sqliteJson(run.a, run.io, chist, sql)) |val| {
                const n = try browserRows(run, unit.name, val, "history", "last_visit_time", .webkit_micros);
                try run.noteExport(unit.name, "chromium_history", n, "history urls");
            } else {
                try run.errors.append(run.a, try std.fmt.allocPrint(run.a, "{s}: History query failed", .{unit.name}));
            }
        }
        const cmarks = try std.fs.path.join(run.a, &.{ base, "Bookmarks" });
        if (fsops.exists(run.io, cmarks)) {
            const bytes = fsops.readFile(run.a, run.io, cmarks, 32 * 1024 * 1024) catch "";
            var cparsed: ?std.json.Value = null;
            if (bytes.len > 0) cparsed = parseJson(run.a, bytes);
            if (cparsed) |val| {
                var n: u64 = 0;
                if (val == .object) {
                    if (val.object.get("roots")) |roots| {
                        if (roots == .object) {
                            var rit = roots.object.iterator();
                            while (rit.next()) |entry| {
                                if (std.mem.eql(u8, entry.key_ptr.*, "trash")) continue;
                                n += try browserWalkChromiumBookmarks(run, unit.name, entry.value_ptr.*, "bookmark");
                            }
                        }
                    }
                }
                try run.noteExport(unit.name, "chromium_bookmarks", n, "bookmarks");
            } else {
                try run.errors.append(run.a, try std.fmt.allocPrint(run.a, "{s}: Bookmarks parse failed", .{unit.name}));
            }
        }
        // Firefox-family: places.sqlite holds history, bookmarks and the Reading List folder.
        const places = try std.fs.path.join(run.a, &.{ base, "places.sqlite" });
        if (fsops.exists(run.io, places)) {
            if (try browser_mod.sqliteJson(run.a, run.io, places, "SELECT url, title, last_visit_date FROM moz_places WHERE last_visit_date IS NOT NULL ORDER BY last_visit_date")) |val| {
                const n = try browserRows(run, unit.name, val, "history", "last_visit_date", .unix_micros);
                try run.noteExport(unit.name, "firefox_places", n, "history places");
            } else {
                try run.errors.append(run.a, try std.fmt.allocPrint(run.a, "{s}: places history query failed", .{unit.name}));
            }
            if (try browser_mod.sqliteJson(run.a, run.io, places, "SELECT b.title AS title, p.url AS url, b.dateAdded AS dateAdded FROM moz_bookmarks b JOIN moz_places p ON p.id = b.fk WHERE b.type = 1 AND b.parent NOT IN (SELECT id FROM moz_bookmarks WHERE guid = 'readinglist')")) |val| {
                const n = try browserRows(run, unit.name, val, "bookmark", "dateAdded", .unix_micros);
                try run.noteExport(unit.name, "firefox_bookmarks", n, "bookmarks");
            } else {
                try run.errors.append(run.a, try std.fmt.allocPrint(run.a, "{s}: places bookmarks query failed", .{unit.name}));
            }
            if (try browser_mod.sqliteJson(run.a, run.io, places, "SELECT b.title AS title, p.url AS url, b.dateAdded AS dateAdded FROM moz_bookmarks b JOIN moz_places p ON p.id = b.fk WHERE b.type = 1 AND b.parent IN (SELECT id FROM moz_bookmarks WHERE guid = 'readinglist')")) |val| {
                const n = try browserRows(run, unit.name, val, "reading_list", "dateAdded", .unix_micros);
                if (n > 0) try run.noteExport(unit.name, "firefox_reading_list", n, "reading list");
            } else {
                try run.errors.append(run.a, try std.fmt.allocPrint(run.a, "{s}: places reading list query failed", .{unit.name}));
            }
        }
        // Safari: History.db and the JSON conversion of Bookmarks.plist.
        const shist = try std.fs.path.join(run.a, &.{ base, "History.db" });
        if (fsops.exists(run.io, shist)) {
            const sql = "SELECT i.url AS url, COALESCE(MAX(v.title), '') AS title, MAX(v.visit_time) AS visit_time FROM history_visits v JOIN history_items i ON i.id = v.history_item GROUP BY i.url";
            if (try browser_mod.sqliteJson(run.a, run.io, shist, sql)) |val| {
                const n = try browserRows(run, unit.name, val, "history", "visit_time", .mac_seconds);
                try run.noteExport(unit.name, "safari_history", n, "history urls");
            } else {
                try run.errors.append(run.a, try std.fmt.allocPrint(run.a, "{s}: History.db query failed", .{unit.name}));
            }
        }
        const smarks = try std.fs.path.join(run.a, &.{ base, "Bookmarks.xml" });
        if (fsops.exists(run.io, smarks)) {
            const bytes = fsops.readFile(run.a, run.io, smarks, 512 * 1024 * 1024) catch "";
            var parsed: ?std.json.Value = null;
            if (bytes.len > 0) parsed = try browser_mod.parsePlistXml(run.a, bytes);
            if (parsed) |val| {
                var nb: u64 = 0;
                var nr: u64 = 0;
                if (val == .object) {
                    if (val.object.get("Children")) |kids| {
                        if (kids == .array) {
                            for (kids.array.items) |kid| {
                                var is_rl = false;
                                if (kid == .object) {
                                    if (jsonStr(kid.object, "Title")) |t| {
                                        if (std.mem.eql(u8, t, "com.apple.ReadingList")) is_rl = true;
                                    }
                                }
                                if (is_rl) {
                                    nr += try browserWalkSafari(run, unit.name, kid, "reading_list");
                                } else {
                                    nb += try browserWalkSafari(run, unit.name, kid, "bookmark");
                                }
                            }
                        }
                    }
                }
                try run.noteExport(unit.name, "safari_bookmarks", nb, "bookmarks");
                if (nr > 0) try run.noteExport(unit.name, "safari_reading_list", nr, "reading list");
            } else {
                try run.errors.append(run.a, try std.fmt.allocPrint(run.a, "{s}: Bookmarks.xml parse failed", .{unit.name}));
            }
        }
    }
}

// =====================================
// GITHUB

fn jsonObjectField(obj: std.json.ObjectMap, key: []const u8) ?std.json.ObjectMap {
    const v = obj.get(key) orelse return null;
    if (v != .object) return null;
    return v.object;
}

fn jsonNestedStr(obj: std.json.ObjectMap, key: []const u8, sub: []const u8) []const u8 {
    const child = jsonObjectField(obj, key) orelse return "";
    return jsonStr(child, sub) orelse "";
}

fn readJsonArrayFile(a: std.mem.Allocator, io: std.Io, path: []const u8) ?std.json.Value {
    const bytes = fsops.readFile(a, io, path, 512 * 1024 * 1024) catch return null;
    const val = parseJson(a, bytes) orelse return null;
    if (val != .array) return null;
    return val;
}

fn githubAuthorIsUnit(obj: std.json.ObjectMap, unit_name: []const u8) bool {
    const author = jsonNestedStr(obj, "author", "login");
    if (author.len == 0) return false;
    return std.ascii.eqlIgnoreCase(author, unit_name);
}

fn githubGistIsTextOnly(gist: std.json.ObjectMap) bool {
    const files_val = gist.get("files") orelse return false;
    if (files_val != .array or files_val.array.items.len == 0) return false;
    for (files_val.array.items) |fv| {
        if (fv != .object) return false;
        const name = jsonStr(fv.object, "name") orelse return false;
        if (!github_mod.isTextGistFileName(name)) return false;
    }
    return true;
}

fn githubGistTitle(gist: std.json.ObjectMap) []const u8 {
    const desc = jsonStr(gist, "description") orelse "";
    if (desc.len > 0) return desc;
    if (gist.get("files")) |fv| {
        if (fv == .array) {
            for (fv.array.items) |file_v| {
                if (file_v != .object) continue;
                if (jsonStr(file_v.object, "name")) |name| {
                    if (name.len > 0) return name;
                }
            }
        }
    }
    return jsonStr(gist, "name") orelse "";
}

fn githubGistText(a: std.mem.Allocator, gist: std.json.ObjectMap) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    if (gist.get("files")) |fv| {
        if (fv == .array) {
            for (fv.array.items) |file_v| {
                if (file_v != .object) continue;
                const txt = jsonStr(file_v.object, "text") orelse continue;
                if (out.items.len > 0) try out.appendSlice(a, "\n\n");
                try out.appendSlice(a, txt);
            }
        }
    }
    return out.toOwnedSlice(a);
}

fn githubAdd(run: *Run, unit_name: []const u8, kind: []const u8, id: []const u8, time: []const u8, title: []const u8, text: []const u8, url: []const u8) !void {
    try run.add(.{
        .platform = run.platform.name(),
        .@"export" = unit_name,
        .kind = kind,
        .id = id,
        .time = time,
        .title = title,
        .text = text,
        .url = url,
        .sources = try browserSources(run.a, unit_name),
    });
}

fn processGithub(run: *Run, output: []const u8, units: []const ManifestUnit) !void {
    for (units) |unit| {
        const base = try std.fs.path.join(run.a, &.{ output, unit.path });
        {
            const path = try std.fs.path.join(run.a, &.{ base, "gists.json" });
            if (fsops.exists(run.io, path)) {
                if (readJsonArrayFile(run.a, run.io, path)) |val| {
                    var n: u64 = 0;
                    var skipped: u64 = 0;
                    for (val.array.items) |gv| {
                        if (gv != .object) continue;
                        const gist = gv.object;
                        if (!githubGistIsTextOnly(gist)) {
                            skipped += 1;
                            continue;
                        }
                        const url = jsonStr(gist, "url") orelse "";
                        const name = jsonStr(gist, "name") orelse "";
                        const id = if (url.len > 0) url else name;
                        const text = try githubGistText(run.a, gist);
                        try githubAdd(run, unit.name, "gist", id, jsonStr(gist, "createdAt") orelse "", githubGistTitle(gist), text, url);
                        n += 1;
                    }
                    const note = if (skipped > 0)
                        try std.fmt.allocPrint(run.a, "text/markdown gists; skipped {d} code gists", .{skipped})
                    else
                        "text/markdown gists";
                    try run.noteExport(unit.name, "github_gists", n, note);
                } else {
                    try run.errors.append(run.a, try std.fmt.allocPrint(run.a, "{s}: gists.json parse failed", .{unit.name}));
                }
            }
        }
        {
            const path = try std.fs.path.join(run.a, &.{ base, "gist_comments.json" });
            if (fsops.exists(run.io, path)) {
                if (readJsonArrayFile(run.a, run.io, path)) |val| {
                    var n: u64 = 0;
                    for (val.array.items) |cv| {
                        if (cv != .object) continue;
                        const c = cv.object;
                        if (!githubAuthorIsUnit(c, unit.name)) continue;
                        var title: []const u8 = "";
                        var gurl: []const u8 = "";
                        if (jsonObjectField(c, "gist")) |g| {
                            title = jsonStr(g, "description") orelse "";
                            if (title.len == 0) title = jsonStr(g, "name") orelse "";
                            gurl = jsonStr(g, "url") orelse "";
                        }
                        const dbid = jsonScalar(run.a, c, "databaseId") orelse "";
                        const url = if (gurl.len > 0 and dbid.len > 0)
                            try std.fmt.allocPrint(run.a, "{s}#gistcomment-{s}", .{ gurl, dbid })
                        else if (gurl.len > 0)
                            gurl
                        else
                            jsonStr(c, "id") orelse "";
                        const id = if (url.len > 0) url else jsonStr(c, "id") orelse "";
                        try githubAdd(run, unit.name, "gist_comment", id, jsonStr(c, "createdAt") orelse "", title, jsonStr(c, "body") orelse "", url);
                        n += 1;
                    }
                    try run.noteExport(unit.name, "github_gist_comments", n, "gist comments");
                } else {
                    try run.errors.append(run.a, try std.fmt.allocPrint(run.a, "{s}: gist_comments.json parse failed", .{unit.name}));
                }
            }
        }
        {
            const path = try std.fs.path.join(run.a, &.{ base, "issues.json" });
            if (fsops.exists(run.io, path)) {
                if (readJsonArrayFile(run.a, run.io, path)) |val| {
                    var n: u64 = 0;
                    for (val.array.items) |iv| {
                        if (iv != .object) continue;
                        const o = iv.object;
                        if (!githubAuthorIsUnit(o, unit.name)) continue;
                        const url = jsonStr(o, "url") orelse "";
                        const id = if (url.len > 0) url else jsonScalar(run.a, o, "number") orelse "";
                        try githubAdd(run, unit.name, "issue", id, jsonStr(o, "createdAt") orelse "", jsonStr(o, "title") orelse "", jsonStr(o, "body") orelse "", url);
                        n += 1;
                    }
                    try run.noteExport(unit.name, "github_issues", n, "issues");
                } else {
                    try run.errors.append(run.a, try std.fmt.allocPrint(run.a, "{s}: issues.json parse failed", .{unit.name}));
                }
            }
        }
        {
            const path = try std.fs.path.join(run.a, &.{ base, "issue_comments.json" });
            if (fsops.exists(run.io, path)) {
                if (readJsonArrayFile(run.a, run.io, path)) |val| {
                    var n: u64 = 0;
                    for (val.array.items) |cv| {
                        if (cv != .object) continue;
                        const c = cv.object;
                        if (!githubAuthorIsUnit(c, unit.name)) continue;
                        var title: []const u8 = "";
                        if (jsonObjectField(c, "issue")) |iss| title = jsonStr(iss, "title") orelse "";
                        const url = jsonStr(c, "url") orelse "";
                        const id = if (url.len > 0) url else jsonStr(c, "id") orelse "";
                        try githubAdd(run, unit.name, "issue_comment", id, jsonStr(c, "createdAt") orelse "", title, jsonStr(c, "body") orelse "", url);
                        n += 1;
                    }
                    try run.noteExport(unit.name, "github_issue_comments", n, "issue comments");
                } else {
                    try run.errors.append(run.a, try std.fmt.allocPrint(run.a, "{s}: issue_comments.json parse failed", .{unit.name}));
                }
            }
        }
        {
            const path = try std.fs.path.join(run.a, &.{ base, "discussions.json" });
            if (fsops.exists(run.io, path)) {
                if (readJsonArrayFile(run.a, run.io, path)) |val| {
                    var n: u64 = 0;
                    for (val.array.items) |dv| {
                        if (dv != .object) continue;
                        const o = dv.object;
                        if (!githubAuthorIsUnit(o, unit.name)) continue;
                        const url = jsonStr(o, "url") orelse "";
                        const id = if (url.len > 0) url else jsonScalar(run.a, o, "number") orelse "";
                        try githubAdd(run, unit.name, "discussion", id, jsonStr(o, "createdAt") orelse "", jsonStr(o, "title") orelse "", jsonStr(o, "body") orelse "", url);
                        n += 1;
                    }
                    try run.noteExport(unit.name, "github_discussions", n, "discussions");
                } else {
                    try run.errors.append(run.a, try std.fmt.allocPrint(run.a, "{s}: discussions.json parse failed", .{unit.name}));
                }
            }
        }
        {
            const path = try std.fs.path.join(run.a, &.{ base, "discussion_comments.json" });
            if (fsops.exists(run.io, path)) {
                if (readJsonArrayFile(run.a, run.io, path)) |val| {
                    var n: u64 = 0;
                    for (val.array.items) |cv| {
                        if (cv != .object) continue;
                        const c = cv.object;
                        if (!githubAuthorIsUnit(c, unit.name)) continue;
                        var title: []const u8 = "";
                        if (jsonObjectField(c, "discussion")) |disc| title = jsonStr(disc, "title") orelse "";
                        const url = jsonStr(c, "url") orelse "";
                        const id = if (url.len > 0) url else jsonStr(c, "id") orelse "";
                        try githubAdd(run, unit.name, "discussion_comment", id, jsonStr(c, "createdAt") orelse "", title, jsonStr(c, "body") orelse "", url);
                        n += 1;
                    }
                    try run.noteExport(unit.name, "github_discussion_comments", n, "discussion comments");
                } else {
                    try run.errors.append(run.a, try std.fmt.allocPrint(run.a, "{s}: discussion_comments.json parse failed", .{unit.name}));
                }
            }
        }
        {
            const path = try std.fs.path.join(run.a, &.{ base, "stars.json" });
            if (fsops.exists(run.io, path)) {
                if (readJsonArrayFile(run.a, run.io, path)) |val| {
                    var n: u64 = 0;
                    for (val.array.items) |ev| {
                        if (ev != .object) continue;
                        const edge = ev.object;
                        const node = jsonObjectField(edge, "node") orelse continue;
                        const url = jsonStr(node, "url") orelse "";
                        const name = jsonStr(node, "nameWithOwner") orelse "";
                        const id = if (url.len > 0) url else name;
                        try githubAdd(run, unit.name, "star", id, jsonStr(edge, "starredAt") orelse "", name, jsonStr(node, "description") orelse "", url);
                        n += 1;
                    }
                    try run.noteExport(unit.name, "github_stars", n, "stars");
                } else {
                    try run.errors.append(run.a, try std.fmt.allocPrint(run.a, "{s}: stars.json parse failed", .{unit.name}));
                }
            }
        }
    }
}

// =====================================
// X (live list and bookmark snapshots)

fn processX(run: *Run, output: []const u8, units: []const ManifestUnit) !void {
    const a = run.a;
    const io = run.io;
    const Entry = struct {
        export_label: []const u8,
        kind: []const u8,
        id: []const u8,
        handle: []const u8,
        href: []const u8,
        text: []const u8,
        time: []const u8,
        sources: std.ArrayList([]const u8),
    };
    var map = std.StringHashMap(usize).init(a);
    var list: std.ArrayList(Entry) = .empty;
    for (units) |unit| {
        if (!std.mem.eql(u8, unit.platform, "x")) continue;
        const path = try std.fs.path.join(a, &.{ output, unit.path, "snapshot.json" });
        const bytes = fsops.readFile(a, io, path, 64 * 1024 * 1024) catch |err| {
            try run.errors.append(a, try std.fmt.allocPrint(a, "x snapshot {s}: {s}", .{ unit.name, @errorName(err) }));
            continue;
        };
        const value = parseJson(a, bytes) orelse continue;
        if (value != .object) continue;
        const snap_kind = jsonStr(value.object, "kind") orelse continue;
        const record_kind: []const u8 = if (std.mem.eql(u8, snap_kind, "list"))
            "list_tweet"
        else if (std.mem.eql(u8, snap_kind, "bookmarks"))
            "bookmark"
        else
            continue;
        const items_value = value.object.get("items") orelse continue;
        if (items_value != .array) continue;
        var parsed_here: u64 = 0;
        for (items_value.array.items) |item| {
            if (item != .object) continue;
            const id = jsonScalar(a, item.object, "id") orelse continue;
            if (id.len == 0) continue;
            const handle = jsonStr(item.object, "handle") orelse "";
            const href = jsonStr(item.object, "href") orelse "";
            const text = jsonStr(item.object, "text") orelse "";
            const time = jsonScalar(a, item.object, "time") orelse "";
            const key = try std.fmt.allocPrint(a, "{s}:{s}", .{ record_kind, id });
            if (map.get(key)) |idx| {
                if (!sourceListContains(list.items[idx].sources.items, unit.name)) try list.items[idx].sources.append(a, unit.name);
                continue;
            }
            var sources: std.ArrayList([]const u8) = .empty;
            try sources.append(a, unit.name);
            try map.put(key, list.items.len);
            try list.append(a, .{
                .export_label = unit.name,
                .kind = record_kind,
                .id = id,
                .handle = handle,
                .href = href,
                .text = text,
                .time = time,
                .sources = sources,
            });
            parsed_here += 1;
        }
        try run.noteExport(unit.name, snap_kind, parsed_here, "x snapshot");
    }
    for (list.items) |entry| {
        const url = if (std.mem.startsWith(u8, entry.href, "http"))
            entry.href
        else if (entry.href.len > 0)
            try std.fmt.allocPrint(a, "https://x.com{s}", .{entry.href})
        else
            try std.fmt.allocPrint(a, "https://x.com/{s}/status/{s}", .{ entry.handle, entry.id });
        try run.add(.{
            .platform = "",
            .@"export" = entry.export_label,
            .kind = entry.kind,
            .id = entry.id,
            .time = entry.time,
            .title = entry.handle,
            .text = entry.text,
            .url = url,
            .sources = entry.sources.items,
        });
    }
}

fn processUnits(run: *Run, output: []const u8, units: []const ManifestUnit) !void {
    switch (run.platform) {
        .twitter => try processTwitter(run, output, units),
        .instagram => try processInstagram(run, output, units),
        .facebook => try processFacebook(run, output, units),
        .linkedin => try processLinkedIn(run, output, units),
        .medium => try processMedium(run, output, units),
        .google, .youtube => try processGoogleLike(run, output, units),
        .whatsapp => try processWhatsApp(run, output, units),
        .slack => try processSlack(run, output, units),
        .periscope => try processPeriscope(run, output, units),
        .path_site => try processGeneric(run, output, units, "path"),
        .stackoverflow => try processGeneric(run, output, units, "stackoverflow_pdf"),
        .lastfm => try processGeneric(run, output, units, "lastfm_image"),
        .delicious => try processGeneric(run, output, units, "delicious_export"),
        .piktochart => try processGeneric(run, output, units, "piktochart_archive"),
        .wire => try processGeneric(run, output, units, "wire_backup"),
        .browser => try processBrowser(run, output, units),
        .github => try processGithub(run, output, units),
        .x => try processX(run, output, units),
    }
}

fn recordLessThan(_: void, x: Record, y: Record) bool {
    const tx = std.mem.order(u8, x.time, y.time);
    if (tx != .eq) return tx == .lt;
    const kx = std.mem.order(u8, x.kind, y.kind);
    if (kx != .eq) return kx == .lt;
    const ix = std.mem.order(u8, x.id, y.id);
    if (ix != .eq) return ix == .lt;
    const ex = std.mem.order(u8, x.@"export", y.@"export");
    if (ex != .eq) return ex == .lt;
    return std.mem.lessThan(u8, x.text, y.text);
}

fn buildCounts(a: std.mem.Allocator, records: []const Record) ![]KindCount {
    var map = std.StringHashMap(u64).init(a);
    for (records) |r| {
        const gop = try map.getOrPut(r.kind);
        if (!gop.found_existing) gop.value_ptr.* = 0;
        gop.value_ptr.* += 1;
    }
    var keys: std.ArrayList([]const u8) = .empty;
    var it = map.iterator();
    while (it.next()) |e| try keys.append(a, e.key_ptr.*);
    std.mem.sort([]const u8, keys.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    var out: std.ArrayList(KindCount) = .empty;
    for (keys.items) |k| try out.append(a, .{ .kind = k, .count = map.get(k).? });
    return out.toOwnedSlice(a);
}

fn displayWidth(a: std.mem.Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        const c = s[i];
        if (c == '|') try out.appendSlice(a, "\\|") else try out.append(a, c);
        if (c == '\n' or c == '\r') try out.append(a, ' ');
    }
    if (out.items.len > 120) {
        out.shrinkRetainingCapacity(120);
        try out.appendSlice(a, "...");
    }
    return out.toOwnedSlice(a);
}

pub fn runExport(a: std.mem.Allocator, io: std.Io, output_raw: []const u8, platform_filter: ?Platform) !u8 {
    const output = try fsops.resolveReal(a, io, output_raw);
    const units = try import_mod.loadManifest(a, io, output);
    var platform_names: std.ArrayList([]const u8) = .empty;
    var seen_platforms = std.StringHashMap(void).init(a);
    for (units) |u| {
        if (platform_filter) |f| if (!std.mem.eql(u8, u.platform, f.name())) continue;
        if (detect.fromName(u.platform) == null) continue;
        if (!seen_platforms.contains(u.platform)) {
            try seen_platforms.put(u.platform, {});
            try platform_names.append(a, u.platform);
        }
    }
    std.mem.sort([]const u8, platform_names.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    var summaries: std.ArrayList(PlatformSummary) = .empty;
    var total_errors: usize = 0;
    for (platform_names.items) |platform_name| {
        const platform = detect.fromName(platform_name) orelse continue;
        writeFmt(io, "exporting [{s}]\n", .{platform_name});
        var platform_units: std.ArrayList(ManifestUnit) = .empty;
        var bytes: u64 = 0;
        for (units) |u| {
            if (std.mem.eql(u8, u.platform, platform_name)) {
                try platform_units.append(a, u);
                bytes += u.bytes;
            }
        }
        var run = Run{ .a = a, .io = io, .platform = platform };
        try processUnits(&run, output, platform_units.items);
        std.mem.sort(Record, run.records.items, {}, recordLessThan);
        const counts = try buildCounts(a, run.records.items);
        // Write records.jsonl.
        var jsonl: std.ArrayList(u8) = .empty;
        for (run.records.items) |rec| {
            const line = try std.json.Stringify.valueAlloc(a, rec, .{});
            try jsonl.appendSlice(a, line);
            try jsonl.append(a, '\n');
        }
        const dir = try std.fs.path.join(a, &.{ output, platform_name });
        try fsops.ensureDir(io, dir);
        try fsops.writeFile(io, try std.fs.path.join(a, &.{ dir, "records.jsonl" }), jsonl.items);
        const index = PlatformIndex{
            .platform = platform_name,
            .records = run.records.items.len,
            .bytes = bytes,
            .units = platform_units.items,
            .exports = run.exports.items,
            .counts = counts,
        };
        const pretty = try std.json.Stringify.valueAlloc(a, index, .{ .whitespace = .indent_2 });
        try fsops.writeFile(io, try std.fs.path.join(a, &.{ dir, "index.json" }), pretty);
        // summary.md
        var md: std.ArrayList(u8) = .empty;
        try md.appendSlice(a, try std.fmt.allocPrint(a, "# {s} social export\n\n- Records: {d}\n- Units: {d}\n- Archive bytes: {d}\n- Export errors: {d}\n\n## Record kinds\n\n| Kind | Count |\n| --- | --- |\n", .{ platform_name, run.records.items.len, platform_units.items.len, bytes, run.errors.items.len }));
        for (counts) |c| try md.appendSlice(a, try std.fmt.allocPrint(a, "| {s} | {d} |\n", .{ c.kind, c.count }));
        if (run.errors.items.len > 0) {
            try md.appendSlice(a, "\n## Errors\n\n");
            for (run.errors.items) |e| try md.appendSlice(a, try std.fmt.allocPrint(a, "- {s}\n", .{e}));
        }
        try md.appendSlice(a, "\n## Archives\n\n| Name | Kind | Records | Note |\n| --- | --- | --- | --- |\n");
        for (run.exports.items) |e| {
            try md.appendSlice(a, try std.fmt.allocPrint(a, "| {s} | {s} | {d} | {s} |\n", .{ try displayWidth(a, e.name), e.kind, e.records, try displayWidth(a, e.note) }));
            _ = &md;
        }
        try fsops.writeFile(io, try std.fs.path.join(a, &.{ dir, "summary.md" }), md.items);
        try summaries.append(a, .{
            .platform = platform_name,
            .units = platform_units.items.len,
            .records = run.records.items.len,
            .bytes = bytes,
            .counts = counts,
        });
        total_errors += run.errors.items.len;
        writeFmt(io, "exported [{s}]: {d} records, {d} units, {d} errors\n", .{ platform_name, run.records.items.len, platform_units.items.len, run.errors.items.len });
    }
    const top = TopIndex{ .platforms = summaries.items };
    const top_bytes = try std.json.Stringify.valueAlloc(a, top, .{ .whitespace = .indent_2 });
    try fsops.writeFile(io, try std.fs.path.join(a, &.{ output, "index.json" }), top_bytes);
    var top_md: std.ArrayList(u8) = .empty;
    try top_md.appendSlice(a, "# Social export\n\n| Platform | Units | Records | Bytes |\n| --- | --- | --- | --- |\n");
    for (summaries.items) |s| try top_md.appendSlice(a, try std.fmt.allocPrint(a, "| {s} | {d} | {d} | {d} |\n", .{ s.platform, s.units, s.records, s.bytes }));
    try fsops.writeFile(io, try std.fs.path.join(a, &.{ output, "summary.md" }), top_md.items);
    return if (total_errors == 0) 0 else 0;
}

test "parseJsArray reads YTD and Grailbird tweet files" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const value = parseJsArray(a, "window.YTD.tweets.part0 = [{\"tweet\":{\"id_str\":\"1\",\"full_text\":\"hi\"}}];") orelse return error.TestExpectedEqual;
    try std.testing.expect(value == .array);
    try std.testing.expectEqual(@as(usize, 1), value.array.items.len);
}

test "archiveDate extracts snapshot dates" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("2023-10-23", try archiveDate(a, "/x/twitter-2023-10-23-abc.zip"));
    try std.testing.expectEqualStrings("2021-07-19", try archiveDate(a, "/x/2021-07-19 - twitter export.zip"));
    try std.testing.expectEqualStrings("", try archiveDate(a, "/x/export.zip"));
}
test "processGithub exports own posts and comments and skips code gists" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    const tmp = "/tmp/social-export-github-test";
    std.Io.Dir.cwd().deleteTree(io, tmp) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, tmp) catch {};
    const base = try std.fs.path.join(a, &.{ tmp, "archives", "github", "tester" });
    try fsops.ensureDir(io, base);
    try fsops.writeFile(io, try std.fs.path.join(a, &.{ base, "gists.json" }),
        \\[
        \\ {"id":"g1","name":"abc","description":"Notes","url":"https://gist.github.com/abc","createdAt":"2020-01-01T00:00:00Z","files":[{"name":"README.md","text":"# Hello"},{"name":"more.txt","text":"More"}]},
        \\ {"id":"g2","name":"def","description":"Code","url":"https://gist.github.com/def","createdAt":"2020-01-02T00:00:00Z","files":[{"name":"main.js","text":"console.log(1)"}]}
        \\]
    );
    try fsops.writeFile(io, try std.fs.path.join(a, &.{ base, "gist_comments.json" }),
        \\[
        \\ {"id":"c1","databaseId":42,"body":"Gist comment","createdAt":"2020-02-01T00:00:00Z","author":{"login":"tester"},"gist":{"name":"abc","description":"Notes","url":"https://gist.github.com/abc"}},
        \\ {"id":"c2","databaseId":43,"body":"Other","createdAt":"2020-02-02T00:00:00Z","author":{"login":"other"},"gist":{"name":"abc","description":"Notes","url":"https://gist.github.com/abc"}}
        \\]
    );
    try fsops.writeFile(io, try std.fs.path.join(a, &.{ base, "issues.json" }),
        \\[
        \\ {"number":1,"title":"Bug","body":"Issue body","url":"https://github.com/o/r/issues/1","createdAt":"2020-03-01T00:00:00Z","author":{"login":"tester"}},
        \\ {"number":2,"title":"Theirs","body":"Other body","url":"https://github.com/o/r/issues/2","createdAt":"2020-03-02T00:00:00Z","author":{"login":"other"}}
        \\]
    );
    try fsops.writeFile(io, try std.fs.path.join(a, &.{ base, "issue_comments.json" }),
        \\[
        \\ {"id":"ic1","url":"https://github.com/o/r/issues/1#issuecomment-1","body":"Issue comment","createdAt":"2020-03-03T00:00:00Z","author":{"login":"tester"},"issue":{"number":1,"title":"Bug"}}
        \\]
    );
    try fsops.writeFile(io, try std.fs.path.join(a, &.{ base, "discussions.json" }),
        \\[
        \\ {"number":5,"title":"Idea","body":"Discussion body","url":"https://github.com/o/r/discussions/5","createdAt":"2020-04-01T00:00:00Z","author":{"login":"tester"}}
        \\]
    );
    try fsops.writeFile(io, try std.fs.path.join(a, &.{ base, "discussion_comments.json" }),
        \\[
        \\ {"id":"dc1","url":"https://github.com/o/r/discussions/5#discussioncomment-1","body":"Reply","createdAt":"2020-04-02T00:00:00Z","author":{"login":"tester"},"discussion":{"number":5,"title":"Idea"}}
        \\]
    );
    try fsops.writeFile(io, try std.fs.path.join(a, &.{ base, "stars.json" }),
        \\[
        \\ {"starredAt":"2020-05-01T00:00:00Z","node":{"nameWithOwner":"owner/repo","url":"https://github.com/owner/repo","description":"Starred repo"}}
        \\]
    );
    var run = Run{ .a = a, .io = io, .platform = .github };
    const unit = ManifestUnit{
        .platform = "github",
        .kind = "dir",
        .name = "tester",
        .path = "archives/github/tester",
        .sha256 = "",
        .bytes = 0,
        .file_count = 0,
        .source_path = "",
    };
    try processGithub(&run, tmp, &.{unit});
    try std.testing.expectEqual(@as(usize, 7), run.records.items.len);
    var saw_gist = false;
    var saw_star = false;
    var saw_code = false;
    for (run.records.items) |rec| {
        if (std.mem.indexOf(u8, rec.text, "console.log") != null) saw_code = true;
        if (std.mem.eql(u8, rec.kind, "gist")) {
            saw_gist = true;
            try std.testing.expectEqualStrings("Notes", rec.title);
            try std.testing.expectEqualStrings("# Hello\n\nMore", rec.text);
        }
        if (std.mem.eql(u8, rec.kind, "gist_comment")) {
            try std.testing.expectEqualStrings("https://gist.github.com/abc#gistcomment-42", rec.url);
        }
        if (std.mem.eql(u8, rec.kind, "star")) {
            saw_star = true;
            try std.testing.expectEqualStrings("owner/repo", rec.title);
            try std.testing.expectEqualStrings("Starred repo", rec.text);
            try std.testing.expectEqualStrings("2020-05-01T00:00:00Z", rec.time);
            try std.testing.expectEqualStrings("https://github.com/owner/repo", rec.url);
        }
    }
    try std.testing.expect(saw_gist);
    try std.testing.expect(saw_star);
    try std.testing.expect(!saw_code);
}

