import { expect, it, vi } from 'vitest'
import type { VNode } from 'preact'
import { elements } from './markdown'

// Only what the renderer asks of a page: turning &#115; into s.
vi.stubGlobal('document', { createElement: () => ({
  set innerHTML(s: string) { this.textContent = s.replace(/&#(\d+);/, (_, n) => String.fromCharCode(+n)).replace('&amp;', '&').replace('&lt;', '<') }, textContent: '',
}) })

type Node = VNode<Record<string, unknown>>
function walk(v: unknown, out: { nodes: Node[]; text: string } = { nodes: [], text: '' }) {
  if (Array.isArray(v)) for (const x of v) walk(x, out)
  else if (v && typeof v === 'object') { out.nodes.push(v as Node); walk((v as Node).props.children, out) }
  else if (v !== null && v !== undefined && v !== true && v !== false) out.text += v
  return out
}
const shown = (text: string) => walk(elements(text))
const links = (text: string) => shown(text).nodes.filter((n) => n.type === 'a').map((n) => n.props.href)

it('makes links only of safe addresses', () => {
  for (const bad of ['javascript:alert(1)', 'JavaScript:alert(1)', 'java&#115;cript:alert(1)', '&#1;javascript:alert(1)', '&#9;javascript:alert(1)', 'data:text/html,x', 'vbscript:x', 'file:///etc/hosts', 'blob:x']) {
    expect(links(`[x](${bad}) ![x](${bad}) <${bad}>`), bad).toEqual([])
  }
  expect(links('[a](https://a.b/?x=1&amp;y=2) <https://c.d> www.e.f me@g.h [i](/c/1)')).toEqual(['https://a.b/?x=1&y=2', 'https://c.d', 'http://www.e.f', 'mailto:me@g.h', '/c/1'])
})

it('shows HTML as text, and never makes elements of it', () => {
  const evil = '<script>alert(1)</script> <img src=x onerror=alert(1)>\n\n<iframe src="https://a.b"></iframe>\n\n&lt;b>'
  const { nodes, text } = shown(evil)
  expect(nodes.map((n) => n.type).filter((t) => typeof t === 'string')).toEqual(['p', 'p', 'p'])
  expect(text).toContain('<img src=x onerror=alert(1)>')
  expect(text).toContain('<iframe')
  expect(nodes.some((n) => 'dangerouslySetInnerHTML' in n.props)).toBe(false)
})

it('shows pictures as links, so opening a card contacts nobody', () => {
  const { nodes, text } = shown('![a cat](https://a.b/cat.png)')
  expect(nodes.map((n) => n.type)).toEqual(['p', 'a'])
  expect(text).toBe('a cat')
})

it('shows ticked boxes, numbered lists and tables', () => {
  const { nodes } = shown('- [x] a\n- [ ] b\n\n3. c\n\n| d |\n|-:|\n| e |')
  expect(nodes.filter((n) => n.type === 'input').map((n) => n.props.checked)).toEqual([true, false])
  expect(nodes.find((n) => n.type === 'ol')?.props.start).toBe(3)
  expect(nodes.find((n) => n.type === 'td')?.props.align).toBe('right')
})
