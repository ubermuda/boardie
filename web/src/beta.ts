// Only for a hosted beta, see ADR-023: invites for everybody.
import { session } from './store'
import type { Somebody } from './types'

/** Whether you can invite somebody else. */
export const canInvite = (all: Somebody[]) => { const { invitesEach: n, person } = session.value; return n ? all.filter((p) => p.invitedByYou).length < n : person!.owner }
