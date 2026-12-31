// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const zipread = @import("zipread.zig");

pub const Platform = enum {
    twitter,
    facebook,
    instagram,
    linkedin,
    medium,
    google,
    youtube,
    path_site,
    periscope,
    slack,
    whatsapp,
    stackoverflow,
    lastfm,
    delicious,
    piktochart,
    wire,
    browser,
    github,
    x,

    pub fn name(self: Platform) []const u8 {
        return switch (self) {
            .path_site => "path",
            else => @tagName(self),
        };
    }
};

pub fn fromName(text: []const u8) ?Platform {
    inline for (@typeInfo(Platform).@"enum".field_names) |field_name| {
        const value: Platform = @field(Platform, field_name);
        if (std.mem.eql(u8, text, value.name())) return value;
    }
    return null;
}

pub fn isZipName(name: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(name, ".zip");
}

pub fn hasComponent(path: []const u8, component: []const u8) bool {
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |part| {
        if (std.ascii.eqlIgnoreCase(part, component)) return true;
    }
    return false;
}

pub const DirUnit = struct {
    platform: Platform,
    name: []const u8,
};

fn baseLower(a: std.mem.Allocator, path: []const u8) []const u8 {
    return std.ascii.allocLowerString(a, std.fs.path.basename(path)) catch std.fs.path.basename(path);
}

/// Recognize a directory that is itself one export unit (a platform folder, an extracted archive, or a Jumbo privacy export).
pub fn classifyDir(a: std.mem.Allocator, path: []const u8) ?DirUnit {
    const base = baseLower(a, path);
    const lower_path = std.ascii.allocLowerString(a, path) catch path;
    if (std.mem.indexOf(u8, lower_path, "photo exports") != null) return null;
    if (std.mem.indexOf(u8, lower_path, "jumboprivacy/documents/twitter") != null) return .{ .platform = .twitter, .name = "jumbo-twitter" };
    if (std.mem.indexOf(u8, lower_path, "jumboprivacy/documents/facebook") != null) return .{ .platform = .facebook, .name = "jumbo-facebook" };
    if (std.mem.startsWith(u8, base, "medium-export-") or std.mem.startsWith(u8, base, "medium-subscriber-export-")) return .{ .platform = .medium, .name = base };
    if (std.mem.eql(u8, base, "notes")) {
        if (std.fs.path.dirname(path)) |parent| {
            if (std.ascii.eqlIgnoreCase(std.fs.path.basename(parent), "facebook")) return .{ .platform = .facebook, .name = "facebook-notes" };
        }
    }
    const units = [_]struct { base: []const u8, platform: Platform }{
        .{ .base = "twitter", .platform = .twitter },
        .{ .base = "facebook", .platform = .facebook },
        .{ .base = "instagram", .platform = .instagram },
        .{ .base = "linkedin export", .platform = .linkedin },
        .{ .base = "linkedin", .platform = .linkedin },
        .{ .base = "medium", .platform = .medium },
        .{ .base = "path", .platform = .path_site },
        .{ .base = "periscope", .platform = .periscope },
        .{ .base = "slack", .platform = .slack },
        .{ .base = "whatsapp", .platform = .whatsapp },
        .{ .base = "stack overflow", .platform = .stackoverflow },
        .{ .base = "last.fm", .platform = .lastfm },
        .{ .base = "delicious", .platform = .delicious },
        .{ .base = "piktochart", .platform = .piktochart },
        .{ .base = "wire", .platform = .wire },
    };
    for (units) |u| {
        if (std.mem.eql(u8, base, u.base)) return .{ .platform = u.platform, .name = std.fs.path.basename(path) };
    }
    return null;
}

/// Recognize an individual archive file by its path and name.
pub fn classifyFile(a: std.mem.Allocator, path: []const u8) ?Platform {
    const base = baseLower(a, path);
    const lower_path = std.ascii.allocLowerString(a, path) catch path;
    const ext = std.fs.path.extension(base);
    if (std.mem.eql(u8, base, ".ds_store")) return null;

    if (std.mem.startsWith(u8, base, "takeout-") and std.mem.eql(u8, ext, ".zip")) return null; // classified by zip contents
    if (std.mem.startsWith(u8, base, "twitter-") and std.mem.eql(u8, ext, ".zip")) return .twitter;
    if (std.mem.startsWith(u8, base, "twitter export") and std.mem.eql(u8, ext, ".zip")) return .twitter;
    if (hasComponent(path, "Twitter") and (std.mem.eql(u8, ext, ".zip") or std.mem.eql(u8, ext, ".csv") or std.mem.eql(u8, ext, ".pdf"))) return .twitter;

    if (std.mem.eql(u8, base, "facebook-balupton.zip")) return .facebook;
    if (hasComponent(path, "Facebook") and std.mem.eql(u8, ext, ".zip")) return .facebook;

    if (std.mem.startsWith(u8, base, "balupton_") and std.mem.eql(u8, ext, ".zip")) return .instagram;
    if (hasComponent(path, "Instagram") and std.mem.eql(u8, ext, ".zip")) return .instagram;

    if (hasComponent(path, "LinkedIn Export") and (std.mem.eql(u8, ext, ".zip") or std.mem.eql(u8, ext, ".pdf") or std.mem.eql(u8, ext, ".webarchive"))) return .linkedin;

    if ((std.mem.startsWith(u8, base, "medium-export") or std.mem.startsWith(u8, base, "medium-subscriber-export")) and std.mem.eql(u8, ext, ".zip")) return .medium;
    if (hasComponent(path, "Medium") and std.mem.eql(u8, ext, ".zip")) return .medium;

    if (std.mem.indexOf(u8, base, "slack export") != null and std.mem.eql(u8, ext, ".zip")) return .slack;
    if (hasComponent(path, "Slack") and (std.mem.eql(u8, ext, ".zip") or std.mem.eql(u8, ext, ".html"))) return .slack;

    if (hasComponent(path, "WhatsApp") and std.mem.eql(u8, ext, ".zip")) return .whatsapp;
    if ((std.mem.startsWith(u8, base, "whatsapp chat") or std.mem.startsWith(u8, base, "whatsapp - ")) and std.mem.eql(u8, ext, ".zip")) return .whatsapp;

    if (hasComponent(path, "Path") and std.mem.eql(u8, ext, ".zip")) return .path_site;
    if (hasComponent(path, "Periscope") and std.mem.eql(u8, ext, ".json")) return .periscope;
    if (hasComponent(path, "Stack Overflow") and std.mem.eql(u8, ext, ".pdf")) return .stackoverflow;
    if (hasComponent(path, "Last.fm") and (std.mem.eql(u8, ext, ".png") or std.mem.eql(u8, ext, ".jpg"))) return .lastfm;
    if (hasComponent(path, "Delicious") and std.mem.eql(u8, ext, ".html")) return .delicious;
    if (hasComponent(path, "Piktochart") and std.mem.eql(u8, ext, ".zip")) return .piktochart;
    if (hasComponent(path, "Wire") and (std.mem.endsWith(u8, base, ".wbu") or std.mem.endsWith(u8, base, ".ios_wbu") or std.mem.endsWith(u8, base, ".desktop_wbu"))) return .wire;

    if (std.mem.indexOf(u8, lower_path, "/google takeout/") != null and std.mem.eql(u8, ext, ".zip") and std.mem.startsWith(u8, base, "takeout-")) return null;
    return null;
}

/// Classify a Google Takeout zip by its member services. Mail-only takeouts return null; YouTube-only takeouts return youtube; other account takeouts return google.
pub fn classifyTakeout(members: []const zipread.Member) ?Platform {
    var has_service = false;
    var has_social = false;
    var has_youtube = false;
    var has_other_service = false;
    var has_non_mail = false;
    const social_services = [_][]const u8{ "YouTube", "YouTube and YouTube Music", "Google Photos", "Hangouts", "Blogger", "Google+", "Google Groups" };
    for (members) |m| {
        if (!std.mem.startsWith(u8, m.name, "Takeout/")) continue;
        const rest = m.name["Takeout/".len..];
        if (rest.len == 0) continue;
        const end = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
        const service = rest[0..end];
        if (std.mem.endsWith(u8, service, ".html")) continue;
        has_service = true;
        if (!std.mem.eql(u8, service, "Mail")) has_non_mail = true;
        var is_youtube = false;
        for (social_services) |name| {
            if (std.mem.eql(u8, service, name)) {
                has_social = true;
                if (std.mem.startsWith(u8, service, "YouTube")) is_youtube = true;
            }
        }
        if (is_youtube) {
            has_youtube = true;
        } else {
            has_other_service = true;
        }
    }
    if (has_youtube and !has_other_service) return .youtube;
    if (has_social) return .google;
    if (!has_service or !has_non_mail) return null;
    return .google;
}

test "classify known platform archives" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqual(Platform.twitter, classifyFile(a, "/Volumes/Faro/Documents2/Twitter/twitter-2020-07-08-abc.zip").?);
    try std.testing.expectEqual(Platform.twitter, classifyFile(a, "/Volumes/Faro/Documents3/twitter-2023-10-23-abc.zip").?);
    try std.testing.expectEqual(Platform.instagram, classifyFile(a, "/Volumes/Faro/Documents2/Instagram/balupton_20210116.zip").?);
    try std.testing.expectEqual(Platform.medium, classifyFile(a, "/Users/x/Downloads/medium-export-71c.zip").?);
    try std.testing.expectEqual(Platform.slack, classifyFile(a, "/Volumes/Faro/Documents3/VegTech Slack export Jul 14 2016 - May 9 2025.zip").?);
    try std.testing.expect(classifyFile(a, "/Volumes/Faro/Documents2/Google/Google Takeout/takeout-20210116T105912Z-001.zip") == null);
    try std.testing.expect(classifyDir(a, "/Volumes/Faro/Documents2/Twitter") != null);
    try std.testing.expectEqualStrings("jumbo-twitter", classifyDir(a, "/Users/x/Library/Mobile Documents/iCloud~com~jumboprivacy/Documents/twitter").?.name);
    try std.testing.expectEqualStrings("facebook-notes", classifyDir(a, "/Volumes/Faro/Documents2/Facebook/notes").?.name);
}
