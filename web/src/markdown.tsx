// Shows Markdown. The text becomes elements directly and never HTML, so
// nothing in it can run, and HTML that somebody writes shows as it was written.
import { Marked, type Token, type Tokens } from 'marked'
import { h, type ComponentChildren, type VNode } from 'preact'
import { useMemo } from 'preact/hooks'

const marked = new Marked({ gfm: true, breaks: true })

// One at a time, a character reference can't become anything but a character.
const letter = (ref: string) => { const el = document.createElement('i'); el.innerHTML = ref; return el.textContent! }
const plain = (s: string) => s.replace(/&(?:#\d+|#x[\da-f]+|[a-z][a-z\d]*);/gi, letter)

const safe = /^(?:https?|mailto|tel):|^[/#]/i
function link(href: string, title: string | null | undefined, inside: ComponentChildren) {
  try { href = encodeURI(href).replace(/%25/g, '%') } catch { return inside }
  return safe.test(href) ? <a href={href} title={title ? plain(title) : undefined} target="_blank" rel="noopener noreferrer">{inside}</a> : inside
}

const all = (tokens: Token[] | undefined) => tokens?.map(show)
const cells = (tag: 'th' | 'td', row: Tokens.TableCell[]) => <tr>{row.map((c) => h(tag, { align: c.align ?? undefined }, all(c.tokens)))}</tr>
const same: Record<string, string> = { paragraph: 'p', blockquote: 'blockquote', strong: 'strong', em: 'em', del: 'del' }

function show(token: Token): ComponentChildren {
  const t = token as Tokens.Generic
  switch (t.type) {
    case 'heading': return h('h' + t.depth, null, all(t.tokens))
    case 'code': return <pre><code>{t.text}</code></pre>
    case 'codespan': return <code>{t.text}</code>
    case 'hr': return <hr />
    case 'br': return <br />
    case 'checkbox': return <><input type="checkbox" checked={t.checked} disabled />{' '}</>
    case 'link': return link(t.autolink ? t.href : plain(t.href), t.title, all(t.tokens))
    // Pictures elsewhere stay links: opening a card never contacts another server.
    case 'image': return link(plain(t.href), t.title, plain(t.text) || t.href)
    case 'list': return h(t.ordered ? 'ol' : 'ul', t.ordered && t.start !== 1 ? { start: t.start } : null, t.items.map((i: Token) => <li>{all((i as Tokens.ListItem).tokens)}</li>))
    case 'table': return <table><thead>{cells('th', t.header)}</thead><tbody>{t.rows.map((r: Tokens.TableCell[]) => cells('td', r))}</tbody></table>
    case 'html': return /^<br\s*\/?>\s*$/i.test(t.text) ? <br /> : /^<!--/.test(t.text) ? null : t.block ? <p>{t.text}</p> : t.text
    case 'space': case 'def': return null
    case 'escape': return t.text
  }
  if (same[t.type]) return h(same[t.type]!, null, all(t.tokens))
  return t.tokens ? all(t.tokens) : plain(t.text ?? t.raw)
}

export const elements = (text: string) => all(marked.lexer(text)) as VNode[]

export function Markdown({ text }: { text: string }) {
  const inside = useMemo(() => elements(text), [text])
  return <div class="md">{inside}</div>
}
