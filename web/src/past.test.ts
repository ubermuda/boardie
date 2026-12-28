import { readFileSync } from 'node:fs'
import { expect, it } from 'vitest'
import { pastIcon } from './past'

const other = pastIcon('did something new')

it('every line the server writes has its own icon', () => {
  const go = ['boards/cards.go', 'boards/links.go', 'attachments/attachments.go'].map((f) => readFileSync(`../internal/${f}`, 'utf8')).join('\n')
  const lines = [...go.matchAll(/"((?:added|renamed|changed|removed|moved|archived|restored|ticked|unticked|commented|edited|deleted|attached)\b[^"]*)"/g)].map((m) => m[1]!)
  expect(lines.length).toBeGreaterThan(18)
  const missing = lines.filter((l) => pastIcon(l + ' “x”') === other && !l.startsWith('renamed this card'))
  expect(missing).toEqual([])
})
