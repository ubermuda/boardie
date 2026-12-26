// Measures servers one at a time, in a random order, a few rounds. Each has cores 0 and 1, and the
// program that asks has cores 2 and 3. The data is in memory, except with DISK=1.
//   node bench.mjs <rounds> go go-again go@64 rust zig
// go@64 is Go with a memory limit of 64 MB instead of 32.
import { spawn } from 'node:child_process'
import { appendFileSync, readFileSync, writeFileSync } from 'node:fs'
import { createInterface } from 'node:readline'
import { setTimeout as sleep } from 'node:timers/promises'
import { known, out, start } from './lib.mjs'

const [rounds, ...names] = process.argv.slice(2), k = known(), disk = process.env.DISK
const results = process.env.RESULTS ?? out + '/results.jsonl', seconds = process.env.SECONDS ?? 2
const only = process.env.ONLY?.split(','), port = 8300
const lines = (name, all) => { writeFileSync(`${out}/${name}.txt`, all.join('\n') + '\n'); return `${out}/${name}.txt` }
const each = (f) => Array.from({ length: 3000 }, (_, i) => f(i, Math.floor(i / 1000)))
const big = k.boards[1000]
const files = {
  page50: lines('page50', ['GET /b/' + k.boards[50].code]), page1000: lines('page1000', ['GET /b/' + big.code]), page5000: lines('page5000', ['GET /b/' + k.boards[5000].code]),
  card: lines('card', ['GET /api/v1/cards/' + k.full]), find: lines('find', ['GET /api/v1/cards?text=normal+card']),
  // Each card gets another list every time, and the marks become a number that is new.
  edit: lines('edit', each((i) => `PATCH /api/v1/cards/${big.cards[i % 1000]} {"title":"Title @@@@@@@@ and some more words"}`)),
  move: lines('move', each((i, n) => `POST /api/v1/cards/${big.cards[i % 1000]}/move {"listId":"${big.lists[(i + n) % big.lists.length]}"}`)),
}
const plan = disk ? [['edit', 1], ['edit', 16]] : [['page50', 1], ['page1000', 1], ['page5000', 1], ['card', 1], ['find', 1], ['edit', 1], ['move', 1], ['page1000', 16], ['card', 16], ['edit', 16]]

let cookie = ''
const load = (...a) => spawn('taskset', ['-c', '2,3', out + '/load', String(port), cookie, ...a.map(String)], { stdio: ['pipe', 'pipe', 'inherit'] })
const ask = async (...a) => { const p = load(...a), all = []; for await (const l of createInterface(p.stdout)) all.push(JSON.parse(l)); if (!all.length) throw new Error('no answer'); return all }
/** Processor time of a program so far, in ms. */
const cpu = (pid) => { const f = readFileSync(`/proc/${pid}/stat`, 'utf8').split(') ')[1].split(' '); return (+f[11] + +f[12]) * 10 }
/** Memory it holds, and with the file parts, in MB. */
const memory = (pid) => { const s = readFileSync(`/proc/${pid}/status`, 'utf8'), of = (n) => Math.round(+s.match(new RegExp(n + ':\\s+(\\d+)'))[1] / 102.4) / 10; return { held: of('RssAnon'), all: of('VmRSS'), threads: +s.match(/Threads:\s+(\d+)/)[1] } }

for (let round = 1; round <= rounds; round++) {
  for (const name of names.map((n) => [Math.random(), n]).sort().map((x) => x[1])) {
    const save = (what, v) => (!only || only.includes(what.split(' ')[0]) || !v.n) && appendFileSync(results, JSON.stringify({ name, round, disk: !!disk, what, ...v }) + '\n')
    const [program, limit = 32] = name.split('@')
    cookie = k.cookies?.[program] ?? k.cookie
    const s = await start(program, port, { cores: '0,1', env: { GOMEMLIMIT: limit + 'MiB' }, data: disk ? undefined : `/dev/shm/languages-${name}` })
    save('start', { ms: s.started })
    await sleep(1000)
    save('memory new', memory(s.pid))
    for (const [what, count] of plan) {
      if (only && !only.includes(what)) continue
      await ask('requests', count, 0.3, files[what])
      const before = cpu(s.pid), [r] = await ask('requests', count, seconds, files[what])
      save(`${what} x${count}`, { ...r, cpu: (cpu(s.pid) - before) / r.n })
    }
    save('memory after load', memory(s.pid))
    if (!disk && (!only || only.includes('live'))) for (const [followers, events] of [[1, 200], [500, 60]]) {
      const p = load('live', followers, events, '/api/v1/events?board=' + big.id, files.edit), all = []
      let before
      for await (const l of createInterface(p.stdout)) {
        if (l !== 'ready') { all.push(JSON.parse(l)); continue }
        await sleep(500)
        save(`memory with ${followers}`, memory(s.pid))
        before = cpu(s.pid)
        p.stdin.end('\n')
      }
      save(`live x${followers} each`, all[0])
      save(`live x${followers} last`, { ...all[1], cpu: (cpu(s.pid) - before) / events })
    }
    await sleep(3000)
    save('memory at rest', memory(s.pid))
    await s.stop()
    console.log(round, name)
  }
}
