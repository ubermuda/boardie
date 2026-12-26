# ADR-013: GitHub signs the releases, without a key

- Status: Accepted
- Date: 2026-12-26
- Decided by: the owner asked for signed releases. How was chosen while building.

## Why it came up

Nothing showed that an image or a download came from this repository. The checksums are on
the same page as the files, so whoever could change one could change both.

## Decision

The release workflow signs with GitHub's artifact attestations. GitHub vouches for the
workflow that runs, and a certificate that lasts minutes does the signing. The signature
names the repository, the commit, and the workflow, and is in a public log.

The release on GitHub stays a draft until its downloads are signed, so there is never one
without a signature.

## Turned down

- A key of our own, such as with GPG: someone has to keep it secret, renew it, and publish
  it somewhere people trust.
- Cosign without a key: works the same way underneath, but needs one more program in the
  release and on the computer of whoever checks.
- Checking signatures in `docker compose` or in the app: it would need another program on
  every server, and most people wouldn't use it.

## What follows

Checking a signature needs the GitHub command line and an account there. Moving or renaming
the repository or the release workflow changes what signatures say. An image is public for
a moment before its signature is, because the signature is about the published image.
