// Our own tooltip, for everything with a `data-tip`. It shows at once, above the middle
// of the element, for a mouse and for the focus of a keyboard. One listener serves the
// whole page, so a tooltip costs nothing until it is needed.
const box = document.createElement('div')
Object.assign(box, { id: 'tip', className: 'tip', role: 'tooltip', popover: 'manual' })
let on: HTMLElement | null = null, at = 0

/** Text that can be read in the element itself doesn't need a tooltip. */
function readable(el: HTMLElement, text: string) {
  const spot = [el, ...el.querySelectorAll<HTMLElement>('*')].findLast((x) => x.textContent!.trim() === text)
  return !!spot && spot.checkVisibility({ opacityProperty: true }) && spot.scrollWidth <= spot.clientWidth
}

function place() {
  const text = on!.isConnected && !on!.closest('[inert]') ? on!.dataset.tip : ''
  if (!text) return hide()
  box.textContent = text
  const r = on!.getBoundingClientRect(), w = box.offsetWidth, h = box.offsetHeight, above = r.top - h - 6
  at = r.top + r.left
  // Above, it would cover the next button of a column.
  if (on!.closest('[data-tips=left]') && r.left > w + 14) return void Object.assign(box.style, { left: r.left - w - 6 + 'px', top: r.top + (r.height - h) / 2 + 'px' })
  box.style.left = Math.max(8, Math.min(r.left + (r.width - w) / 2, innerWidth - w - 8)) + 'px'
  box.style.top = (above < 4 ? r.bottom + 6 : above) + 'px'
}
// What it belongs to can change or go away while it shows.
const watch = new MutationObserver(() => { if (on) place() })

function show(el: HTMLElement | null) {
  if (el === on) return
  hide()
  if (!el?.dataset.tip || readable(el, el.dataset.tip)) return
  on = el
  // Each time as the last popover, so that it is above an open card too.
  document.body.append(box)
  box.showPopover()
  el.setAttribute('aria-describedby', 'tip')
  place()
  watch.observe(document.getElementById('app')!, { subtree: true, childList: true, attributes: true, attributeFilter: ['data-tip'] })
}
function hide() {
  if (!on) return
  watch.disconnect()
  on.removeAttribute('aria-describedby')
  on = null
  box.remove()
}

const owner = (e: Event) => e.target instanceof Element ? e.target.closest<HTMLElement>('[data-tip]') : null
let pressed: HTMLElement | null = null
document.addEventListener('pointerover', (e) => {
  if (e.pointerType === 'touch') return
  const el = owner(e)
  // After a click it stays away until the pointer comes back.
  if (el !== pressed) pressed = null
  show(pressed || e.buttons ? null : el)
})
document.documentElement.addEventListener('pointerleave', hide)
document.addEventListener('pointerdown', (e) => { pressed = owner(e); hide() }, true)
document.addEventListener('focusin', (e) => { if ((e.target as Element).matches(':focus-visible')) show(owner(e)) })
document.addEventListener('focusout', hide)
// Something else can scroll, or this can arrive after it stood still.
document.addEventListener('scroll', () => { const r = on?.getBoundingClientRect(); if (r && r.top + r.left !== at) hide() }, { capture: true, passive: true })
document.addEventListener('keydown', (e) => { if (e.key === 'Escape') hide() }, true)
