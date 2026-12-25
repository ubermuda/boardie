import DOMPurify from 'dompurify'
import { Marked } from 'marked'
import { useMemo } from 'preact/hooks'

const escape = (s: string) => s.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]!)
const marked = new Marked({
  gfm: true, breaks: true, async: false,
  renderer: {
    // Pictures elsewhere stay links: opening a card never contacts another server.
    image: ({ href, text }) => `<a href="${escape(href)}">${escape(text || href)}</a>`,
  },
})

const clean = DOMPurify()
clean.addHook('afterSanitizeAttributes', (el) => {
  const title = el.getAttribute('title')
  if (title) el.setAttribute('data-tip', title)
  el.removeAttribute('title')
  if (el.tagName === 'A') { el.setAttribute('target', '_blank'); el.setAttribute('rel', 'noopener noreferrer') }
})

export const html = (text: string) => clean.sanitize(marked.parse(text) as string, {
  ALLOWED_TAGS: ['a', 'b', 'blockquote', 'br', 'code', 'del', 'em', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'hr', 'i', 'input', 'li', 'ol', 'p', 'pre', 's', 'strong', 'table', 'tbody', 'td', 'th', 'thead', 'tr', 'ul'],
  ALLOWED_ATTR: ['href', 'title', 'type', 'checked', 'disabled', 'start', 'align', 'target', 'rel'],
  ALLOW_DATA_ATTR: false, ALLOWED_URI_REGEXP: /^(?:https?|mailto|tel):|^[/#]/i,
})

export function Markdown({ text }: { text: string }) {
  const safe = useMemo(() => html(text), [text])
  return <div class="md" dangerouslySetInnerHTML={{ __html: safe }} />
}
