// @vitest-environment jsdom
// Random text must never do more in a page than show itself. `just fuzz-code` does more rounds, with other values.
import { expect, it } from 'vitest'
import { h, render } from 'preact'
// @ts-expect-error the fuzz tests of the server are plain JavaScript
import { markdown, Random } from '../../fuzz/random.mjs'
import { Markdown } from './markdown'

const seed = process.env.FUZZ_SEED ?? '1', rounds = Number(process.env.FUZZ_ROUNDS ?? 300)
const elements = /^(a|b|blockquote|br|code|del|em|h[1-6]|hr|i|input|li|ol|p|pre|s|strong|table|tbody|td|th|thead|tr|ul)$/
const attributes = /^(href|target|rel|type|disabled|start|align|data-tip|aria-label)$/

it('shows any text without anything that runs or loads', () => {
  for (let round = 1; round <= rounds; round++) {
    const text: string = markdown(new Random(seed, 'web', round)), about = `FUZZ_SEED=${seed}, round ${round}: ${JSON.stringify(text)}`
    const el = document.createElement('div')
    render(h(Markdown, { text }), el)
    for (const x of el.querySelectorAll('.md *')) {
      expect(x.localName, about).toMatch(elements)
      for (const name of x.getAttributeNames()) expect(name, about).toMatch(attributes)
      if (x.localName === 'input') expect(x.getAttribute('type'), about).toBe('checkbox')
      if (x.localName !== 'a') continue
      expect(x.getAttribute('rel'), about).toBe('noopener noreferrer')
      // What the browser makes of an address counts, and not how it is written.
      const to = (x as HTMLAnchorElement).protocol
      if (x.hasAttribute('href')) expect(to, about).toMatch(/^(https?|mailto|tel|):$/)
    }
    render(null, el)
  }
}, 600_000)
