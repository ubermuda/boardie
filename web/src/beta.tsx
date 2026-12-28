// Only for a hosted beta, see ADR-023: spots for a number of people, and invites for everybody.
import type { ComponentChildren } from 'preact'
import { useEffect } from 'preact/hooks'
import { session } from './store'
import type { Somebody } from './types'

/** Whether you can invite somebody else. */
export const canInvite = (all: Somebody[]) => { const { invitesEach: n, person } = session.value; return n ? all.filter((p) => p.invitedByYou).length < n : person!.owner }

/** For whoever opens an invite when there is no spot. Goes on by itself when there is one. */
export function Full({ next, children }: { next: () => void; children: ComponentChildren }) {
  useEffect(() => {
    const live = new EventSource('/api/v1/seats/live')
    live.addEventListener('seats', (e) => { if (JSON.parse(e.data).left) next() })
    return () => live.close()
  }, [])
  return <section>{children}<h1>There are no spots left right now</h1><p>Your link keeps working for 7 days from when you got it. Leave this page open, and you can join as soon as there is a spot.</p></section>
}
