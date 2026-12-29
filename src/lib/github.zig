// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" BASIS, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");
const fsops = @import("fsops.zig");
const import_mod = @import("import.zig");

pub const Cmd = struct {
    ok: bool,
    stdout: []const u8,
    stderr: []const u8,
};

fn writeOut(io: std.Io, text: []const u8) void {
    std.Io.File.stdout().writeStreamingAll(io, text) catch {};
}

fn writeErr(io: std.Io, text: []const u8) void {
    std.Io.File.stderr().writeStreamingAll(io, text) catch {};
}

fn writeFmt(io: std.Io, comptime fmt: []const u8, args: anytype) void {
    const a = std.heap.page_allocator;
    const text = std.fmt.allocPrint(a, fmt, args) catch return;
    defer a.free(text);
    writeOut(io, text);
}

fn writeFmtErr(io: std.Io, comptime fmt: []const u8, args: anytype) void {
    const a = std.heap.page_allocator;
    const text = std.fmt.allocPrint(a, fmt, args) catch return;
    defer a.free(text);
    writeErr(io, text);
}

fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}

fn runCmd(a: std.mem.Allocator, io: std.Io, argv: []const []const u8) !Cmd {
    const res = std.process.run(a, io, .{
        .argv = argv,
        .stdout_limit = .limited(512 * 1024 * 1024),
        .stderr_limit = .limited(8 * 1024 * 1024),
    }) catch |err| {
        return .{ .ok = false, .stdout = "", .stderr = @errorName(err) };
    };
    return .{ .ok = res.term.success(), .stdout = res.stdout, .stderr = res.stderr };
}

const Connection = struct {
    field: []const u8,
    file: []const u8,
    label: []const u8,
    require_author: bool,
    from_edges: bool = false,
    query: []const u8,
};

const connections = [_]Connection{
    .{
        .field = "gists",
        .file = "gists.json",
        .label = "gists",
        .require_author = false,
        .query =
        \\query($endCursor: String) {
        \\  viewer {
        \\    gists(first: 100, after: $endCursor) {
        \\      pageInfo { hasNextPage endCursor }
        \\      nodes {
        \\        id
        \\        name
        \\        description
        \\        url
        \\        createdAt
        \\        updatedAt
        \\        isPublic
        \\        files {
        \\          name
        \\          text
        \\          size
        \\          extension
        \\          isImage
        \\          isTruncated
        \\          language { name }
        \\        }
        \\      }
        \\    }
        \\  }
        \\}
        ,
    },
    .{
        .field = "gistComments",
        .file = "gist_comments.json",
        .label = "gist comments",
        .require_author = true,
        .query =
        \\query($endCursor: String) {
        \\  viewer {
        \\    gistComments(first: 100, after: $endCursor) {
        \\      pageInfo { hasNextPage endCursor }
        \\      nodes {
        \\        id
        \\        databaseId
        \\        body
        \\        createdAt
        \\        updatedAt
        \\        author { login }
        \\        gist { name description url }
        \\      }
        \\    }
        \\  }
        \\}
        ,
    },
    .{
        .field = "issues",
        .file = "issues.json",
        .label = "issues",
        .require_author = true,
        .query =
        \\query($endCursor: String) {
        \\  viewer {
        \\    issues(first: 100, after: $endCursor) {
        \\      pageInfo { hasNextPage endCursor }
        \\      nodes {
        \\        number
        \\        title
        \\        body
        \\        state
        \\        url
        \\        createdAt
        \\        updatedAt
        \\        closedAt
        \\        author { login }
        \\        repository { nameWithOwner url }
        \\        labels(first: 100) { nodes { name } }
        \\      }
        \\    }
        \\  }
        \\}
        ,
    },
    .{
        .field = "issueComments",
        .file = "issue_comments.json",
        .label = "issue comments",
        .require_author = true,
        .query =
        \\query($endCursor: String) {
        \\  viewer {
        \\    issueComments(first: 100, after: $endCursor) {
        \\      pageInfo { hasNextPage endCursor }
        \\      nodes {
        \\        id
        \\        url
        \\        body
        \\        createdAt
        \\        updatedAt
        \\        author { login }
        \\        issue {
        \\          number
        \\          title
        \\          url
        \\          repository { nameWithOwner url }
        \\        }
        \\      }
        \\    }
        \\  }
        \\}
        ,
    },
    .{
        .field = "repositoryDiscussions",
        .file = "discussions.json",
        .label = "discussions",
        .require_author = true,
        .query =
        \\query($endCursor: String) {
        \\  viewer {
        \\    repositoryDiscussions(first: 100, after: $endCursor) {
        \\      pageInfo { hasNextPage endCursor }
        \\      nodes {
        \\        number
        \\        title
        \\        body
        \\        url
        \\        createdAt
        \\        updatedAt
        \\        author { login }
        \\        repository { nameWithOwner url }
        \\        category { name }
        \\      }
        \\    }
        \\  }
        \\}
        ,
    },
    .{
        .field = "repositoryDiscussionComments",
        .file = "discussion_comments.json",
        .label = "discussion comments",
        .require_author = true,
        .query =
        \\query($endCursor: String) {
        \\  viewer {
        \\    repositoryDiscussionComments(first: 100, after: $endCursor) {
        \\      pageInfo { hasNextPage endCursor }
        \\      nodes {
        \\        id
        \\        url
        \\        body
        \\        createdAt
        \\        updatedAt
        \\        author { login }
        \\        replyTo { id url author { login } }
        \\        discussion {
        \\          number
        \\          title
        \\          url
        \\          repository { nameWithOwner url }
        \\        }
        \\      }
        \\    }
        \\  }
        \\}
        ,
    },
    .{
        .field = "starredRepositories",
        .file = "stars.json",
        .label = "stars",
        .require_author = false,
        .from_edges = true,
        .query =
        \\query($endCursor: String) {
        \\  viewer {
        \\    starredRepositories(first: 100, after: $endCursor, orderBy: {field: STARRED_AT, direction: DESC}) {
        \\      pageInfo { hasNextPage endCursor }
        \\      edges {
        \\        starredAt
        \\        node {
        \\          nameWithOwner
        \\          url
        \\          description
        \\          homepageUrl
        \\          isPrivate
        \\          primaryLanguage { name }
        \\          stargazerCount
        \\          forkCount
        \\        }
        \\      }
        \\    }
        \\  }
        \\}
        ,
    },
};

fn parseJson(a: std.mem.Allocator, bytes: []const u8) ?std.json.Value {
    const parsed = std.json.parseFromSlice(std.json.Value, a, bytes, .{}) catch return null;
    return parsed.value;
}

fn filterAuthored(a: std.mem.Allocator, nodes: []const std.json.Value, login: []const u8) ![]std.json.Value {
    var out: std.ArrayList(std.json.Value) = .empty;
    for (nodes) |node| {
        if (node != .object) continue;
        const author_val = node.object.get("author") orelse continue;
        if (author_val != .object) continue;
        const login_val = author_val.object.get("login") orelse continue;
        if (login_val != .string) continue;
        if (std.ascii.eqlIgnoreCase(login_val.string, login)) try out.append(a, node);
    }
    return out.toOwnedSlice(a);
}

fn fetchConnection(a: std.mem.Allocator, io: std.Io, conn: Connection, login: []const u8) !?[]std.json.Value {
    const query_arg = try std.fmt.allocPrint(a, "query={s}", .{conn.query});
    const c = try runCmd(a, io, &.{ "gh", "api", "graphql", "--paginate", "--slurp", "-f", query_arg });
    if (!c.ok) {
        writeFmtErr(io, "FAILED GitHub {s}: {s}\n", .{ conn.label, trim(c.stderr) });
        return null;
    }
    const pages = parseJson(a, c.stdout) orelse {
        writeFmtErr(io, "FAILED GitHub {s}: invalid GraphQL response\n", .{conn.label});
        return null;
    };
    if (pages != .array) {
        writeFmtErr(io, "FAILED GitHub {s}: unexpected GraphQL response\n", .{conn.label});
        return null;
    }
    var nodes: std.ArrayList(std.json.Value) = .empty;
    for (pages.array.items) |page| {
        if (page != .object) continue;
        if (page.object.get("errors")) |errs| {
            if (errs != .array or errs.array.items.len > 0) {
                writeFmtErr(io, "FAILED GitHub {s}: GraphQL errors returned\n", .{conn.label});
                return null;
            }
        }
        const data_val = page.object.get("data") orelse continue;
        if (data_val != .object) continue;
        const viewer_val = data_val.object.get("viewer") orelse continue;
        if (viewer_val != .object) continue;
        const conn_val = viewer_val.object.get(conn.field) orelse continue;
        if (conn_val != .object) continue;
        if (conn.from_edges) {
            const edges_val = conn_val.object.get("edges") orelse continue;
            if (edges_val != .array) continue;
            for (edges_val.array.items) |edge| try nodes.append(a, edge);
        } else {
            const nodes_val = conn_val.object.get("nodes") orelse continue;
            if (nodes_val != .array) continue;
            for (nodes_val.array.items) |node| try nodes.append(a, node);
        }
    }
    const raw = try nodes.toOwnedSlice(a);
    if (!conn.require_author) return raw;
    return try filterAuthored(a, raw, login);
}

pub fn isTextGistFileName(name: []const u8) bool {
    const ext = std.fs.path.extension(name);
    if (ext.len <= 1) return false;
    const bare = ext[1..];
    const allowed = [_][]const u8{ "md", "markdown", "mdown", "mkd", "mdx", "txt", "text" };
    for (allowed) |wanted| {
        if (std.ascii.eqlIgnoreCase(bare, wanted)) return true;
    }
    return false;
}

fn getLogin(a: std.mem.Allocator, io: std.Io) !?[]const u8 {
    const c = try runCmd(a, io, &.{ "gh", "api", "user", "--jq", ".login" });
    if (!c.ok) {
        writeFmtErr(io, "FAILED to resolve the GitHub account: {s}\n", .{trim(c.stderr)});
        return null;
    }
    const login = trim(c.stdout);
    if (login.len == 0) {
        writeFmtErr(io, "FAILED to resolve the GitHub account: empty login\n", .{});
        return null;
    }
    return try a.dupe(u8, login);
}

/// Archive the authenticated user's GitHub gists, issues, discussions and authored comments into <output>/archives/github/<login>/.
pub fn archiveAll(a: std.mem.Allocator, io: std.Io, output_raw: []const u8, dry_run: bool) !u8 {
    const output = try fsops.resolveReal(a, io, output_raw);
    const login = (try getLogin(a, io)) orelse {
        writeErr(io, "Install the GitHub CLI (gh) and run `gh auth login`.\n");
        return 1;
    };
    const rel_dir = try std.fmt.allocPrint(a, "archives/github/{s}", .{login});
    const abs_dir = try std.fs.path.join(a, &.{ output, rel_dir });
    if (dry_run) {
        writeFmt(io, "would archive github [{s}] into {s}\n", .{ login, abs_dir });
        return 0;
    }
    var fetched: [connections.len]?[]std.json.Value = undefined;
    for (0..connections.len) |i| fetched[i] = null;
    var failed = false;
    for (connections, 0..) |conn, i| {
        fetched[i] = try fetchConnection(a, io, conn, login);
        if (fetched[i] == null) failed = true;
    }
    if (failed) return 1;

    try fsops.deletePath(a, io, abs_dir);
    try fsops.ensureDir(io, abs_dir);
    const profile = try std.json.Stringify.valueAlloc(a, .{ .login = login }, .{ .whitespace = .indent_2 });
    try fsops.writeFile(io, try std.fs.path.join(a, &.{ abs_dir, "profile.json" }), profile);
    for (connections, 0..) |conn, i| {
        const body = try std.json.Stringify.valueAlloc(a, fetched[i].?, .{});
        try fsops.writeFile(io, try std.fs.path.join(a, &.{ abs_dir, conn.file }), body);
    }
    const hash = try fsops.unitHash(a, io, abs_dir, true);
    var units: std.ArrayList(import_mod.ManifestUnit) = .empty;
    const existing = try import_mod.loadManifest(a, io, output);
    for (existing) |u| try units.append(a, u);
    const unit = import_mod.ManifestUnit{
        .platform = "github",
        .kind = "dir",
        .name = login,
        .path = rel_dir,
        .sha256 = hash.hex,
        .content_fingerprint = null,
        .bytes = hash.bytes,
        .file_count = hash.file_count,
        .source_path = try std.fmt.allocPrint(a, "github.com/{s}", .{login}),
    };
    var replaced = false;
    for (units.items) |*u| {
        if (std.mem.eql(u8, u.platform, "github") and std.mem.eql(u8, u.name, login)) {
            u.* = unit;
            replaced = true;
            break;
        }
    }
    if (!replaced) try units.append(a, unit);
    try import_mod.writeManifest(a, io, output, units.items);
    var total: u64 = 0;
    for (connections, 0..) |conn, i| {
        const n: u64 = fetched[i].?.len;
        total += n;
        writeFmt(io, "  {s}: {d}\n", .{ conn.label, n });
    }
    writeFmt(io, "archived github [{s}]: {d} items, {d} files, {d} bytes\n", .{ login, total, hash.file_count, hash.bytes });
    return 0;
}

test "isTextGistFileName allows markdown and text files only" {
    try std.testing.expect(isTextGistFileName("notes.md"));
    try std.testing.expect(isTextGistFileName("README.MARKDOWN"));
    try std.testing.expect(isTextGistFileName("draft.txt"));
    try std.testing.expect(isTextGistFileName("copy.mdx"));
    try std.testing.expect(!isTextGistFileName("script.js"));
    try std.testing.expect(!isTextGistFileName("data.json"));
    try std.testing.expect(!isTextGistFileName("Makefile"));
    try std.testing.expect(!isTextGistFileName("notes"));
}

test "filterAuthored keeps only nodes authored by the viewer" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const parsed = parseJson(a,
        \\[{"author":{"login":"tester"}},{"author":{"login":"someone"}},{"author":null},{"author":{"login":"Tester"}}]
    ).?;
    const out = try filterAuthored(a, parsed.array.items, "tester");
    try std.testing.expectEqual(@as(usize, 2), out.len);
}
