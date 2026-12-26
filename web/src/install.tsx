// Suggests giving Boardie its own icon and window, where the browser can do that. Browsers
// call it installing an app. Here it is never called that, because it stays the same page.
import { signal } from '@preact/signals'
import { Share } from 'lucide'
import { icon } from './ui'

type Offer = Event & { prompt(): Promise<unknown> }

/** Chrome's own question. It can come before this file does, so index.html keeps it. */
export const offer = signal((globalThis as { offer?: Offer }).offer)
addEventListener('beforeinstallprompt', (e) => { offer.value = e as Offer })

const touch = matchMedia('(pointer: coarse)').matches
export const title = touch ? 'Add Boardie to your Home Screen' : 'Open Boardie in its own window'

/** Apple's browsers can't ask, so there it is explained. */
export const apple = !matchMedia('(display-mode: standalone)').matches && /^Apple/.test(navigator.vendor)

// Not on the first days, and never again once it was answered.
const from = localStorage.getItem('installFrom')
export const suggest = signal(Number(from ?? NaN) < Date.now())
const keep = (v: unknown) => { try { localStorage.setItem('installFrom', v as string) } catch { /* full, or not allowed */ } }
if (!from) keep(Date.now() + 2 * 86400_000)
export const answered = () => { suggest.value = false; keep('n') }
addEventListener('appinstalled', () => { offer.value = undefined; answered() })

/** Each question can be asked once. Chrome sends another one after a no. */
export function install() {
  offer.value?.prompt()
  offer.value = undefined
  answered()
}

const ShareIcon = icon(Share, 14)
export const About = () => <span>It stays this web page, with its own icon.{!offer.value && (touch ? <> Tap <ShareIcon /> Share, which may be behind •••, then “Add to Home Screen”.</> : ' In Safari’s File menu, choose “Add to Dock”.')}</span>
