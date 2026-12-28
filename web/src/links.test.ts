import { expect, it } from 'vitest'
import { leads } from './links'

it('tells what a link leads to by its address', () => {
  const all: [string, string, string][] = [
    ['https://claude.ai/code/session_01', 'talk', 'Claude'], ['https://chatgpt.com/c/1', 'talk', 'ChatGPT'], ['codex://threads/0198c0de-0000-7000-8000-000000000000', 'talk', 'ChatGPT'],
    ['https://github.com/ubermuda/boardie/pull/131', 'pull', 'boardie #131'], ['https://github.com/ubermuda/boardie/pull/131/files?w=1', 'pull', 'boardie #131'],
    ['https://github.com/ubermuda/boardie/issues/1', 'page', 'github.com'], ['https://www.example.com:8080/a', 'page', 'example.com'],
    ['https://claude.ai.example.com/', 'page', 'claude.ai.example.com'], ['https://example.com/github.com/a/b/pull/1', 'page', 'example.com'],
  ]
  for (const [url, ...what] of all) expect(leads(url), url).toEqual(what)
})
