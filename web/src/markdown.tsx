import { Lexer, Parser, Renderer, type MarkedOptions } from 'marked'
import { h, type ComponentChild } from 'preact'
import { useMemo } from 'preact/hooks'

const escape = (s: string) => s.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]!)
const renderer = new Renderer()
// Pictures elsewhere stay links: opening a card never contacts another server.
renderer.image = ({ href, text }) => `<a href="${escape(href)}">${escape(text || href)}</a>`
// Not with `marked` itself, which is larger. vite.config.ts leaves that out, and sets most options.
const options: MarkedOptions = { gfm: true, renderer }
/** A table fills up its short rows, so a small text can make one with millions of cells. */
const most = 20_000
/** Deeper than anybody reads. What is nested further is only text. */
const deepest = 50
let cells = 0
new Lexer(options) // gives them their tokenizer
const tokenizer = options.tokenizer!, table = tokenizer.table
tokenizer.table = function (src) {
  const [, head = '', , rows = ''] = this.rules.block.table.exec(src) ?? []
  cells += head.split('|').length * rows.split('\n').length
  return cells > most ? undefined : table.call(this, src)
}
function parse(text: string) {
  cells = 0
  return Parser.parse(Lexer.lex(text, options), options)
}

const allowed = /^(A|B|BLOCKQUOTE|BR|CODE|DEL|EM|H[1-6R]|I|INPUT|LI|OL|P|PRE|S|STRONG|TABLE|TBODY|TD|TH|THEAD|TR|UL)$/
// What is in these isn't text to read. Any other element goes, and what is in it stays.
const dropped = /^(AUDIO|IFRAME|NOEMBED|NOFRAMES|NOSCRIPT|PLAINTEXT|SCRIPT|STYLE|TEMPLATE|TITLE|VIDEO|XMP|[^A-Z].*)$/
// A form can have a field named "childNodes", which hides its own.
const childNodes = Object.getOwnPropertyDescriptor(Node.prototype, 'childNodes')!.get!

/** Makes new elements from what a text says. Nothing from the text itself reaches the page:
 *  only the elements above, with the attributes here, and plain text. */
const copy = (from: Node, depth = 0): ComponentChild[] => depth > deepest ? [from.textContent] : [...childNodes.call(from) as NodeListOf<Element>].flatMap((el) => {
  if (el.nodeType === 3) return el.nodeValue
  if (el.nodeType !== 1 || dropped.test(el.nodeName)) return []
  if (!allowed.test(el.nodeName)) return copy(el, depth + 1)
  const has: Record<string, unknown> = {}, get = (name: string) => el.getAttribute(name)
  for (const name of ['start', 'align']) if (get(name)) has[name] = get(name)
  if (get('title')) has['data-tip'] = get('title')
  if (el.nodeName === 'A') {
    if (/^(?:https?|mailto|tel):|^[/#]/i.test(get('href') ?? '')) has.href = get('href')
    has.target = '_blank'; has.rel = 'noopener noreferrer'
  }
  if (el.nodeName === 'INPUT') {
    has.type = 'checkbox'; has.disabled = true; has.checked = get('checked') !== null
    // Its name is its own line, without the lists under it.
    const line = [...el.closest('li')?.childNodes ?? []].map((n) => /^[OU]L$/.test(n.nodeName) ? '' : n.textContent).join('').trim().split('\n')[0]
    if (line) has['aria-label'] = line
  }
  return h(el.nodeName.toLowerCase(), has, ...copy(el, depth + 1))
})

export function Markdown({ text }: { text: string }) {
  // A document of its own runs and loads nothing.
  return <div class="md">{useMemo(() => {
    try { return copy(new DOMParser().parseFromString(parse(text), 'text/html').body) } catch { return <p class="pre">{text}</p> }
  }, [text])}</div>
}
