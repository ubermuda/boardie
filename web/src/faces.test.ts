import { readFileSync } from 'node:fs'
import { expect, test } from 'vitest'
import { logos, pictures } from './faces'

// Known to the server, but shown as a letter: we couldn't read the rules for its logo.
const letters = ['letter', 'grok']

test('has a file for every icon the server knows', () => {
  const go = readFileSync(new URL('../../internal/access/icons.go', import.meta.url), 'utf8')
  const known = [...go.match(/var Icons = \[\]string\{([^}]+)\}/)![1]!.matchAll(/"(\w+)"/g)].map((m) => m[1]!)
  expect([...letters, ...Object.keys(logos), ...Object.keys(pictures)].sort()).toEqual(['letter', ...known].sort())
})
