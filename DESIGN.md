* Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-deepseek-deepseekv41flash@local>

# design

## problem and goals

Social media archives are scattered across the home folder, external volumes, downloads folders, and iCloud documents. They contain duplicate copies, overlapping snapshots, archive formats with no shared schema, and direct messages or metadata mixed with public records. The owner needs one local home for these archives and one predictable data shape per platform.

Goals:

- Find archive units on the paths given to `import`.
- Relocate canonical archives to `~/Social/archives/<platform>/` and verify every copy before source removal.
- Keep exact and content duplicates in `~/Social/duplicates/<platform>/` and list them in `duplicates.json`.
- Produce deterministic, greppable, exportable `index.json`, `records.jsonl`, and `summary.md` under `~/Social/<platform>/`.
- Use no network, no API key, and no external tool at runtime.

Non-goals:

- Do not upload or publish personal data.
- Do not delete an archive. Duplicates move to `duplicates/`.
- Do not parse binary media files or decrypt anything.
- Do not replace the existing `twitter-export-relay` site.

## architecture

| component | role |
| --- | --- |
| `src/lib/detect.zig` | Map paths and Takeout zip member lists to a platform and unit kind. |
| `src/lib/fsops.zig` | Hash files and trees, compute content fingerprints, move files, copy cross-volume trees, and list files. |
| `src/lib/zipread.zig` | List and extract zip members with Zig's own zip reader, so `unzip` is not required. |
| `src/lib/csv.zig` | Parse RFC 4180 CSV files for LinkedIn and Google exports. |
| `src/lib/import.zig` | Scan roots, plan canonical and duplicate moves, write the manifest and duplicate register, verify, and list. |
| `src/lib/export.zig` | Parse archives into uniform records and write per-platform data files. |
| `src/lib/browser.zig` | Discover macOS browser profiles, snapshot history and bookmarks into `archives/browser/`, and prune live history and reading-list entries older than 30 days (bookmarks are never pruned). |
| `src/lib/github.zig` | Query the authenticated GitHub CLI (`gh`) GraphQL API for the signed-in user's own gists, issues, discussions, authored comments, and starred repositories, and snapshot them into `archives/github/<login>/`. |
| `src/lib/help.zig` | Print the command help and usage errors. |
| `src/main.zig` | Parse arguments and dispatch `import`, `export`, `verify`, `list`, `browser`, and `github`. |

## import and dedupe rules

- A unit is a file archive or a recognized archive directory. Known platform folders such as `Twitter`, `Facebook`, `Instagram`, `LinkedIn Export`, `Medium`, `Slack`, and `WhatsApp` are directory units. Jumbo privacy folders, extracted Medium exports, and Facebook notes folders are directory units too.
- Unit hash: a file uses SHA-256 over its bytes. A directory uses SHA-256 over sorted lines of relative path, size, and per-file SHA-256. macOS metadata files such as `.DS_Store` and `__MACOSX` are ignored in the tree hash.
- Exact duplicate: the candidate hash matches an existing manifest unit or an earlier candidate in the same run. The copy moves to `duplicates/`. `match` is `exact`.
- Content duplicate: a small dir (up to 64 MiB) and a small zip (up to 16 MiB) produce a content fingerprint over sorted member paths and member SHA-256 values. The extracted Medium export therefore dedupes against its zip without a byte-for-byte match. `match` is `content`.
- Scanning preference: a source under `Documents2` wins over `Downloads`, which wins over `Documents/Archive`, which wins over other paths. Within the same score, files come before directories so a zip wins over its extracted copy.
- Cross-volume move: copy first, hash the destination, then remove the source only when the hash and byte size match. A failed verification removes the incomplete destination and leaves the source in place.
- Every move updates `manifest.json` or `duplicates.json` immediately. The manifests carry no timestamps, so repeated runs produce stable diffs.

## export rules

- `records.jsonl` is the common interface. Each line is one JSON object with `platform`, `export`, `kind`, `id`, `time`, `title`, `text`, `url`, and `sources`.
- Twitter merges tweets by id across all archive snapshots. `sources` lists every snapshot that saw the tweet. A tweet absent from the newest dated snapshot is `deleted`; a tweet seen only in an undated archive is `archive`. Direct messages are not read from tweet archives except where Instagram messages are part of the Instagram archive itself.
- LinkedIn merges CSV rows by kind and full row text across export snapshots. `sources` lists both snapshots when both contain the row.
- Medium merges posts by date and normalized title slug across the old and new exports.
- Google Takeout classification inspects the `Takeout/` service folders. Mail-only takeouts return no platform. YouTube-only takeouts go to `youtube`. General takeouts with social services go to `google`.
- Unsupported or supplementary files remain indexed by the manifest, and their export entry records `supplementary` or `archive` with a file count.

## browser archive and prune rules

- `browser` discovers profiles under `~/Library/`: Safari, Chromium-family (Chrome, Brave, Vivaldi, Edge) profiles with a `History` or `Bookmarks` file, and Firefox-family (Firefox, Waterfox, Tor Browser) profiles with `places.sqlite`. macOS only; other platforms report no profiles.
- Each profile snapshots into `archives/browser/<browser>/<profile>/` as one `browser` manifest unit named `<browser>/<profile>`: `History` + `Bookmarks` (Chromium), `places.sqlite` (Firefox-family), `History.db` + `Bookmarks.xml` (Safari, converted with `plutil -convert xml1`). SQLite snapshots use `VACUUM INTO`; when a running browser locks the database, the file is copied with its `-wal` log and checkpointed with `PRAGMA journal_mode=DELETE`. Runtime tools: `/usr/bin/sqlite3`, `/usr/bin/plutil`, `/bin/cp`.
- `export` reads only the archived snapshots: Chromium `urls` and `Bookmarks` JSON trees, Firefox `moz_places` plus `moz_bookmarks` (the `guid = 'readinglist'` folder is `reading_list`, other folders are `bookmark`), Safari `history_visits`/`history_items` and the `com.apple.ReadingList` folder inside `Bookmarks.xml`. Times are normalised to ISO-8601 UTC from WebKit (1601) microseconds, Unix microseconds, and Mac (2001) seconds.
- `--prune-browser` runs only after archive and export succeed, and only when `--dry` is absent. It deletes live history visits/URLs older than 30 days (`--prune-browser-days=<n>` overrides) for every profile, and Firefox reading-list entries older than 30 days in the `guid = 'readinglist'` folder. Bookmarks are never pruned. Safari's reading list is stored inside `Bookmarks.plist` beside bookmarks and is archived but not pruned. A locked database (browser open) is reported as a failure and skipped.

## github archive rules

- `github` resolves the signed-in login with `gh api user --jq .login`. It requires the GitHub CLI (`gh`) to be installed and authenticated via `gh auth login`; the tool never reads or stores the token itself.
- GraphQL viewer connections enumerate only the signed-in user's own content: `viewer.gists`, `viewer.gistComments`, `viewer.issues`, `viewer.issueComments`, `viewer.repositoryDiscussions`, `viewer.repositoryDiscussionComments`, and `viewer.starredRepositories`. Every authored connection is filtered to nodes whose `author.login` matches the signed-in login, so threads and comments by other people are not indexed.
- Each connection is fetched with `gh api graphql --paginate --slurp` and saved as raw GraphQL nodes in `archives/github/<login>/`: `profile.json`, `gists.json`, `gist_comments.json`, `issues.json`, `issue_comments.json`, `discussions.json`, `discussion_comments.json`, and `stars.json` (starred repository edges with `starredAt`). The directory is one `github` manifest unit named `<login>`.
- `export` emits `gist`, `gist_comment`, `issue`, `issue_comment`, `discussion`, `discussion_comment`, and `star` records. A `star` record uses the starred time, repository `nameWithOwner` as title, repository description as text, and repository URL. Gists export only when every file has a Markdown or text extension (`.md`, `.markdown`, `.mdown`, `.mkd`, `.mdx`, `.txt`, `.text`); gists containing code files remain in the snapshot but are skipped from records. Multi-file text gists join file texts with a blank line.

## x list and bookmark rules

Live X captures arrive as JSON snapshot files produced outside this tool by a logged-in browser sweep (the browser session is the only reliable source while the X API is metered). `social-export x` validates the snapshot, copies it to `archives/x/<unit>/snapshot.json`, hashes the unit into the manifest, replaces the previous snapshot for that stream (`list-<name>` or `bookmarks-<account>`), and `export` writes `x/records.jsonl` with kinds `list_tweet` and `bookmark`. The tool does not automate a browser; keeping capture and archive/export separate leaves the archive deterministic and lets other projects read the same database.

## storage note

On this machine the boot volume has limited free space while the unique archives exceed 100 GiB. `~/Social` is a symbolic link to `/Volumes/Faro/Social`. The tool does not create the link itself; it writes through the link. On a normal machine `~/Social` is a plain directory.

## decision register

| decision | reason | reopen when |
| --- | --- | --- |
| Move canonical units instead of copying | The goal is one archive home, and duplicate copies are preserved separately. | A consumer still depends on the original path. |
| Keep duplicates in `duplicates/` instead of deleting them | A hash match is strong evidence, but the owner wants a reversible action. | The owner asks for a compacting pass. |
| Use directory units for platform folders | One folder is one provenance unit and tree hashes detect whole-folder mirrors. | Per-file relocation inside a platform folder becomes necessary. |
| Use a content fingerprint for small extracted archives | Medium exports arrive as both zip and extracted folders with different byte hashes. | A larger archive needs content-level dedupe. |
| Verify after copy before deleting the source | Cross-volume moves can fail partway. | The move becomes an atomic same-volume rename. |
| Write JSONL as the common record interface | JSONL stays greppable and streams well for large archives. | A query layer replaces file access. |

## open items

- Instagram post and story parsing reads `media.json` arrays and message threads, not every settings JSON file.
- Facebook archive HTML pages are indexed at page level, not parsed into timeline items.
- Slack HTML channel archives are indexed at file level; the small JSON Slack export is listed in the archive but not converted into message rows.
- Google Photos and Drive media are indexed in Takeout service notes, not extracted into per-file records.
