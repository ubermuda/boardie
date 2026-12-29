# Publish a version

Before that, try the update from the last version with an agent that connects before it and
keeps going after it. Use a real MCP client: it checks answers against the descriptions of
the tools it read when it connected, which a plain request doesn't.

Then look for slowdowns and memory growth, on a computer that has nothing else to do. This
runs the new version next to the last release for about 9 minutes, and fails when it is
clearly slower or larger. [The guide](../load/README.md) says what to do with the answer.

```sh
just load short --against last
```

After 0.24.0, release tags must point to commits on `main`. The image contains the Zig
server, as published images have since 0.22.0; the command line tool stays in Go. The release workflow checks that ancestry
before a tagged release; manual builds still publish nothing. These checks run before publishing:

```sh
scripts/servers scripts/check-zig.mjs
node scripts/check-update.mjs go
node scripts/check-update.mjs latest
```

The update baselines live only in `scripts/update-releases.json`: `go` is the last
Go release, and `latest` is the last published stable release. Keep `go` fixed.
After publishing a stable release, advance `latest` in a follow-up commit.
Do not advance it before publishing. Explicit
pins avoid treating an unpublished, draft, or prerelease tag as a published release.
Review this file before releasing; both tags must be present locally. The runner
rejects a baseline equal to the candidate tag or pointing at the candidate commit.

The reusable check workflow runs `go` and `latest` as independent matrix jobs,
including before every release. Each tests SQLite and PostgreSQL, retaining all
backup, restore, data, and agent assertions. Locally, run them sequentially on a
shared machine. Rollback restores the pre-update backup before starting the old
server: the 0.24.0 migration prevents 0.23.0 from starting on the updated database.

To publish a version, push a tag with its number:

```sh
git tag v0.1.0
git push origin v0.1.0
```

GitHub then runs every check, and only when they pass it publishes, in this order:

1. The image `ghcr.io/ubermuda/boardie` for Intel and ARM, tagged `0.1.0`, `0.1`, and
   `latest`, and signed.
2. The command line tool for macOS, Linux, and Windows, with checksums, and signed.
3. The [release](https://github.com/ubermuda/boardie/releases), with notes made from
   the titles of the pull requests since the last one.

The release stays a draft until its downloads are signed. If a step fails, start the failed
jobs again on the Actions page: they replace the draft.

GitHub itself signs, for this repository and this workflow (`actions/attest`). There is no
key to keep, to renew, or to lose.

A tag such as `v0.2.0-beta.1` becomes a pre-release: it doesn't move `latest`, and
installs aren't told about it.

[Homebrew](https://github.com/ubermuda/homebrew-tap) updates by itself. Every hour,
the tap looks for a new release, tests it, and publishes it. To skip the wait, start
[Update Boardie](https://github.com/ubermuda/homebrew-tap/actions/workflows/update.yml)
there by hand. Look there too if a release doesn't show up: GitHub stops the hourly runs
when the tap has had no commit for 60 days.

Afterwards, put the new number in the download command in [the command line guide](cli.md#install).

To try this without signing or publishing anything, start the Release workflow by hand on
the [Actions page](https://github.com/ubermuda/boardie/actions/workflows/release.yml).

## Between releases

- Every Monday, [Known vulnerabilities](https://github.com/ubermuda/boardie/actions/workflows/vulnerabilities.yml)
  checks the code and the last published version. `just vulnerabilities` does the same here.
  If only the published version fails, the fix is already in `main` and needs a release.
  It also fails when a library inside this checkout's Zig server has a newer version.
  Update its address and checksum in the server's `libraries` script (see [the server guide](server.md)).
- Dependabot opens one pull request a week with all new versions, except new major ones.
  Versions are pinned in `Dockerfile`, `demo/Dockerfile`, `.github/tools/Dockerfile`, the
  workflows, and the lock files. Three aren't seen by Dependabot: GoReleaser in
  `release.yml`, `govulncheck` in `scripts/vulnerabilities`, and the first line of both
  Dockerfiles. To update sqlc, change it in `.github/tools/Dockerfile` and run `just generate`.
- PostgreSQL isn't pinned further than its major version, in the compose files, so
  that an install gets its fixes with `docker compose pull`.

## Checks before and after the transition

No existing release check is removed or given a success fallback. The workflow still publishes nothing unless its required checks pass.

| Check before | Check after |
| --- | --- |
| Web type regeneration and committed types, TypeScript, unit tests, production build, download-size limits | Run by `scripts/check web` |
| Go formatting, sqlc diff, generated OpenAPI comparison, vet, license notices | `scripts/check code` parses Go output separately. Zig checks the hand-edited API routes, and the web job checks generated types. |
| Go internal tests, demo vet/tests, SQLite app/admin tests, PostgreSQL and SQLite command speed tests | Run by `scripts/check code`, `server`, `sqlite`, and `speed` |
| PostgreSQL 15 through 19 internal tests | One job per version |
| Zig unit tests and fuzz seeds | Same, plus bidirectional OpenAPI route coverage |
| Go/Zig answer, event, and database comparison | Same comparison against the recorded Go fixture; no running Go reference |
| First-password races (`moment`) | Unchanged |
| Broken upstream HTTP/TLS answers (`answers`) | Unchanged |
| Broken requests and random damage (`broken`, 3,000 rounds) | Unchanged |
| Go integration tests against Zig, SQLite and PostgreSQL | Same exclusions, no additional skips |
| ARM install | Same install checks, plus native ARM Zig unit tests |
| Install, both backup formats, truncated-backup rejection, restore, cross-database copying | All retained |
| Manual update from a previous release, live agents, data/files, token rejection, refresh/reuse, rollback, old/new backup restores | Same assertions, now required from both pinned releases on both databases |
| Weekly Go vulnerability, npm, published-image, and Zig library freshness checks | Retained; Zig pins now read from the checked-out source |
| Intel/ARM image build and GitHub attestation; command line checksums and attestations; draft until signed | Unchanged |
| Release source | New check: the commit must belong to `main` |
| Additional Zig gates | Asset URL behavior, per-person resource isolation, and two-server event delivery |

The saved answers are committed with the tests. Record them from Go again only
when the comparison workload changes; see [the server guide](server.md). Never skip
a missing fixture. The database update job
uses the old release's compose files and current backup tools with both old and new images.
The earlier manual real-MCP-client update check remains required as well.
