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

On the branch `zig-server`, the image has the server in Zig, and the command line tool stays in Go. This
tests the Zig server like a release does, and `just load short zig --against last` is the load test:

```sh
scripts/servers scripts/check-zig.mjs
```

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
  It also fails when a library inside the Zig server, on the branch `zig-server`, has a newer version.
  To update one, change its address and checksum in `experiments/languages/zig/libraries`.
- Dependabot opens one pull request a week with all new versions, except new major ones.
  Versions are pinned in `Dockerfile`, `demo/Dockerfile`, `.github/tools/Dockerfile`, the
  workflows, and the lock files. Three aren't seen by Dependabot: GoReleaser in
  `release.yml`, `govulncheck` in `scripts/vulnerabilities`, and the first line of both
  Dockerfiles. To update sqlc, change it in `.github/tools/Dockerfile` and run `just generate`.
- PostgreSQL isn't pinned further than its major version, in the compose files, so
  that an install gets its fixes with `docker compose pull`.
