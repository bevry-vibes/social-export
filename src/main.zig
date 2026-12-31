// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const build_options = @import("build_options");
const browser_mod = @import("lib/browser.zig");
const detect = @import("lib/detect.zig");
const export_mod = @import("lib/export.zig");
const github_mod = @import("lib/github.zig");
const help = @import("lib/help.zig");
const import_mod = @import("lib/import.zig");
const platform_mod = @import("lib/platform.zig");
const x_mod = @import("lib/x.zig");

fn writeOut(io: std.Io, text: []const u8) void {
    std.Io.File.stdout().writeStreamingAll(io, text) catch {};
}

fn writeErr(io: std.Io, text: []const u8) void {
    std.Io.File.stderr().writeStreamingAll(io, text) catch {};
}

fn writeFmtOut(io: std.Io, comptime fmt: []const u8, args: anytype) void {
    const a = std.heap.page_allocator;
    const text = std.fmt.allocPrint(a, fmt, args) catch return;
    defer a.free(text);
    writeOut(io, text);
}

pub fn main(init: std.process.Init) u8 {
    return mainInner(init) catch |err| {
        writeErr(init.io, @errorName(err));
        writeErr(init.io, "\n");
        return 1;
    };
}

fn mainInner(init: std.process.Init) !u8 {
    const a = init.arena.allocator();
    const io = init.io;
    const env = init.environ_map;
    var args = std.process.Args.Iterator.initAllocator(init.minimal.args, a) catch return 1;
    defer args.deinit();
    _ = args.skip();
    var positional: std.ArrayList([]const u8) = .empty;
    while (args.next()) |arg| try positional.append(a, arg);

    for (positional.items) |arg| {
        if (std.mem.eql(u8, arg, "--version") or std.mem.eql(u8, arg, "-V") or std.mem.eql(u8, arg, "version")) {
            writeOut(io, build_options.version);
            writeOut(io, "\n");
            return 0;
        }
    }
    for (positional.items) |arg| {
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "help")) {
            writeOut(io, help.usage);
            return 0;
        }
    }

    var output: []const u8 = "";
    var dry_run = false;
    var platform_filter: ?detect.Platform = null;
    var prune_browser = false;
    var prune_days: i64 = browser_mod.default_prune_days;
    var action_args: std.ArrayList([]const u8) = .empty;
    for (positional.items) |arg| {
        if (std.mem.eql(u8, arg, "--dry") or std.mem.eql(u8, arg, "--dry-run")) {
            dry_run = true;
        } else if (std.mem.eql(u8, arg, "--no-dry")) {
            dry_run = false;
        } else if (std.mem.eql(u8, arg, "--prune-browser")) {
            prune_browser = true;
        } else if (std.mem.eql(u8, arg, "--no-prune-browser")) {
            prune_browser = false;
        } else if (std.mem.startsWith(u8, arg, "--prune-browser-days=")) {
            const value = arg["--prune-browser-days=".len..];
            prune_days = std.fmt.parseInt(i64, value, 10) catch 0;
            if (prune_days <= 0) {
                writeOut(io, try help.withError(a, try std.fmt.allocPrint(a, "invalid --prune-browser-days value: {s}", .{value})));
                return 2;
            }
        } else if (std.mem.startsWith(u8, arg, "--output=")) {
            output = arg["--output=".len..];
        } else if (std.mem.startsWith(u8, arg, "--platform=")) {
            const value = arg["--platform=".len..];
            platform_filter = detect.fromName(value) orelse {
                writeOut(io, try help.withError(a, try std.fmt.allocPrint(a, "invalid --platform value: {s}", .{value})));
                return 2;
            };
        } else if (std.mem.startsWith(u8, arg, "-")) {
            writeOut(io, try help.withError(a, try std.fmt.allocPrint(a, "unrecognised argument: {s}", .{arg})));
            return 2;
        } else {
            try action_args.append(a, arg);
        }
    }
    const argv = action_args.items;
    if (argv.len == 0) {
        writeOut(io, try help.withError(a, "missing action: use `import`, `export`, `verify`, `list`, `browser`, `github`, or `x`"));
        return 2;
    }
    const home = platform_mod.homeDir(env) orelse {
        writeErr(io, "the home directory is not set\n");
        return 1;
    };
    if (output.len == 0) output = try std.fs.path.join(a, &.{ home, "Social" });
    const action = argv[0];
    if (std.mem.eql(u8, action, "import")) {
        return try import_mod.runImport(a, io, env, home, output, argv[1..], dry_run, platform_filter);
    } else if (std.mem.eql(u8, action, "export")) {
        if (argv.len > 1) {
            writeOut(io, try help.withError(a, "export takes no positional arguments"));
            return 2;
        }
        return try export_mod.runExport(a, io, output, platform_filter);
    } else if (std.mem.eql(u8, action, "verify")) {
        if (argv.len > 1) {
            writeOut(io, try help.withError(a, "verify takes no positional arguments"));
            return 2;
        }
        return try import_mod.runVerify(a, io, output);
    } else if (std.mem.eql(u8, action, "browser")) {
        if (argv.len > 1) {
            writeOut(io, try help.withError(a, "browser takes no positional arguments"));
            return 2;
        }
        const profiles = try browser_mod.discover(a, io, home);
        writeFmtOut(io, "browser profiles: {d}\n", .{profiles.len});
        if (profiles.len == 0) {
            writeErr(io, "no supported browser profiles found on this machine\n");
            return 0;
        }
        const rc_arch = try browser_mod.archiveProfiles(a, io, output, profiles, dry_run);
        if (dry_run) {
            if (prune_browser) _ = try browser_mod.pruneProfiles(a, io, profiles, prune_days, true);
            return rc_arch;
        }
        const rc_exp = try export_mod.runExport(a, io, output, null);
        if (prune_browser) {
            const rc_prune = try browser_mod.pruneProfiles(a, io, profiles, prune_days, false);
            if (rc_prune != 0) return rc_prune;
        } else {
            writeFmtOut(io, "browser prune is off: pass --prune-browser to remove live browser history and reading-list items older than {d} days (bookmarks are never pruned)\n", .{prune_days});
        }
        return if (rc_arch == 0 and rc_exp == 0) 0 else 1;
    } else if (std.mem.eql(u8, action, "github")) {
        if (argv.len > 1) {
            writeOut(io, try help.withError(a, "github takes no positional arguments"));
            return 2;
        }
        const rc_arch = try github_mod.archiveAll(a, io, output, dry_run);
        if (dry_run) return rc_arch;
        const rc_exp = try export_mod.runExport(a, io, output, platform_filter);
        return if (rc_arch == 0 and rc_exp == 0) 0 else 1;
    } else if (std.mem.eql(u8, action, "x")) {
        if (argv.len < 2) {
            writeOut(io, try help.withError(a, "x requires at least one snapshot JSON path"));
            return 2;
        }
        const rc_arch = try x_mod.archiveFiles(a, io, output, argv[1..], dry_run, true);
        if (dry_run) return rc_arch;
        const rc_exp = try export_mod.runExport(a, io, output, platform_filter);
        return if (rc_arch == 0 and rc_exp == 0) 0 else 1;
    } else if (std.mem.eql(u8, action, "list")) {
        if (argv.len > 1) {
            writeOut(io, try help.withError(a, "list takes no positional arguments"));
            return 2;
        }
        return try import_mod.runList(a, io, output);
    }
    writeOut(io, try help.withError(a, try std.fmt.allocPrint(a, "unrecognised action: {s}", .{action})));
    return 2;
}
