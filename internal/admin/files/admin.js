// The field is what somebody opened the part for.
document.addEventListener('toggle', (e) => { if (e.target.open) e.target.querySelector('input')?.select() }, true)
