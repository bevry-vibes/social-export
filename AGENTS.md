# AGENTS.md

This project conforms to Bevry's skills.
Reference their remote URLs only — do not pull their contents into this file.
When a referenced skill applies with this project's tweaks, the local `<name>.md` file at this repo root references the remote URL and lists the tweaks underneath;
this process is documented in the upstream repo's [local tweaks pattern](https://github.com/bevry-vibes/skills#local-tweaks-pattern).

- https://github.com/bevry-vibes/skills/blob/main/policy.md — **applies.** Identify the agent with [agent-detect](https://github.com/bevry-vibes/agent-detect) and confirm reciprocity before working on this project.
- https://github.com/bevry-vibes/skills/blob/main/secrets.md — **applies.** Never probe for, print, log, or commit account secrets, cookies, or credentials; archive data stays local.
- https://github.com/bevry-vibes/skills/blob/main/author.md — **applies.** Authorship, trailers, and signing.
- https://github.com/bevry-vibes/skills/blob/main/commits.md — **applies.** Conventional Commits with generated trailers.
- https://github.com/bevry-vibes/skills/blob/main/conventions.md — **applies.** The bevry/base config files stay verbatim above their CUSTOM segments.
- https://github.com/bevry-vibes/skills/blob/main/design.md — **applies.** Evergreen design record in [DESIGN.md](./DESIGN.md).
- https://github.com/bevry-vibes/skills/blob/main/plans.md — **applies.** Plans and their prompt companions live in `.plans/`.
- https://github.com/bevry-vibes/skills/blob/main/license.md — **applies.** RPL-1.5, with the README license segment and `LICENSE.md`.
- https://github.com/bevry-vibes/skills/blob/main/zig.md — **applies.** Zig API notes and gotchas.
- https://github.com/bevry-vibes/skills/blob/main/build.md — **does not apply.** This project ships a command-line binary and has no macOS app packaging or login items.
- https://github.com/bevry-vibes/skills/blob/main/cloudflare.md — **does not apply.** There is no deployed site or Worker.
- https://github.com/bevry-vibes/skills/blob/main/automate.md — **does not apply.** This project has no macOS UI automation.
- https://github.com/bevry-vibes/skills/blob/main/emdash.md — **does not apply.** There is no CMS.
- https://github.com/bevry-vibes/skills/blob/main/python.md — **does not apply.** The project code is Zig only.
- https://github.com/bevry-vibes/skills/blob/main/powershell.md — **does not apply.** There is no PowerShell code at this time.

## project rules

- Local archive data is personal. Keep it out of git and out of logs.
- The importer moves files only after verifying their hashes. Exact duplicates go to `duplicates/`, never to deletion.
- Run `zig build test` before a commit.
