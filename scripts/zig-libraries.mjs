// Says when there is a newer version of something that the Zig server on the branch zig-server is
// built with. It has its libraries inside, where checks for known vulnerabilities don't see them,
// and databases of vulnerabilities miss many in C. So being behind is what counts.
//   node scripts/zig-libraries.mjs [file]   (default: the script `libraries` on that branch)
import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'

const branch = 'https://raw.githubusercontent.com/ubermuda/boardie/zig-server/'
const text = async (url) => { const r = await fetch(url); if (!r.ok) throw new Error(`${url}: ${r.status}`); return r.text() }
const pinned = process.argv[2] ? readFileSync(process.argv[2], 'utf8') : await text(branch + 'experiments/languages/zig/libraries')
const zig = /The path of Zig ([\d.]+)/.exec(process.argv[2] ? readFileSync(new URL('servers.mjs', import.meta.url), 'utf8') : await text(branch + 'scripts/servers.mjs'))?.[1]

const numbers = (v) => v.split('.').map(Number)
const later = (a, b) => { const [x, y] = [numbers(a), numbers(b)]; for (let i = 0; i < Math.max(x.length, y.length); i++) if ((x[i] ?? 0) !== (y[i] ?? 0)) return (x[i] ?? 0) - (y[i] ?? 0); return 0 }
/** The newest of some versions, without those for trying out. Little CMS once had 2.8 and 2.12, and libjpeg-turbo has 3.1.90 for a beta. */
const newest = (all) => all.filter((v) => /^\d+(\.\d+)+$/.test(v) && !/\.9\d$/.test(v)).sort(later).at(-1)

const tags = (repo, before) => execFileSync('git', ['ls-remote', '--tags', '--refs', `https://github.com/${repo}`], { encoding: 'utf8' })
  .split('\n').map((l) => l.split('refs/tags/')[1] ?? '').filter((t) => t.startsWith(before)).map((t) => t.slice(before.length))

const found = []
for (const [, name, url] of pinned.matchAll(/^get (\w+) \w{64} (\S+)$/gm)) {
  const crate = /static\.crates\.io\/crates\/([^/]+)\/\1-([\d.]+)\.crate$/.exec(url), tag = /github\.com\/([^/]+\/[^/]+)\/archive\/refs\/tags\/(\D*)([\d.]+)\.tar\.gz$/.exec(url)
  if (crate) {
    const lines = (await text(`https://index.crates.io/${crate[1].slice(0, 2)}/${crate[1].slice(2, 4)}/${crate[1]}`)).trim().split('\n').map((l) => JSON.parse(l))
    found.push([`${name} (${crate[1]})`, crate[2], newest(lines.filter((l) => !l.yanked).map((l) => l.vers))])
  } else if (tag) found.push([`${name} (${tag[1]})`, tag[3], newest(tags(tag[1], tag[2]))])
  else throw new Error(`I don't know how to look for a newer ${name} at ${url}`)
}
if (!found.length || !zig) throw new Error('There is nothing to look for. Did the script libraries change?')
found.push(['zig', zig, newest(Object.keys(JSON.parse(await text('https://ziglang.org/download/index.json'))))])

let behind = 0
for (const [name, is, last] of found) {
  if (!last) throw new Error(`No version of ${name} was found`)
  const old = later(is, last) < 0
  if (old) behind++
  console.log(`${old ? 'BEHIND' : 'ok    '} ${name} ${is}${old ? `, and ${last} is out` : ''}`)
}
process.exit(behind ? 1 : 0)
