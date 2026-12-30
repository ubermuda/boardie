// What has to be downloaded to install each app, in MB: the compressed layers for
// the native Linux platform of the app and its database, each layer counted once.
import { readdirSync, statSync } from 'node:fs'
import { arch, sh, Stack } from './lib.mjs'

const raw = (ref) => JSON.parse(sh('docker', 'buildx', 'imagetools', 'inspect', '--raw', ref))
export function images(names) {
  const out = {}
  for (const f of readdirSync('apps').filter((f) => f.endsWith('.yaml'))) {
    const name = f.slice(0, -5), layers = new Map(), each = {}
    if (names && !names.includes(name)) continue
    for (const [service, { image }] of Object.entries(JSON.parse(new Stack(name).compose('config', '--format', 'json')).services)) {
      if (image.startsWith('openproject/proxy:')) { // built here, so there is nothing to ask a registry
        const size = Number(sh('sh', '-c', `docker save ${image} | gzip | wc -c`))
        layers.set(image, size); each[service] = size / 1e6
        continue
      }
      let m = raw(image)
      if (m.manifests) {
        const native = m.manifests.find((x) => x.platform?.architecture === arch && x.platform.os === 'linux')
        if (!native) throw new Error(`No linux/${arch} image for ${image}`)
        m = raw(`${image.replace(/:[^:/]+$/, '')}@${native.digest}`)
      }
      for (const l of m.layers) layers.set(l.digest, l.size)
      each[service] = m.layers.reduce((n, l) => n + l.size, 0) / 1e6
    }
    // WeKan's setup also downloads FerretDB, uncompressed.
    if (name === 'wekan') { layers.set('ferretdb', statSync('out/ferretdb').size); each.ferretdb = statSync('out/ferretdb').size / 1e6 }
    if (name === 'deck') { layers.set('deck', statSync('out/deck.tgz').size); each.deck = statSync('out/deck.tgz').size / 1e6 }
    out[name] = { ...each, total: [...layers.values()].reduce((a, b) => a + b) / 1e6 }
  }
  return out
}
if (process.argv[1].endsWith('images.mjs')) console.log(JSON.stringify(images(), null, 1))
