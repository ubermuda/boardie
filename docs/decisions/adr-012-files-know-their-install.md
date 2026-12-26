# ADR-012: Each install only cleans up its own files

- Status: Accepted
- Date: 2026-12-26
- Decided by: the owner asked for an ID for each install and a trash that is kept for 30 days.
  How the ID is used was chosen while building.

## Why it came up

A file can stay behind without an attachment, for example when the server stops during an
upload, so the server looks for files that nothing uses and removes them. It took "not in my
database" as "not used". Starting it with an empty or an old database, or sharing an S3 bucket
between two installs, then deleted attachments that were still needed.

## Decision

Each database gets its own ID, and `boardie copy` doesn't copy it. The key of a new file starts
with that ID, `attachments/<ID>/`, and cleaning up only looks there. So the ID is with every
file, and there is nothing to keep in step.

Files that are removed first go to `trash/<ID>/`, for 30 days. When the database uses a file
that is in the trash, it comes back. That happens after an older database is restored, or when
an old database that was started again removed something that the new one still has.

## Turned down

- One file with the ID in the folder, and no cleaning up when it is another one: after an
  update, a restore, or a move, someone or something has to decide which database the folder
  belongs to, and a wrong answer deletes files again.
- Giving older files a new key when updating: earlier versions and old databases wouldn't find
  them any more.
- Deleting at once when a person removes a file: an old database that is opened again could
  then still take files away from the new one.

## What follows

Files from before this, directly in `attachments/`, go when their attachment does, but are never
cleaned up when they are left behind without one. A restored backup has the ID of the original,
so the two can't share their files. The trash is outside `attachments/`, because earlier versions
clean up everything in there.
