import { readFileSync } from 'node:fs'
import { expect, it } from 'vitest'
import { harnesses, skill } from './harnesses'

const guide = readFileSync('../docs/agents.md', 'utf8')

it.each(harnesses.map((h) => [h.name, h] as const))('docs/agents.md says the same as Settings for %s', (name, h) => {
  if (h.id !== 'other') expect(guide).toContain(`### ${name}\n`)
  for (const s of [...h.steps('https://boardie.example.com'), skill(h.id, 'https://boardie.example.com')]) expect(guide).toContain(s.code)
})
