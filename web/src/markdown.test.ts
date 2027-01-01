// @vitest-environment jsdom
import { expect, it } from 'vitest'
import { h, render } from 'preact'
import { Markdown } from './markdown'

const page = (text: string) => { const el = document.createElement('div'); render(h(Markdown, { text }), el); return el }

it('shows task lists as checkboxes that cannot be clicked', () => {
  const boxes = [...page('- [ ] Measure the wall\n- [x] Buy paint').querySelectorAll('input')]
  expect(boxes.map((b) => [b.type, b.checked, b.disabled])).toEqual([['checkbox', false, true], ['checkbox', true, true]])
})

it('makes text bold wherever the stars are', () => {
  expect(page('End. **Default:** `x`. *One* and ~~two~~, **“three”**.').innerHTML).toContain('End. <strong>Default:</strong> <code>x</code>. <em>One</em> and <del>two</del>, <strong>“three”</strong>.')
})

it('names a checkbox after its own line', () => {
  const boxes = [...page('- [ ] Buy **white** paint\n  - [x] And a "brush"\n- [ ] Clean up\n\n  <script>alert(1)</script>').querySelectorAll('input')]
  expect(boxes.map((b) => b.getAttribute('aria-label'))).toEqual(['Buy white paint', 'And a "brush"', 'Clean up'])
})

it('makes any other input a checkbox too', () => {
  const box = page('<input type="password" name="p" value="v" onfocus="alert(1)" autofocus>').querySelector('input')!
  expect(box.getAttributeNames().sort()).toEqual(['disabled', 'type'])
  expect(box.type).toBe('checkbox')
})

it('keeps the first number of a list and the side of a column', () => {
  const el = page('3. Third\n4. Fourth\n\n| a | b |\n|---|--:|\n| 1 | 2 |')
  expect(el.querySelector('ol')!.start).toBe(3)
  expect([...el.querySelectorAll('td')].map((c) => c.align)).toEqual(['', 'right'])
})

it('drops scripts, and never loads anything from another server', () => {
  const el = page('<script>alert(1)</script><img src="https://example.com/a.png" onerror="alert(1)"><iframe src="https://example.com"></iframe>\n\n![A picture](https://example.com/b.png)\n\n[Bad](javascript:alert(1))')
  expect(el.querySelectorAll('script, img, iframe, [src], [onerror]')).toHaveLength(0)
  expect([...el.querySelectorAll('a')].map((a) => [a.textContent, a.getAttribute('href')])).toEqual([['A picture', 'https://example.com/b.png'], ['Bad', null]])
})

it('keeps only text and harmless elements of any HTML', () => {
  const all = ['<b onclick="alert(1)" style="color: red" id="x">bold</b>', '<svg><a href="javascript:alert(1)">s</a><style><img src=x onerror=alert(1)></style></svg>',
    '<math><mtext><table><mglyph><style><!--</style><img title="--&gt;&lt;img src=1 onerror=alert(1)&gt;">', '<noscript><p title="</noscript><img src=x onerror=alert(1)>">',
    '<form><input name=childNodes><input name=nodeName><u>under</u></form>', '<a href=" javascript:alert(1)">a</a><a href="&#106;avascript:alert(1)">b</a>', '<template><img src=x></template><title>t</title><details>more</details>']
  for (const el of all.flatMap((t) => [...page(t).querySelectorAll('.md *')])) {
    expect(el.localName).toMatch(/^(a|b|br|input|p|table|tbody|td|tr)$/)
    for (const name of el.getAttributeNames()) expect(name).toMatch(/^(target|rel|type|disabled|data-tip)$/)
  }
  const text = all.map((t) => page(t).textContent).join()
  for (const kept of ['bold', 'under', 'more']) expect(text).toContain(kept)
  expect(text).not.toContain('alert')
})

it('shows deep nesting and huge tables as text', () => {
  const quotes = (n: number) => page('> '.repeat(n) + 'deep').querySelectorAll('blockquote').length
  expect(quotes(20)).toBe(20)
  expect(quotes(300)).toBeLessThan(60)
  const deep = '> '.repeat(20_000) + 'deep'
  expect(page(deep).textContent).toContain('deep')
  const table = (columns: number, rows: number) => '|a'.repeat(columns) + '\n' + '|-'.repeat(columns) + '\n' + '|b\n'.repeat(rows)
  expect(page(table(10, 500)).querySelectorAll('tr')).toHaveLength(501)
  const start = performance.now(), el = page(table(5000, 5000) + '\n' + (table(100, 100) + '\n').repeat(50) + '\n\nafter')
  expect(el.querySelectorAll('td').length).toBeLessThan(20_000)
  expect(el.textContent).toContain('after')
  expect(page(table(10, 5)).querySelectorAll('td')).toHaveLength(50) // counted for each text
  expect(performance.now() - start).toBeLessThan(10_000)
})
