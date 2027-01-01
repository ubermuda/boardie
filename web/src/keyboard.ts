import { signal } from '@preact/signals'

/** Whether a single letter does something, remembered in this browser. For somebody who controls it by voice, a word would set off several. */
export const letters = signal(localStorage.getItem('letters') !== 'n')
export function setLetters(on: boolean) {
  letters.value = on
  localStorage.setItem('letters', on ? '' : 'n')
}

/** Whether somebody can be typing here. Ticking a box or attaching a file leaves the focus on an input too. */
export const isTyping = (e: Event) => (e.target as Element).matches('textarea, input:not([type=checkbox], [type=file], [type=radio])')

/** How many dialogs and menus are open. */
export const layers = () => document.querySelectorAll('dialog[open], [role=menu]:not([inert], [inert] *)').length
/** Whether a key can be a shortcut, and is not typed or meant for what is on top. `inside` is how many dialogs it works in. */
const isFree = (e: KeyboardEvent, inside: number) => !isTyping(e) && layers() <= inside
export const isShortcut = (e: KeyboardEvent, letter: string, inside = 0) => letters.value && e.key.toLowerCase() === letter && !e.metaKey && !e.ctrlKey && !e.altKey && isFree(e, inside)

/** What the Alt key is called here. */
const mac = /^(Mac|iP)/.test(navigator.platform)
export const alt = mac ? 'Option' : 'Alt'
/** The key for shortcuts that work everywhere. */
export const command = mac ? { key: 'metaKey', name: '⌘' } as const : { key: 'ctrlKey', name: 'Ctrl + ' } as const
/** For a button in an open card that Alt and this number press. */
export const numbered = (n: number) => ({ 'data-n': n, 'aria-keyshortcuts': 'Alt+' + n })

/** Presses the `numbered` buttons, and says when their numbers should show: while only Alt is held. In a text field the keys type, because on a Mac they make characters such as [ and @. */
export function watchNumbers(show: (on: boolean) => void) {
  let used = false
  const down = (e: KeyboardEvent) => {
    if (e.key === 'Alt' && e.repeat) return
    const only = e.altKey && !e.ctrlKey && !e.metaKey && !e.shiftKey && isFree(e, 1)
    if (e.key === 'Alt') { used = false; return show(only) }
    // Not e.key, which is the character that it makes together with Alt.
    const n = only && /^(?:Digit|Numpad)(\d)$/.exec(e.code)?.[1]
    const button = n && document.querySelector<HTMLElement>(`dialog[open] [data-n="${n}"]`)
    if (!button) return show(false)
    // Some browsers would go to another tab.
    e.preventDefault()
    used = true
    if (e.repeat || button.closest('[inert]')) return
    show(false)
    button.click()
  }
  // On Windows, letting go of Alt would move the focus to the browser's menu.
  const up = (e: KeyboardEvent) => { if (e.key !== 'Alt') return; if (used) e.preventDefault(); show(false) }
  const away = () => show(false)
  addEventListener('keydown', down); addEventListener('keyup', up); addEventListener('blur', away)
  return () => { removeEventListener('keydown', down); removeEventListener('keyup', up); removeEventListener('blur', away) }
}

// On a phone the keyboard covers the page instead of making it shorter, so a field at
// the bottom of a list would be written in without being seen. `--keys` is how much of
// the bottom is covered: the app, an open dialog, and messages stay above that.
const view = window.visualViewport, { style } = document.documentElement
const keys = () => style.getPropertyValue('--keys')

function show() {
  const at = document.activeElement
  if (keys() && at?.matches('input, textarea')) for (const x of [at.closest('form'), at]) x?.scrollIntoView({ block: 'nearest' })
}
let timer = 0
/** Once more when it is done growing, because some forms open up when they are used. */
const settle = () => { clearTimeout(timer); timer = window.setTimeout(show, 200) }

function fit() {
  // Not innerHeight: Safari makes that smaller too once it pushes the page up. Zooming
  // in with two fingers makes the view smaller as well.
  const covered = view!.scale < 1.01 ? Math.round(document.documentElement.clientHeight - view!.height) : 0
  const now = covered > 100 ? covered + 'px' : ''
  if (now !== keys()) {
    now ? style.setProperty('--keys', now) : style.removeProperty('--keys')
    document.documentElement.toggleAttribute('data-keys', !!now)
    show(); settle()
  }
  // Safari also pushes the page up to show the field. Now that it fits, that only hides the top.
  if (now && view!.offsetTop > 0) scrollTo(0, 0)
}

export function watchKeyboard() {
  view?.addEventListener('resize', fit)
  view?.addEventListener('scroll', fit)
  document.addEventListener('focusin', settle)
}
