// Text that isn't saved yet. The browser keeps it for when the card opens again, until it
// is saved or thrown away. `id` is that of a comment that is edited, or of a card, with a
// letter in front for a new comment.
export const kept = (id: string) => localStorage.getItem('draft:' + id) ?? ''
export function keep(id: string, text: string) {
  try { text.trim() ? localStorage.setItem('draft:' + id, text) : localStorage.removeItem('draft:' + id) } catch { /* full, or not allowed */ }
}

const all = () => Object.keys(localStorage).filter((k) => k.startsWith('draft:'))
export const anyKept = () => all().length > 0
/** For signing out, because the next person at this computer could read them. */
export const forget = () => { for (const k of all()) localStorage.removeItem(k) }

/** Throws them away when somebody else was here last. A session can also end without signing out. */
export function belong(person: string) {
  try {
    const last = localStorage.getItem('drafts-of')
    if (last && last !== person) forget()
    localStorage.setItem('drafts-of', person)
  } catch { /* not allowed */ }
}

/** A changed description is kept with the one it started from, to tell when somebody else changed that meanwhile. */
export const keepDescription = (id: string, text: string | null, from: string) => keep(id, text === null || text === from ? '' : JSON.stringify([text, from]))
/** Nothing when it was saved after all, such as in another tab. */
export function keptDescription(id: string, now: string): [text: string, from: string] | undefined {
  const all = kept(id)
  if (!all) return
  const [text, from] = JSON.parse(all)
  if (text !== now) return [text, from]
  keep(id, '')
}

/** Saves a kept text. It stays kept until the server has it, because the page can go away before that. `back` is for when it can't be saved, unless something newer was written meanwhile. */
export function settle(id: string, saved: Promise<boolean>, back: () => void) {
  const sent = kept(id)
  saved.then((ok) => { const now = kept(id); if (now && now !== sent) return; ok ? keep(id, '') : back() })
}
