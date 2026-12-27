// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const builtin = @import("builtin");

pub const Os = enum { macos, linux, windows };

pub fn currentOs() Os {
    return switch (builtin.os.tag) {
        .windows => .windows,
        .macos => .macos,
        else => .linux,
    };
}

pub fn homeDir(env: *const std.process.Environ.Map) ?[]const u8 {
    const first = if (builtin.os.tag == .windows) "USERPROFILE" else "HOME";
    const second = if (builtin.os.tag == .windows) "HOME" else "USERPROFILE";
    if (env.get(first)) |v| if (v.len > 0) return v;
    if (env.get(second)) |v| if (v.len > 0) return v;
    return null;
}

pub fn join(a: std.mem.Allocator, parts: []const []const u8) ![]const u8 {
    return std.fs.path.join(a, parts);
}

test "homeDir reads the platform variable and falls back" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var env = std.process.Environ.Map.init(a);
    try env.put("HOME", "/home/tester");
    try env.put("USERPROFILE", "C:\\Users\\Tester");
    const home = homeDir(&env).?;
    if (builtin.os.tag == .windows) {
        try std.testing.expectEqualStrings("C:\\Users\\Tester", home);
    } else {
        try std.testing.expectEqualStrings("/home/tester", home);
    }
}
