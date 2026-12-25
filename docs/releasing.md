# Publish a version

Before that, try the update from the last version with an agent that connects before it and
keeps going after it. Use a real MCP client: it checks answers against the descriptions of
the tools it read when it connected, which a plain request doesn't.

To publish a version, push a tag with its number:

```sh
git tag v0.1.0
git push origin v0.1.0
```

GitHub then runs every check, and only when they pass it publishes, in this order:

1. The image `ghcr.io/ubermuda/boardie` for Intel and ARM, tagged `0.1.0`, `0.1`, and
   `latest`.
2. The command line tool for macOS, Linux, and Windows, with checksums.
3. The [release](https://github.com/ubermuda/boardie/releases), with notes made from
   the titles of the pull requests since the last one.

A tag such as `v0.2.0-beta.1` becomes a pre-release: it doesn't move `latest`, and
installs aren't told about it.

[Homebrew](https://github.com/ubermuda/homebrew-tap) updates by itself. Every hour,
the tap looks for a new release, tests it, and publishes it. To skip the wait, start
[Update Boardie](https://github.com/ubermuda/homebrew-tap/actions/workflows/update.yml)
there by hand. Look there too if a release doesn't show up: GitHub stops the hourly runs
when the tap has had no commit for 60 days.

Afterwards, put the new number in the download command in [the command line guide](cli.md#install).

To try all of this without publishing anything, start the Release workflow by hand on
the [Actions page](https://github.com/ubermuda/boardie/actions/workflows/release.yml).
