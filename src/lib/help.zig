// Unless explicitly acquired and licensed from Licensor under another
// license, the contents of this file are subject to the Reciprocal Public
// License ("RPL") Version 1.5, or subsequent versions as allowed by the RPL,
// and You may not copy or use this file in either source code or executable
// form, except in compliance with the terms and conditions of the RPL.
//
// All software distributed under the RPL is provided strictly on an "AS IS" basis, WITHOUT WARRANTY OF ANY KIND. See LICENSE.md (RPL-1.5).

const std = @import("std");

pub const usage =
    \\ABOUT:
    \\Find, relocate, deduplicate, verify, and export social media archives into a single parent directory.
    \\
    \\USAGE:
    \\`social-export <action> [...arguments] [...options]`
    \\An action is required: `import`, `export`, `verify`, `list`, `browser`, `github`, or `x`.
    \\
    \\OPTIONS:
    \\--help | -h | help
    \\    Show this help information.
    \\--version | -V | version
    \\    Print the `social-export` version.
    \\--output=<dir>
    \\    Write generated files into this directory (default: `~/Social`).
    \\--dry | --dry-run
    \\    Report without writing or moving.
    \\--platform=<id>
    \\    Limit import or export to one platform.
    \\--prune-browser
    \\    With the `browser` action, after a successful archive and export, prune live browser history
    \\    and reading-list entries older than 30 days. Bookmarks are never pruned.
    \\--prune-browser-days=<n>
    \\    Age threshold in days for `--prune-browser` (default: 30).
    \\
    \\ACTIONS:
    \\& import [paths...]
    \\    Scan each path for recognized social media archives and relocate canonical units.
    \\    A path may be a file, an archive directory, or a directory tree to scan.
    \\    Canonical archives move to `<output>/archives/<platform>/`.
    \\    Duplicates move to `<output>/duplicates/<platform>/` and are listed in `duplicates.json`.
    \\    Exact copies are verified with SHA-256 before the move.
    \\    When no paths are given, scans the default roots `~/Downloads`, `~/Documents`, and `~/Desktop`.
    \\& export
    \\    Build consistent data under `<output>/<platform>/`: `index.json`, `records.jsonl`, `summary.md`.
    \\& verify
    \\    Recompute hashes for every manifest and duplicate unit and report mismatches.
    \\& list
    \\    Print manifest units and duplicates as JSONL.
    \\& browser
    \\    Archive local browser profiles (Safari, Chrome, Brave, Vivaldi, Edge, Firefox, Waterfox, Tor Browser)
    \\    into `<output>/archives/browser/<browser>/<profile>/` and export `<output>/browser/` records:
    \\    `history`, `bookmark`, and `reading_list`.
    \\    With `--prune-browser`, after archival and export, delete live browser history and reading-list
    \\    entries older than 30 days (`--prune-browser-days=<n>` changes that). Bookmarks are never pruned.
    \\    Safari reading lists live inside Bookmarks.plist next to the bookmarks and are not pruned.
    \\& github
    \\    Archive the authenticated user's GitHub gists, issues, discussions, authored comments,
    \\    and starred repositories into `<output>/archives/github/<login>/` using the GitHub
    \\    CLI (`gh`) and export `<output>/github/` records: `gist`, `gist_comment`, `issue`,
    \\    `issue_comment`, `discussion`, `discussion_comment`, and `star`. Only content
    \\    authored by the signed-in user is archived. Gists that contain only Markdown/text
    \\    files export as `gist` records; gists with code files are skipped.
    \\& x <snapshot.json> [...]
    \\    Import X list and bookmark snapshot JSON files into `<output>/archives/x/<unit>/snapshot.json`
    \\    and export `<output>/x/` records: `list_tweet` and `bookmark`. Each file carries
    \\    `kind` (`list` or `bookmarks`), `name` or `list` for lists, optional `account`, `list_id`,
    \\    `fetched_at`, and `items` objects with `id`, `handle`, `href`, and `text`. The capture is
    \\    produced outside this tool (a logged-in browser sweep); social-export owns the archive copy,
    \\    manifest hash, per-stream latest replacement, and export.
    \\
    \\EXIT STATUSES:
    \\[0]  success
    \\[1]  runtime failure
    \\[2]  usage error
    \\
    \\EXAMPLES:
    \\`social-export import ~/Downloads`
    \\`social-export export`
    \\`social-export verify`
    \\`social-export github`
    \\
;

pub fn withError(a: std.mem.Allocator, message: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, "{s}\nERROR: {s}\n", .{ usage, message });
}
