import './style.css'
import { render } from 'preact'
import { App, preload } from './app'
import { watchKeyboard } from './keyboard'
import './motion'
import { startRecap } from './recap'
import { start, type Boot } from './store'
import './tip'

// The server puts what the page needs in it, so showing it takes no more calls.
performance.mark('read')
start(JSON.parse(document.getElementById('boot')!.textContent!) as Boot)
performance.mark('known')
startRecap()
watchKeyboard()
render(<App />, document.getElementById('app')!)
performance.mark('made')
preload()
// Without a listener, iPhones don't show when something is pressed.
document.addEventListener('touchstart', () => {}, { passive: true })
