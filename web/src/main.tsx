import './style.css'
import './choose' // Two later files use it. Here it is smaller than as one of its own.
import { render } from 'preact'
import { App, preload } from './app'
import { belong } from './drafts'
import { watchKeyboard } from './keyboard'
import './motion'
import { startRecap } from './recap'
import { session, start, type Boot } from './store'
import './tip'

// The server puts what the page needs in it, so showing it takes no more calls.
start(JSON.parse(document.getElementById('boot')!.textContent!) as Boot)
if (session.value.person) belong(session.value.person.id)
startRecap()
watchKeyboard()
render(<App />, document.getElementById('app')!)
preload()
// Without a listener, iPhones don't show when something is pressed.
document.addEventListener('touchstart', () => {}, { passive: true })
