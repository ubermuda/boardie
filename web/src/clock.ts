// From the Home Screen of an iPhone, the area behind the clock isn't part of the page, and the
// theme color doesn't count. iOS gives it the color at the top of the page, dimmed while a window is
// open. When the window closes it stays like that, and no longer follows the page. It only looks
// again when something fixed comes to the top, so a strip in the color of the page does that,
// for two frames. (Seen on iOS 27.)
let stuck = false

const repaint = () => requestAnimationFrame(() => {
  // A strip would end the dimming too early. `.bye` is the picture of a window on its way out, and its end comes here too.
  if (document.querySelector('dialog[open], .bye')) return
  // The page fades to another theme under a picture of itself.
  if ('startViewTransition' in document && document.documentElement.matches(':active-view-transition')) return void repaint()
  const el = document.createElement('div')
  el.className = 'clock'
  document.documentElement.append(el)
  requestAnimationFrame(() => requestAnimationFrame(() => el.remove()))
})

if ((navigator as { standalone?: boolean }).standalone) {
  new MutationObserver((all) => {
    if (!all.some((m) => [...m.removedNodes].some((n) => n instanceof Element && (n.matches('dialog, .bye') || n.querySelector('dialog'))))) return
    stuck = true
    repaint()
  }).observe(document.body, { childList: true, subtree: true })
  const follow = () => { if (stuck) repaint() }
  new MutationObserver(follow).observe(document.documentElement, { attributeFilter: ['data-c', 'data-theme'] })
  matchMedia('(prefers-color-scheme: dark)').addEventListener('change', follow)
}
