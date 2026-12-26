# ADR-018: The page builds what a text says from its own elements

- Status: Accepted
- Date: 2026-12-26
- Decided by: chosen while building

## Why it came up

Descriptions and comments are Markdown, which can have any HTML in it, from other people and
from agents. DOMPurify cleaned the HTML before the page used it. With 9 KB, it was the
largest part that Boardie could do without, and the web app had reached its limit.

## Decision

The browser reads the HTML into a document of its own, which runs and loads nothing.
`markdown.tsx` goes through that and makes new elements: only those on a short list, each
with attributes that the code sets, and plain text. Links keep their address if it starts
in one of a few ways. Nothing from the text is ever used as HTML in the page.

A cleaner is hard to get right because the page reads its result as HTML again, and can read
it differently. That step is gone.

## Turned down

- Keeping DOMPurify and leaving out features instead.
- The browser's own cleaner (`setHTML`): not every browser that Boardie supports has it.

## What follows

The list of elements and attributes in `markdown.tsx` is what protects the page. Never add
one that can load or run something, and never pass on an attribute without looking at its
value. `markdown.test.ts` has the usual ways to attack this.
