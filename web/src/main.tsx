import './style.css'
import { render } from 'preact'
import { App, preload } from './app'
import './motion'
import { start, type Boot } from './store'

// The server puts what the page needs in it, so showing it takes no more calls.
start(JSON.parse(document.getElementById('boot')!.textContent!) as Boot)
render(<App />, document.getElementById('app')!)
preload()
// Without a listener, iPhones don't show when something is pressed.
document.addEventListener('touchstart', () => {}, { passive: true })
