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
    \\An action is required: `import`, `export`, `verify`, or `list`.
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
    \\
;

pub fn withError(a: std.mem.Allocator, message: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, "{s}\nERROR: {s}\n", .{ usage, message });
}
