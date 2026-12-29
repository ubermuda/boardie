// Temporarily break the actual OpenAPI input in both directions. Always restore it.
// Run serially, with no other build using this checkout:
//   scripts/servers scripts/prove-zig-openapi.mjs
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { readFileSync, writeFileSync } from 'node:fs'
import { zigTests } from './servers.mjs'

const file = new URL('../web/openapi.json', import.meta.url), original = readFileSync(file)
const run = (command, args, options) => new Promise((ok, fail) => {
  const child = spawn(command, args, { ...options, stdio: ['ignore', 'pipe', 'pipe'] })
  let said = ''
  for (const stream of [child.stdout, child.stderr]) stream.on('data', (data) => { said += data })
  child.on('error', fail)
  child.on('close', (code) => ok({ code, said }))
})
try {
  const good = await zigTests(run)
  assert.equal(good.code, 0, good.said)
  for (const [kind, change, error] of [
    ['missing', (api) => { delete api.paths['/api/v1/session'].get }, 'MissingOperation'],
    ['extra', (api) => { api.paths['/api/v1/no-such-operation'] = { get: {} } }, 'UnknownOperation'],
  ]) {
    const api = JSON.parse(original)
    change(api)
    writeFileSync(file, JSON.stringify(api))
    const bad = await zigTests(run)
    assert.notEqual(bad.code, 0, `${kind} operation passed`)
    assert.ok(bad.said.includes(error), bad.said)
    console.log(`${kind} operation failed with ${error}`)
    writeFileSync(file, original)
  }
  const restored = await zigTests(run)
  assert.equal(restored.code, 0, restored.said)
  console.log('Restored OpenAPI passed.')
} finally {
  writeFileSync(file, original)
}
