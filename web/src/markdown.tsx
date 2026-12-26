import DOMPurify from 'dompurify'
import { getDefaults, Lexer, Parser, Renderer } from 'marked'
import { useMemo } from 'preact/hooks'

const escape = (s: string) => s.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]!)
const renderer = new Renderer()
// Pictures elsewhere stay links: opening a card never contacts another server.
renderer.image = ({ href, text }) => `<a href="${escape(href)}">${escape(text || href)}</a>`
// Not with `marked` itself, which is larger. vite.config.ts leaves that out.
const options = { ...getDefaults(), breaks: true, renderer }
const parse = (text: string) => Parser.parse(Lexer.lex(text, options), options)

const clean = DOMPurify()
clean.addHook('afterSanitizeAttributes', (el) => {
  const title = el.getAttribute('title')
  if (title) el.setAttribute('data-tip', title)
  el.removeAttribute('title')
  if (el.tagName === 'INPUT') {
    el.setAttribute('type', 'checkbox'); el.setAttribute('disabled', '')
    // Its name is its own line, without the lists under it.
    const line = [...el.closest('li')?.childNodes ?? []].map((n) => /^[OU]L$/.test(n.nodeName) ? '' : n.textContent).join('').trim().split('\n')[0]
    if (line) el.setAttribute('aria-label', line)
  }
  if (el.tagName === 'A') { el.setAttribute('target', '_blank'); el.setAttribute('rel', 'noopener noreferrer') }
})

export const html = (text: string) => clean.sanitize(parse(text), {
  ALLOWED_TAGS: ['a', 'b', 'blockquote', 'br', 'code', 'del', 'em', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'hr', 'i', 'input', 'li', 'ol', 'p', 'pre', 's', 'strong', 'table', 'tbody', 'td', 'th', 'thead', 'tr', 'ul'],
  ALLOWED_ATTR: ['href', 'title', 'checked', 'disabled', 'start', 'align', 'target', 'rel'],
  // Without this their values would have to look like a link too.
  ADD_URI_SAFE_ATTR: ['start', 'align'],
  ALLOW_DATA_ATTR: false, ALLOWED_URI_REGEXP: /^(?:https?|mailto|tel):|^[/#]/i,
})

export function Markdown({ text }: { text: string }) {
  const safe = useMemo(() => html(text), [text])
  return <div class="md" dangerouslySetInnerHTML={{ __html: safe }} />
}
