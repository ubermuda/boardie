import { readFileSync } from 'node:fs'
import { expect, it } from 'vitest'
import { harnesses, skill, skillRef } from './harnesses'

const guide = readFileSync('../docs/agents.md', 'utf8')

it.each(harnesses.map((h) => [h.name, h] as const))('docs/agents.md says the same as Settings for %s', (name, h) => {
  if (h.id !== 'other') expect(guide).toContain(`### ${name}\n`)
  for (const s of [...h.steps('https://boardie.example.com'), skill(h.id, 'main')]) expect(guide).toContain(s.code)
})

it('gets the skill of the running version', () => {
  expect(skillRef({ version: '1.2.3', released: true, commit: 'abc' })).toBe('v1.2.3')
  expect(skillRef({ version: '1.2.3+4', released: false, commit: 'abc' })).toBe('abc')
  expect(skillRef({ version: 'dev', released: false })).toBe('main')
})
