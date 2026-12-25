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
