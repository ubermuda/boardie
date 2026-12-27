// demo.css hides "Attach a file", but its shortcut still presses it, which would open a window to choose one.
addEventListener('click', (e) => { if (e.target.closest?.('.file')) e.preventDefault() }, true)
