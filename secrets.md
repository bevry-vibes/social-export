# secrets.md

Local application of the bevry-vibes skills [secrets.md](https://github.com/bevry-vibes/skills/blob/main/secrets.md) — see the upstream [local tweaks pattern](https://github.com/bevry-vibes/skills#local-tweaks-pattern).

## this project's tweaks

- The import, export, verify, and browser actions read local archive files and browser databases only. The `github` action delegates authentication to the GitHub CLI (`gh`) and never reads, prints, or stores tokens itself.
- Archive contents contain personal data. Keep them under the gitignored output directory and never commit a real archive or generated record.
