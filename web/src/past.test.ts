import { historyLines as lines } from './historyLines'
import { expect, it } from 'vitest'
import { pastIcon } from './past'

const other = pastIcon('did something new')

it('every line the server writes has its own icon', () => {
  expect(lines.length).toBeGreaterThan(18)
  const missing = lines.filter((l) => pastIcon(l + ' “x”') === other && !l.startsWith('renamed this card'))
  expect(missing).toEqual([])
})
