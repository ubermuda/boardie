import { Markdown } from './markdown'
import type { Release } from './types'
import { Dialog } from './ui'

/** What is new in the version that was just installed. The message about it stays, with the button to reload. */
export const WhatsNew = ({ release, close }: { release: Release; close: () => void }) => (
  <Dialog label="What’s new" width={640} close={close}>
    <div class="head slim"><h2>What’s new in {release.version}</h2><button class="btn sm sec" onClick={close}>Close</button></div>
    <div class="read"><Markdown text={release.notes} /></div>
  </Dialog>
)
