// The field is what somebody opened the part for.
document.addEventListener('toggle', (e) => { if (e.target.open) e.target.querySelector('input')?.select() }, true)

// Pressing twice must not do it twice.
let sent = false
addEventListener('submit', (e) => { if (sent) e.preventDefault(); sent = true })
addEventListener('pageshow', () => { sent = false })

// "Invite several" says how many, and what is left then.
for (const form of document.querySelectorAll('form[data-left]')) {
  const field = form.querySelector('input'), show = () => {
    const n = Number(field.value) || 0, left = Math.max(0, form.dataset.left - n)
    form.querySelector('[data-n]').textContent = n || 'ones'
    form.querySelector('[data-then]').textContent = left === 1 ? '1 seat is left then.' : `${left} seats are left then.`
  }
  field.addEventListener('input', show)
  show()
}

// Browsers only copy on this computer or with https.
for (const button of navigator.clipboard ? document.querySelectorAll('[data-copy]') : []) {
  const label = button.querySelector('span')
  button.hidden = false
  button.addEventListener('click', async () => {
    await navigator.clipboard.writeText(button.dataset.copy)
    label.textContent = 'Copied'
    setTimeout(() => { label.textContent = 'Copy' }, 2000)
  })
}
