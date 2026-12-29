// demo.css hides "Attach a file" and "Add a link", but their shortcuts still press them. One would open a
// window to choose a file, and the other a form that is always refused.
addEventListener('click', (e) => {
  if (!e.target.closest?.('.file, [data-tip="Add a link"]')) return
  e.preventDefault()
  e.stopImmediatePropagation()
}, true)
