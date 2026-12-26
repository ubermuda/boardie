// Shows an attachment over its card.
import { useEffect, useState } from 'preact/hooks'
import { Back } from './cardmenu'
import type { Attachment } from './types'
import { Dialog, size, Wait } from './ui'

/** `inApp` is an iPhone's Home Screen version. A download there takes over the window, without a way back. */
export function Viewer({ a, picture, inApp, close }: { a: Attachment; picture: boolean; inApp: boolean; close: () => void }) {
  const from = `/api/v1/attachments/${a.id}/file`
  const [state, set] = useState(picture ? 'loading' : 'none')
  // Phones only share from an HTTPS address.
  const shares = inApp && !!navigator.canShare
  const [file, setFile] = useState<File>()
  // Fetched before it is asked for: the phone only shares right after a tap.
  useEffect(() => { if (shares) fetch(from).then(async (r) => { if (r.ok) setFile(new File([await r.blob()], a.name, { type: a.type })) }, () => {}) }, [])
  return (
    <Dialog label={a.name} width={1100} close={close} padded={false} tall center>
      <div class="vh">
        <button class="btn sm sec" onClick={close}><Back />Back to the card</button>
        <p><b>{a.name}</b> <span class="hint">{size(a.size)}</span></p>
        {shares ? <button class="btn sm" disabled={!file} onClick={() => { navigator.share({ files: [file!] }).catch(() => {}) }}>Save or share</button>
          : !inApp && <a class="btn sm" data-plain href={from} download={a.name}>Download</a>}
      </div>
      <div class="shown">
        {state === 'loading' && <Wait />}
        {state === 'none' ? <p class="hint">There is no preview.{inApp && (shares ? ' Save or share the file to open it.' : ' Open Boardie in Safari to get the file.')}</p>
          : <img src={from} alt={a.name} hidden={state === 'loading'} onLoad={() => set('')} onError={() => set('none')} />}
      </div>
    </Dialog>
  )
}
