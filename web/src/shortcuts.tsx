// The list of keyboard shortcuts, for the ? key and the button in the bar.
import { alt, command, letters } from './keyboard'
import { Dialog } from './ui'

const shortcuts = [['Search', command.name + 'K'], ['Search', '/'], ['Move between cards', 'Arrow keys'], ['Move the card, or a board in your boards', 'Shift + arrow keys'], ['Open the card', 'Enter'], ['New card', 'N'], ['Filter the cards', 'F'], ['Show what search found on the board', 'Shift + Enter'], ['Archive the card', 'A'], ['Menu of the card', 'M'], ['Write a comment in an open card', 'C'], ['Next card, from an open one', 'J'], ['Previous card, from an open one', 'K'], ['Use a button at the side of an open card', alt + ' + number'], ['Switch boards', 'B'], ['Close', 'Esc'], ['Show this list', '?']]
export const Shortcuts = ({ close }: { close: () => void }) => (
  <Dialog label="Keyboard shortcuts" width={460} close={close}>
    <div class="head slim"><h2>Keyboard shortcuts</h2><button class="btn sm sec" onClick={close}>Close</button></div>
    {!letters.value && <p class="hint gapped">Single-letter shortcuts are off. <a href="/settings/appearance" onClick={close}>Change this</a></p>}
    <div>{shortcuts.filter(([, key]) => letters.value || key!.length > 1).map(([does, key]) => <div class="row tight" key={key}><span class="grow">{does}</span><kbd>{key}</kbd></div>)}</div>
  </Dialog>
)
