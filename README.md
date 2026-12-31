# social-export

Find social media archives on this computer, relocate unique archives to `~/Social/archives`, keep verified duplicates separately, and build consistent JSONL and JSON exports under `~/Social/<platform>`.

The import, export, verify, and browser actions read local files only and use no network connection. The `github` action shells out to the authenticated GitHub CLI (`gh`) to fetch the signed-in user's own GitHub content, and needs no API key stored by this tool. The tool keeps the raw archives intact and verifies every SHA-256 hash before it removes a source copy.

## usage

Build with Zig 0.17 or newer:

```sh
zig build
./zig-out/bin/social-export --version
./zig-out/bin/social-export --help
```

Import known archive roots into `~/Social/archives`:

```sh
./zig-out/bin/social-export import ~/Downloads /path/to/archive-folder
./zig-out/bin/social-export import --dry ~/Downloads
```

The import action recognizes platform archive units, computes a SHA-256 hash for each unit, and moves canonical units into `~/Social/archives/<platform>/`. It moves duplicate copies into `~/Social/duplicates/<platform>/` and records both sides in `~/Social/duplicates.json`. A repeated run is safe: files already moved are not scanned again, and new copies with a known hash go to `duplicates/`.

Build the normalized export:

```sh
./zig-out/bin/social-export export
./zig-out/bin/social-export verify
./zig-out/bin/social-export list
```

`export` reads the manifest and archives, then writes `index.json`, `records.jsonl`, and `summary.md` for each platform. Every record has the fields `platform`, `export`, `kind`, `id`, `time`, `title`, `text`, `url`, and `sources`. The `sources` list records every archive snapshot that contained the item for merged platforms such as Twitter, LinkedIn, and Medium.

`verify` recomputes the hash, byte size, and file count for every manifest unit and every duplicate unit. It exits with status 1 on a mismatch.

`list` prints the manifest units and duplicate entries as JSONL.

Archive local browser profiles (macOS) and build browser records:

`sh
./zig-out/bin/social-export browser
./zig-out/bin/social-export browser --dry
./zig-out/bin/social-export browser --prune-browser
`

`browser` snapshots each Safari, Chrome, Brave, Vivaldi, Edge, Firefox, Waterfox, and Tor Browser profile's history database and bookmarks into `~/Social/archives/browser/<browser>/<profile>/`, keeps one `browser` manifest unit per profile, and exports `~/Social/browser/` records of kind `history`, `bookmark`, and `reading_list`. With `--prune-browser`, after a successful archive and export it deletes live browser history and reading-list entries older than 30 days (`--prune-browser-days=<n>` changes the threshold). Bookmarks are never pruned. Safari's reading list is stored inside `Bookmarks.plist` beside the bookmarks and is archived but not pruned. Close a browser before pruning it; a locked database is reported and skipped.

Archive the signed-in user's GitHub content and build GitHub records:

```sh
./zig-out/bin/social-export github
./zig-out/bin/social-export github --dry
```

`github` uses the authenticated GitHub CLI (`gh`) to snapshot all gists, issues, discussions, authored comments, and starred repositories of the signed-in user into `~/Social/archives/github/<login>/` as one `github` manifest unit, then exports `~/Social/github/` records of kind `gist`, `gist_comment`, `issue`, `issue_comment`, `discussion`, `discussion_comment`, and `star`. Only content authored by the signed-in user is archived; threads and comments by other people are not indexed. Gists containing only Markdown or text files (`.md`, `.markdown`, `.mdown`, `.mkd`, `.mdx`, `.txt`, `.text`) export as `gist` records; gists that contain code files are skipped from export but remain in the archive snapshot.


## X list and bookmark snapshots

```sh
./zig-out/bin/social-export x /path/to/list.json /path/to/bookmarks.json
```

The `x` action imports browser-captured X list and bookmark snapshots into `~/Social/archives/x/<unit>/snapshot.json`, updates the manifest hash, and exports `~/Social/x/` records of kind `list_tweet` and `bookmark`. A snapshot is JSON:

```json
{
  "schema": "social-export/x/1",
  "kind": "list",
  "name": "democratic-ai",
  "list_id": "2084302656580034676",
  "account": "balupton",
  "fetched_at": "2026-12-31T00:00:00Z",
  "source": "https://x.com/search?q=list%3A...",
  "items": [{"id": "...", "handle": "...", "href": "/handle/status/...", "text": "..."}]
}
```

List units are named `list-<name>` and bookmark units `bookmarks-<account>`; repeating the capture replaces that stream's latest archived snapshot. The browser capture stays outside the tool: social-export only ingests the JSON, hashes and archives it, and exports normalized records.

## supported platforms
- X: live list and bookmark snapshots imported from JSON files produced by a logged-in browser sweep (`social-export x`). Records are `list_tweet` or `bookmark`.
- GitHub: the signed-in user's gists, issues, discussions, authored gist, issue, and discussion comments, and starred repositories, archived through the authenticated GitHub CLI. Markdown/text-only gists export as records; gists containing code files are archived but skipped from export. Stars export as `star` records with the repository name, description, and starred time.
- Browsers (macOS): Safari, Chrome, Brave, Vivaldi, Edge, Firefox, Waterfox, and Tor Browser profiles. History, bookmarks, and reading lists export as `history`, `bookmark`, and `reading_list` records; `--prune-browser` prunes live history and reading-list entries older than 30 days and never prunes bookmarks.

- Twitter and X: YTD tweet files, Grailbird monthly tweet files, supplementary archive files, and Jumbo privacy tweet folders. Tweets merge by id across snapshots; the newest snapshot determines whether a tweet is `live` or `deleted`.
- Instagram: official data export zips, message threads, media metadata, profile data, and supplementary folder files.
- Facebook: official data export zips, Jumbo privacy posts, and exported notes folders.
- LinkedIn: data export CSV files, deduplicated by row content across snapshots.
- Medium: old flat HTML exports, new directory exports, post HTML files, and subscriber exports. Posts merge by date and normalized title.
- Google and YouTube: Google Takeout zips. YouTube-only takeouts go to `youtube`; general account takeouts with social services go to `google`. Pure mail takeouts are ignored. YouTube CSVs provide videos, channels, subscriptions, playlists, and comments.
- WhatsApp: chat export zips with `_chat.txt` and media counts.
- Slack, Path, Periscope, Stack Overflow, Last.fm, Delicious, Piktochart, and Wire: archive and document indexes.

## output layout

```text
~/Social/
├── index.json
├── summary.md
├── manifest.json
├── duplicates.json
├── archives/
│   └── <platform>/
│       └── <archive unit>
├── duplicates/
│   └── <platform>/
│       └── <duplicate unit>
├── twitter/
│   ├── index.json
│   ├── records.jsonl
│   └── summary.md
└── ...
```

On this machine the boot volume is small, so `~/Social` is a symbolic link to `/Volumes/Faro/Social`. The path `~/Social/archives` still resolves normally. The tool itself uses `~/Social` by default on any machine and accepts `--output=<dir>`.

## development

```sh
zig build test
zig build
zig build dist
```

See [DESIGN.md](./DESIGN.md) for the data rules and decision record.

<!-- LICENSE/ -->

## License

Unless stated otherwise all works are:

- Copyright &copy; [Benjamin Lupton](https://balupton.com)

and licensed under:

- [Reciprocal Public License 1.5](http://spdx.org/licenses/RPL-1.5.html)

<!-- /LICENSE -->
