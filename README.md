# social-export

Find social media archives on this computer, relocate unique archives to `~/Social/archives`, keep verified duplicates separately, and build consistent JSONL and JSON exports under `~/Social/<platform>`.

The tool reads local archive files only. It uses no API key and no network connection. It keeps the raw archives intact and verifies every SHA-256 hash before it removes a source copy.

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


## supported platforms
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
