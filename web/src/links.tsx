import { GitPullRequest, Globe, Link as Chain, MessagesSquare } from 'lucide'
import { useEffect, useRef, useState } from 'preact/hooks'
import { createLink, deleteLink } from './actions'
import { call } from './api'
import { canEdit, role } from './store'
import type { Link } from './types'
import { Close, icon, question, State } from './ui'

export const LinkIcon = icon(Chain)
const icons = { talk: icon(MessagesSquare), pull: icon(GitPullRequest), page: icon(Globe) }

/** What a link leads to, by its address alone. */
export function leads(url: string): [kind: keyof typeof icons, label: string] {
  const { protocol, hostname, pathname } = new URL(url), host = hostname.replace(/^www\./, '')
  if (protocol === 'codex:' || host === 'chatgpt.com') return ['talk', 'ChatGPT']
  if (host === 'claude.ai') return ['talk', 'Claude']
  const pull = host === 'github.com' && /^\/[^/]+\/([^/]+)\/pull\/(\d+)/.exec(pathname)
  return pull ? ['pull', `${pull[1]} #${pull[2]}`] : ['page', host]
}

/** Links on an open card. `open` is whether the form to add one shows. */
export function Links({ card, all, open, show, fixed }: { card: string; all: Link[]; open: boolean; show: (on: boolean) => void; fixed: boolean }) {
  const [every, setEvery] = useState(false)
  const [url, setUrl] = useState(''), [name, setName] = useState(''), [says, say] = useState('')
  // The title of a page never replaces what somebody typed.
  const typed = useRef(false), wait = useRef(0), asked = useRef(0)
  const stop = () => { clearTimeout(wait.current); asked.current++; say('') }
  useEffect(() => () => clearTimeout(wait.current), [])
  const shut = () => { stop(); typed.current = false; setUrl(''); setName(''); show(false) }
  const paste = (to: string) => {
    stop()
    setUrl(to)
    if (typed.current) return
    setName('')
    if (!/^https?:\/\/[^/]/i.test(to.trim())) return
    wait.current = window.setTimeout(async () => {
      const mine = asked.current
      say('Getting the title…')
      const title = await call<{ title: string }>('POST', `/cards/${card}/links/title`, { url: to.trim() }).then((a) => a.data.title, () => '')
      if (mine !== asked.current) return
      say(title ? '' : 'This page gives no title. You can type a name.')
      setName(title)
    }, 300)
  }
  const submit = (e: Event) => {
    e.preventDefault()
    if (!canEdit()) return
    shut()
    createLink(card, url.trim(), name.trim()).then((ok) => { if (!ok) { typed.current = !!name; setUrl(url); setName(name); show(true) } })
  }
  if (!all.length && !open) return null
  return (
    <section class="links">
      <h3 class="sect"><LinkIcon />Links</h3>
      {(all.length < 5 || every ? all : all.slice(0, 3)).map((l) => {
        const [kind, label] = leads(l.url), Icon = icons[kind]
        return (
          <div class="lk" key={l.id}>
            <a href={l.url} {...l.url.startsWith('http') && { target: '_blank', rel: 'noopener noreferrer' }}><Icon /><span class="cut">{l.name}</span><State id={l.id} /><span class="hint">{label}</span></a>
            {role.value !== 'read' && <button class="ico" aria-label={`Remove ${l.name}`} data-tip="Remove" onClick={() => { question.value = { title: 'Remove this link?', text: `“${l.name}” will be removed from this card. This can’t be undone.`, label: 'Remove', yes: () => deleteLink(l.id) } }}><Close size={12} /></button>}
          </div>
        )
      })}
      {all.length > 4 && <button class="link" aria-expanded={every} onClick={() => setEvery(!every)}>{every ? 'Show fewer' : `Show ${all.length - 3} more`}</button>}
      {open && !fixed && (
        <form onSubmit={submit} onKeyDown={(e) => { if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); shut() } }}>
          <label><span class="l">Link</span><input class="field" type="url" required maxLength={2000} placeholder="https://" value={url} onInput={(e) => paste(e.currentTarget.value)} /></label>
          <label><span class="l">Name</span><input class="field" maxLength={200} value={name} onInput={(e) => { stop(); typed.current = !!e.currentTarget.value; setName(e.currentTarget.value) }} /></label>
          <p class="hint" role="status">{says}</p>
          <div class="acts"><button class="btn sm">Add link</button><button class="btn sm sec" type="button" onClick={shut}>Cancel</button></div>
        </form>
      )}
    </section>
  )
}
