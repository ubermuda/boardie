# PDR-019: A new password pauses only the agents that the owner picks

- Status: Accepted
- Date: 2026-12-26
- Decided by: the owner, for changing the password in Settings. The rest was chosen while
  building.

## Why it came up

A new password signs out every other browser, but agents and scripts keep their access,
because they don't use it. That is right for a routine change. When someone else may have
gotten in, they could also have connected an agent of their own, and that one would stay.

Only the owner knows which of the two it is.

## Decision

- The form to change the password lists the agents and scripts, with a box for each to pause
  it. None is ticked at first, so a routine change breaks nothing.
- A paused agent keeps its name, key, and access, and is refused everywhere until the owner
  resumes it. Nothing has to be set up again.
- The password and the pausing are saved together, or not at all.
- After a reset link there is one box, for all of them, which isn't ticked either. Whoever
  has the link isn't signed in yet, so the page doesn't say which agents there are. Most
  people use it because they forgot the password, but it is also the way back in for someone
  who was locked out, so it has to be possible right there, not only after signing in.
- Only the person can pause and resume.

## Turned down

- Pausing all of them at every change, with a reminder to resume them: every routine change
  would break what is connected.
- One box for all of them in Settings too: one agent can be in doubt while the others have
  work to do.
- Pausing all of them after a reset link without asking: forgetting a password says nothing
  about the agents.

## What follows

The refusal is a 403 with the reason, not a 401. To a 401, programs react by asking for
access again or by throwing their key away, and then resuming wouldn't be enough. For the
same reason an approved agent can still renew its tokens while it is paused. They give no
access until it is resumed.
