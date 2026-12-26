// Suggests installing Boardie as an app, where the browser can do that.
import { signal } from '@preact/signals'
import { Share } from 'lucide'
import { icon } from './ui'

type Offer = Event & { prompt(): Promise<unknown> }

/** Chrome's own question. It can come before this file does, so index.html keeps it. */
export const offer = signal((globalThis as { offer?: Offer }).offer)
addEventListener('beforeinstallprompt', (e) => { offer.value = e as Offer })

/** Apple's browsers can't ask, so there it is explained: with a finger, or on a Mac. */
export const apple = !matchMedia('(display-mode: standalone)').matches && /^Apple/.test(navigator.vendor) && (navigator.maxTouchPoints ? 'touch' : 'mac')

// Not on the first days, and never again once it was answered.
const from = localStorage.getItem('installFrom')
const keep = (v: string) => { try { localStorage.setItem('installFrom', v) } catch { /* full, or not allowed */ } }
if (!from) keep(String(Date.now() + 2 * 86400_000))
export const suggest = signal(!!from && Number(from) < Date.now())
export function answered() {
  suggest.value = false
  keep('never')
}
addEventListener('appinstalled', () => { offer.value = undefined; answered() })

/** Each question can be asked once. Chrome sends another one after a no. */
export function install() {
  offer.value?.prompt()
  offer.value = undefined
  answered()
}

const ShareIcon = icon(Share)
export const Steps = () => <span class="steps">{apple === 'mac' ? 'In Safari’s File menu, choose “Add to Dock”.' : <>Tap <ShareIcon /> Share, which may be behind •••, then “Add to Home Screen”.</>}</span>
