# ADR-007: MCP tools don't promise which fields they answer

- Status: Accepted
- Date: 2026-12-24
- Decided by: chosen while building

## Why it came up

An agent reads the descriptions of the tools when it connects, and keeps them. In 0.2.0
they said that an answer never has other fields. Then 0.3.0 added short codes, and agents
that were connected before the update refused most answers. Their changes were saved
anyway, so one that tried again could add the same card twice.

## Decision

The descriptions don't limit which fields an answer has, and don't promise that one is
always there. What a tool takes in is still checked strictly. A tool isn't renamed or
removed.

## Turned down

- Strict descriptions, which the MCP library makes by default: every new field would break
  the agents that are connected.

## What follows

A test fails when a tool promises too much. Before a release, the update is tried with a
real MCP client that connected before it.
