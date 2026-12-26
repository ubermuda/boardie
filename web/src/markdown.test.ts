// @vitest-environment jsdom
import { expect, it } from 'vitest'
import { html } from './markdown'

const page = (text: string) => { const el = document.createElement('div'); el.innerHTML = html(text); return el }

it('shows task lists as checkboxes that cannot be clicked', () => {
  const boxes = [...page('- [ ] Measure the wall\n- [x] Buy paint').querySelectorAll('input')]
  expect(boxes.map((b) => [b.type, b.checked, b.disabled])).toEqual([['checkbox', false, true], ['checkbox', true, true]])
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
